"""V2 Distill Qwen2.5-3B (or 7B) into a pruned Qwen2.5-0.5B Chinese-only student (~46M params, ~27MB Q4).

Key V2 breakthrough over random initialization:
- Warm-starts the student by structurally pruning `Qwen/Qwen2.5-0.5B-Instruct`:
  1. Slices its pretrained embeddings to the exact 12,288 Chinese sub-vocabulary (92% smaller).
  2. Extracts 4 evenly-spaced pretrained Transformer layers ([0, 7, 15, 23]) + final RMSNorm.
  3. Structurally prunes each layer's MLP intermediate dimension (4864 -> 2560) by top-k L2 neuron importance.
- Result: ~45.8M params -> ~27 MB Q4_K_M GGUF (< 38 MB RAM in iOS Keyboard Extension), starting with
  strong pretrained Chinese semantics instead of random noise!
"""
from __future__ import annotations

import argparse
import json
import math
import os
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset
from transformers import AutoModelForCausalLM, Qwen2Config, Qwen2ForCausalLM


class TokenBlockDataset(Dataset):
    def __init__(self, npy_path: Path):
        self.data = np.load(npy_path, mmap_mode="r")

    def __len__(self) -> int:
        return int(self.data.shape[0])

    def __getitem__(self, idx: int) -> torch.Tensor:
        return torch.from_numpy(self.data[idx].astype(np.int64))


def build_pruned_student_from_base(
    base_model_name: str,
    s2t_ids_cpu: torch.Tensor,
    num_layers: int,
    intermediate_size: int,
    eos_sid: int,
    unk_sid: int,
) -> Qwen2ForCausalLM:
    """Structurally prune Qwen2.5-0.5B into a compact Chinese-only student with inherited weights."""
    print(f"Loading warm-start base model for structural pruning: {base_model_name}")
    base = AutoModelForCausalLM.from_pretrained(base_model_name, torch_dtype=torch.float32)
    bcfg = base.config
    total_layers = int(bcfg.num_hidden_layers)

    # Evenly spaced layer indices always including first (0) and last (total_layers - 1)
    if num_layers == 1:
        layer_indices = [total_layers - 1]
    else:
        layer_indices = [round(i * (total_layers - 1) / (num_layers - 1)) for i in range(num_layers)]
    print(f"Extracting {num_layers} layers from {total_layers}: {layer_indices}, MLP {bcfg.intermediate_size} -> {intermediate_size}")

    scfg = Qwen2Config(
        vocab_size=int(s2t_ids_cpu.numel()),
        hidden_size=int(bcfg.hidden_size),
        intermediate_size=intermediate_size,
        num_hidden_layers=num_layers,
        num_attention_heads=int(bcfg.num_attention_heads),
        num_key_value_heads=int(bcfg.num_key_value_heads),
        max_position_embeddings=512,
        rms_norm_eps=float(bcfg.rms_norm_eps),
        rope_theta=float(getattr(bcfg, "rope_theta", 1000000.0)),
        tie_word_embeddings=True,
        bos_token_id=eos_sid,
        eos_token_id=eos_sid,
        pad_token_id=unk_sid,
    )
    student = Qwen2ForCausalLM(scfg)

    with torch.no_grad():
        # 1. Exact Chinese sub-vocabulary embedding slice
        student.model.embed_tokens.weight.copy_(base.model.embed_tokens.weight[s2t_ids_cpu])
        student.model.norm.weight.copy_(base.model.norm.weight)

        # 2. Copy selected attention blocks + L2-importance-pruned MLP blocks
        for dst_i, src_i in enumerate(layer_indices):
            src_layer = base.model.layers[src_i]
            dst_layer = student.model.layers[dst_i]

            dst_layer.input_layernorm.weight.copy_(src_layer.input_layernorm.weight)
            dst_layer.post_attention_layernorm.weight.copy_(src_layer.post_attention_layernorm.weight)
            dst_layer.self_attn.load_state_dict(src_layer.self_attn.state_dict())

            # Score each MLP neuron by product of gate/up/down L2 norms
            w_gate = src_layer.mlp.gate_proj.weight  # [I_old, H]
            w_up = src_layer.mlp.up_proj.weight      # [I_old, H]
            w_down = src_layer.mlp.down_proj.weight  # [H, I_old]
            if intermediate_size < w_gate.shape[0]:
                importance = (
                    w_gate.norm(dim=1) * w_up.norm(dim=1) * w_down.norm(dim=0)
                )
                keep = torch.topk(importance, k=intermediate_size, sorted=False).indices
                keep, _ = torch.sort(keep)
                dst_layer.mlp.gate_proj.weight.copy_(w_gate[keep])
                dst_layer.mlp.up_proj.weight.copy_(w_up[keep])
                dst_layer.mlp.down_proj.weight.copy_(w_down[:, keep])
            else:
                dst_layer.mlp.load_state_dict(src_layer.mlp.state_dict())

        student.tie_weights()

    del base
    return student


@torch.no_grad()
def evaluate_val_ppl(
    student: Qwen2ForCausalLM,
    val_loader: DataLoader,
    t2s_lut: torch.Tensor,
    unk_sid: int,
    device: torch.device,
) -> float:
    student.eval()
    total_loss = 0.0
    total_tokens = 0
    for batch_t in val_loader:
        batch_t = batch_t.to(device, non_blocking=True)
        batch_s = t2s_lut[batch_t]
        inputs_s = batch_s[:, :-1]
        targets_s = batch_s[:, 1:].clone()
        targets_s[targets_s == unk_sid] = -100
        with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
            logits_s = student(input_ids=inputs_s).logits
            loss = F.cross_entropy(
                logits_s.reshape(-1, logits_s.size(-1)),
                targets_s.reshape(-1),
                ignore_index=-100,
                reduction="sum",
            )
        valid = int((targets_s != -100).sum().item())
        total_loss += float(loss.item())
        total_tokens += valid
    student.train()
    avg_nll = total_loss / max(total_tokens, 1)
    return math.exp(min(avg_nll, 20.0))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--teacher", default="Qwen/Qwen2.5-3B-Instruct")
    parser.add_argument("--teacher-4bit", action="store_true")
    parser.add_argument("--init-from-pruned", default="Qwen/Qwen2.5-0.5B-Instruct", help="Warm-start student by pruning this Qwen2.5 model")
    parser.add_argument("--subvocab", default=str(Path(__file__).resolve().parent / "work/subvocab/subvocab.json"))
    parser.add_argument("--data-dir", default=str(Path(__file__).resolve().parent / "work/data_v2"))
    parser.add_argument("--out-dir", default=str(Path(__file__).resolve().parent / "work/checkpoints/shuishui-t9-v2-46m"))
    parser.add_argument("--layers", type=int, default=4)
    parser.add_argument("--intermediate-size", type=int, default=2560)
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--grad-accum", type=int, default=2)
    parser.add_argument("--epochs", type=int, default=1)
    parser.add_argument("--max-steps", type=int, default=6000, help="Cap total optimizer steps (~6000 steps = ~49M tokens)")
    parser.add_argument("--lr", type=float, default=2.5e-4)
    parser.add_argument("--temperature", type=float, default=2.0)
    parser.add_argument("--alpha", type=float, default=0.7)
    parser.add_argument("--resume", default="")
    args = parser.parse_args()

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    if device.type == "cuda":
        torch.backends.cuda.matmul.allow_tf32 = True
        torch.backends.cudnn.allow_tf32 = True
        print(f"Using GPU: {torch.cuda.get_device_name(0)} (BF16 enabled)")

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    subvocab = json.loads(Path(args.subvocab).read_text(encoding="utf-8"))
    vocab_size = int(subvocab["vocab_size"])
    unk_sid = int(subvocab["unk_student_id"])
    eos_sid = int(subvocab["eos_student_id"])
    s2t_ids_cpu = torch.tensor(subvocab["student_to_teacher_ids"], dtype=torch.long)
    s2t_ids = s2t_ids_cpu.to(device)

    # Build/load student BEFORE loading teacher to keep peak RAM low
    if args.resume:
        print(f"Resuming student from {args.resume}")
        student = Qwen2ForCausalLM.from_pretrained(args.resume).to(device)
    else:
        student = build_pruned_student_from_base(
            base_model_name=args.init_from_pruned,
            s2t_ids_cpu=s2t_ids_cpu,
            num_layers=args.layers,
            intermediate_size=args.intermediate_size,
            eos_sid=eos_sid,
            unk_sid=unk_sid,
        ).to(device)

    n_params = sum(p.numel() for p in student.parameters())
    print(f"Student parameters: {n_params / 1e6:.2f}M (Q4_K_M GGUF ~{n_params * 0.60 / 1e6:.1f} MB, Q8_0 ~{n_params * 1.05 / 1e6:.1f} MB)")

    print(f"Loading teacher model: {args.teacher} (4bit={args.teacher_4bit})")
    if args.teacher_4bit:
        from transformers import BitsAndBytesConfig

        bnb_cfg = BitsAndBytesConfig(
            load_in_4bit=True,
            bnb_4bit_quant_type="nf4",
            bnb_4bit_use_double_quant=True,
            bnb_4bit_compute_dtype=torch.bfloat16,
        )
        teacher = AutoModelForCausalLM.from_pretrained(
            args.teacher,
            quantization_config=bnb_cfg,
            device_map={"": 0} if device.type == "cuda" else None,
        )
    else:
        teacher = AutoModelForCausalLM.from_pretrained(
            args.teacher,
            torch_dtype=torch.bfloat16 if device.type == "cuda" else torch.float32,
            device_map=None,
        ).to(device)
    teacher.eval()
    for p in teacher.parameters():
        p.requires_grad_(False)

    teacher_vocab_size = teacher.config.vocab_size
    t2s_lut = torch.full((teacher_vocab_size,), unk_sid, dtype=torch.long, device=device)
    for k, v in subvocab["teacher_to_student_ids"].items():
        tid = int(k)
        if 0 <= tid < teacher_vocab_size:
            t2s_lut[tid] = int(v)

    data_dir = Path(args.data_dir)
    train_ds = TokenBlockDataset(data_dir / "train_teacher_ids.npy")
    val_ds = TokenBlockDataset(data_dir / "val_teacher_ids.npy")
    nw = 0 if os.name == "nt" else 2
    train_loader = DataLoader(train_ds, batch_size=args.batch_size, shuffle=True, num_workers=nw, pin_memory=(device.type == "cuda"), drop_last=True)
    val_loader = DataLoader(val_ds, batch_size=args.batch_size, shuffle=False, num_workers=nw, pin_memory=(device.type == "cuda"))

    init_ppl = evaluate_val_ppl(student, val_loader, t2s_lut, unk_sid, device)
    print(f"[Init] Pruned warm-start val_ppl = {init_ppl:.2f}", flush=True)

    epoch_steps = len(train_loader) // args.grad_accum
    total_steps = min(epoch_steps * args.epochs, args.max_steps) if args.max_steps > 0 else (epoch_steps * args.epochs)
    warmup_steps = max(100, int(total_steps * 0.05))
    optimizer = torch.optim.AdamW(student.parameters(), lr=args.lr, betas=(0.9, 0.95), weight_decay=0.02)

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(warmup_steps)
        progress = float(step - warmup_steps) / float(max(1, total_steps - warmup_steps))
        return 0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * min(1.0, progress)))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)

    T = args.temperature
    alpha = args.alpha
    best_ppl = float("inf")
    global_step = 0
    t_start = time.time()

    student.train()
    for epoch in range(1, args.epochs + 1):
        running_loss = running_kl = running_ce = 0.0
        steps_in_window = 0
        optimizer.zero_grad(set_to_none=True)

        for micro_step, batch_t in enumerate(train_loader, start=1):
            if global_step >= total_steps:
                break
            batch_t = batch_t.to(device, non_blocking=True)
            inputs_t = batch_t[:, :-1]

            batch_s = t2s_lut[batch_t]
            inputs_s = batch_s[:, :-1]
            targets_s = batch_s[:, 1:].clone()
            valid_mask = targets_s != unk_sid
            targets_s[~valid_mask] = -100

            with torch.no_grad():
                with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                    t_logits_full = teacher(input_ids=inputs_t).logits
                    t_logits = t_logits_full.index_select(-1, s2t_ids)

            with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                s_logits = student(input_ids=inputs_s).logits
                ce_loss = F.cross_entropy(
                    s_logits.reshape(-1, vocab_size),
                    targets_s.reshape(-1),
                    ignore_index=-100,
                )
                flat_mask = valid_mask.reshape(-1)
                s_flat = s_logits.reshape(-1, vocab_size)[flat_mask]
                t_flat = t_logits.reshape(-1, vocab_size)[flat_mask]
                log_p_s = F.log_softmax(s_flat.float() / T, dim=-1)
                p_t = F.softmax(t_flat.float() / T, dim=-1)
                kl_loss = F.kl_div(log_p_s, p_t, reduction="batchmean") * (T * T)
                loss = (alpha * kl_loss + (1.0 - alpha) * ce_loss) / args.grad_accum

            loss.backward()
            running_loss += float(loss.item()) * args.grad_accum
            running_kl += float(kl_loss.item())
            running_ce += float(ce_loss.item())

            if micro_step % args.grad_accum == 0:
                torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
                optimizer.step()
                scheduler.step()
                optimizer.zero_grad(set_to_none=True)
                global_step += 1
                steps_in_window += 1

                if global_step % 100 == 0 or global_step == 1:
                    denom = max(1, steps_in_window * args.grad_accum)
                    elapsed = time.time() - t_start
                    lr_now = scheduler.get_last_lr()[0]
                    print(
                        f"Epoch {epoch}/{args.epochs} | step {global_step}/{total_steps} | "
                        f"loss={running_loss/denom:.4f} (kl={running_kl/denom:.4f}, ce={running_ce/denom:.4f}) | "
                        f"lr={lr_now:.2e} | {elapsed/60:.1f}m",
                        flush=True,
                    )
                    running_loss = running_kl = running_ce = 0.0
                    steps_in_window = 0

                if global_step % 500 == 0:
                    ppl = evaluate_val_ppl(student, val_loader, t2s_lut, unk_sid, device)
                    print(f"  [Eval step {global_step}] val_ppl = {ppl:.2f} (best={best_ppl:.2f})", flush=True)
                    if ppl < best_ppl:
                        best_ppl = ppl
                        student.save_pretrained(out_dir / "best")
                        (out_dir / "best/subvocab.json").write_text(
                            Path(args.subvocab).read_text(encoding="utf-8"), encoding="utf-8"
                        )

        ppl = evaluate_val_ppl(student, val_loader, t2s_lut, unk_sid, device)
        print(f"=== End of Epoch {epoch} (step {global_step}) | val_ppl = {ppl:.2f} ===", flush=True)
        if ppl < best_ppl:
            best_ppl = ppl
            student.save_pretrained(out_dir / "best")
            (out_dir / "best/subvocab.json").write_text(
                Path(args.subvocab).read_text(encoding="utf-8"), encoding="utf-8"
            )
        if global_step >= total_steps:
            break

    print(f"Training complete! Best val_ppl = {best_ppl:.2f}. Saved to {out_dir / 'best'}")


if __name__ == "__main__":
    main()
