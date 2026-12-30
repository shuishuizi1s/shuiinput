"""Two-stage, single GPU training. Stage 2 optimizes the same suffix score as iOS."""
import argparse
import math
import time
from pathlib import Path

import numpy as np
import torch
from torch.nn import functional as F

from model import PAD, UNK, T, ShuiNext, load_checkpoint

HERE = Path(__file__).resolve().parent


def save(path, obj):
    temp = path.with_suffix(".tmp")
    torch.save(obj, temp)
    temp.replace(path)


def per_token(net, rows):
    return F.cross_entropy(net(rows[:, :-1]).transpose(1, 2), rows[:, 1:],
                           reduction="none", ignore_index=PAD)


def lm_loss(net, rows):
    loss = per_token(net, rows)
    mask = (rows[:, 1:] != PAD) & (rows[:, 1:] != UNK)
    return (loss * mask).sum() / mask.sum().clamp_min(1)


def pair_loss(net, pairs):
    start = pairs[:, :1]
    rows = pairs[:, 1:].reshape(-1, T + 1)
    mask = rows[:, 1:].ne(PAD) & (torch.arange(T, device=rows.device) >= start.repeat_interleave(2, 0))
    nll = ((per_token(net, rows) * mask).sum(-1) / mask.sum(-1).clamp_min(1)).view(-1, 2)
    delta = nll[:, 1] - nll[:, 0]
    return nll[:, 0].mean() + .3 * F.softplus((.2 - delta) / .5).mean(), (delta > 0).float().mean()


@torch.no_grad()
def evaluate(net, data, device, batch):
    net.eval()
    total = torch.zeros(4, dtype=torch.float64, device=device)
    for start in range(0, min(len(data), 8192), batch):
        rows = torch.tensor(data[start:start+batch].astype(np.int64), device=device)
        target = rows[:, 1:]
        logits = net(rows[:, :-1])
        mask = target.ge(4)
        nll = F.cross_entropy(logits.transpose(1, 2), target, reduction="none")
        matches = logits.topk(5).indices.eq(target.unsqueeze(-1))
        total += torch.stack(((nll * mask).sum(), (matches[:, :, 0] & mask).sum(),
                              (matches.any(-1) & mask).sum(), mask.sum()))
    net.train()
    nll, top1, top5, count = total.tolist()
    if not count:
        raise ValueError("No known validation characters")
    return nll / count, top1 / count, top5 / count


def run(a):
    torch.manual_seed(a.seed)
    device = torch.device(a.device)
    gpu = device.type == "cuda"
    if gpu and not (torch.cuda.is_available() and torch.cuda.is_bf16_supported()):
        raise RuntimeError("Install a CUDA-enabled PyTorch build with BF16 support, or use --device cpu for testing.")
    if gpu:
        print(torch.cuda.get_device_name(0), torch.__version__, torch.version.cuda)
        torch.set_float32_matmul_precision("high")
    else:
        torch.set_num_threads(2)
    work = a.work
    vocab = (work / "vocab.txt").read_text(encoding="utf8")
    assert len(vocab) == len(set(vocab)) == 5628

    def dataset(name, width):
        return np.memmap(work / (name + ".bin"), dtype="<u2", mode="r").reshape(-1, width)

    train = dataset("train", 25)
    val = dataset("val", 25)
    pairs = dataset("pairs", 51) if a.stage == 2 else None
    base = a.lr or (.0006 if a.stage == 1 else .00003)
    steps = a.steps
    if steps is None:
        if pairs is None:
            sample = train[:100000, 1:]
            avg = ((sample != PAD) & (sample != UNK)).sum() / len(sample)
            steps = math.ceil(a.tokens / (a.batch * a.accum * max(avg, 1)))
        else:
            steps = math.ceil(len(pairs) / (a.batch * a.accum))
    assert min(a.batch, a.accum, steps, a.eval_every) > 0
    best_file = work / f"stage{a.stage}.pt"
    resume_file = work / f"resume{a.stage}.pt"
    state = None
    if a.resume or a.stage == 2:
        path = resume_file if a.resume else work / "stage1.pt"
        net, previous = load_checkpoint(path)
        if vocab != previous:
            raise ValueError("Checkpoint vocabulary mismatch")
        if a.resume:
            state = torch.load(path, map_location="cpu", weights_only=True)
    else:
        net = ShuiNext()
    net.to(device)
    optim = torch.optim.AdamW(net.parameters(), lr=base, betas=(.9, .95), weight_decay=.1, fused=gpu)
    start, best = 0, float("inf")
    if state:
        start, best = state["step"], state["best"]
        optim.load_state_dict(state["optimizer"])
        torch.set_rng_state(state["rng"])
        if gpu:
            torch.cuda.set_rng_state(state["gpu_rng"])
    print(f"stage={a.stage} steps={steps} resume={start} batch={a.batch} accum={a.accum} params=5385728")
    if start >= steps:
        return
    # Sampling is step-indexed, including a deterministic shuffle for each pair epoch.
    perm, epoch = None, -1
    then = time.monotonic()
    warm = max(1, int(steps * .03))
    for step in range(start, steps):
        factor = min((step + 1) / warm, 1.) * (.55 + .45 * math.cos(
            math.pi * max(0, step - warm) / max(1, steps - warm)))
        optim.param_groups[0]["lr"] = base * factor
        optim.zero_grad(set_to_none=True)
        rng = np.random.default_rng(a.seed + step)
        for micro in range(a.accum):
            rows = torch.tensor(train[rng.integers(len(train), size=a.batch)].astype(np.int64), device=device)
            with torch.autocast(device_type=device.type, dtype=torch.bfloat16, enabled=gpu):
                loss = lm_loss(net, rows)
                if pairs is not None:
                    epoch_id, offset = divmod((step * a.accum + micro) * a.batch, len(pairs))
                    if epoch != epoch_id:
                        epoch = epoch_id
                        perm = np.random.default_rng(a.seed + epoch).permutation(len(pairs))
                    batch = torch.tensor(pairs[perm[offset:offset+a.batch]].astype(np.int64), device=device)
                    ranking, win = pair_loss(net, batch)
                    loss = .5 * loss + .5 * ranking
            (loss / a.accum).backward()
        torch.nn.utils.clip_grad_norm_(net.parameters(), 1., error_if_nonfinite=True)
        optim.step()
        if (step + 1) % 50 == 0 or step == start:
            print(f"{step+1}/{steps} loss={loss.item():.4f} time={time.monotonic()-then:.1f}s",
                  "" if pairs is None else f"train_pair_win={win.item():.3f}", flush=True)
        if (step + 1) % a.eval_every == 0 or step + 1 == steps:
            nll, hit1, hit5 = evaluate(net, val, device, a.batch)
            print(f"validation nll={nll:.4f} next@1={hit1:.3%} next@5={hit5:.3%}", flush=True)
            ckpt = dict(model=net.state_dict(), vocab=vocab, step=step+1, val_nll=nll)
            if nll < best:
                best = nll
                save(best_file, ckpt)
            save(resume_file, dict(**ckpt, best=best, optimizer=optim.state_dict(),
                                   rng=torch.get_rng_state(), gpu_rng=torch.cuda.get_rng_state() if gpu else None))
    print("Lowest validation NLL:", best_file)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--work", type=Path, default=HERE / "work")
    p.add_argument("--stage", type=int, choices=[1, 2], required=True)
    p.add_argument("--batch", type=int, default=128)
    p.add_argument("--accum", type=int, default=4)
    p.add_argument("--tokens", type=int, default=200_000_000)
    p.add_argument("--steps", type=int)
    p.add_argument("--eval-every", type=int, default=500)
    p.add_argument("--lr", type=float)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--device", choices=["cpu", "cuda"], default="cuda")
    p.add_argument("--resume", action="store_true")
    run(p.parse_args())
