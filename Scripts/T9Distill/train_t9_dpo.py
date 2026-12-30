"""Stage-2 T9 Collision Hard-Negative Contrastive / DPO Fine-Tuning.

Takes the Stage-1 distilled 23M Qwen2 student and sharpens its discrimination on
same-T9-digit ambiguous collisions (e.g. '今天加班到九点' vs '今天加班到酒店',
'我在楼下等你' vs '我在楼下的秘密') without adding a single byte to model size.

Loss:
    L = softplus( -beta * ( (logP(y+) - logP(y-)) - margin ) ) + sft_weight * NLL(y+)
"""
from __future__ import annotations

import argparse
from collections import defaultdict
import json
import os
import random
import re
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset
from transformers import AutoTokenizer, Qwen2ForCausalLM

ROOT = Path(__file__).resolve().parents[2]
BENCHMARK_CORPUS = ROOT / "Scripts/T9Benchmark/corpus_default.tsv"
HANZI_RE = re.compile(r"^[\u4e00-\u9fff]+$")

LETTER_TO_DIGIT = {
    "a": "2", "b": "2", "c": "2",
    "d": "3", "e": "3", "f": "3",
    "g": "4", "h": "4", "i": "4",
    "j": "5", "k": "5", "l": "5",
    "m": "6", "n": "6", "o": "6",
    "p": "7", "q": "7", "r": "7", "s": "7",
    "t": "8", "u": "8", "v": "8",
    "w": "9", "x": "9", "y": "9", "z": "9",
}


def py_to_digits(py: str) -> str:
    return "".join(LETTER_TO_DIGIT[c] for c in py.lower() if c in LETTER_TO_DIGIT)


def load_t9_collision_tables() -> tuple[dict[str, str], dict[str, list[str]]]:
    """Build word -> T9 digits AND T9 digits -> high-frequency colliding Chinese words."""
    word_to_digits: dict[str, str] = {}
    digits_to_words_freq: dict[str, list[tuple[int, str]]] = defaultdict(list)

    dict_paths = [
        ROOT / "Resources/RimeData/shuishui_pinyin.dict.yaml",
        ROOT / "Resources/RimeData/cn_dicts/base.dict.yaml",
    ]
    seen_word: dict[str, int] = {}
    for path in dict_paths:
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            text, py = parts[0], parts[1]
            if not (1 <= len(text) <= 4) or not HANZI_RE.match(text):
                continue
            freq = int(parts[2]) if len(parts) >= 3 and parts[2].isdigit() else 500
            if len(text) == 1 and freq < 5000:
                continue
            if len(text) >= 2 and freq < 1500:
                continue
            syls = py.strip().split()
            if len(syls) != len(text):
                continue
            d = "".join(py_to_digits(s) for s in syls)
            if not d:
                continue
            if freq > seen_word.get(text, 0):
                seen_word[text] = freq
                word_to_digits[text] = d
                digits_to_words_freq[d].append((freq, text))

    digits_to_words: dict[str, list[str]] = {}
    for d, items in digits_to_words_freq.items():
        items.sort(key=lambda x: -x[0])
        uniq = []
        s = set()
        for _, w in items:
            if w not in s:
                s.add(w)
                uniq.append(w)
            if len(uniq) >= 12:
                break
        if len(uniq) >= 2:
            digits_to_words[d] = uniq

    return word_to_digits, digits_to_words


def generate_t9_collision_negative(
    sentence: str,
    word_to_digits: dict[str, str],
    digits_to_words: dict[str, list[str]],
    rng: random.Random,
) -> str | None:
    """Replace 1-2 spans in `sentence` with different high-freq words sharing identical T9 digits."""
    n = len(sentence)
    candidates: list[tuple[int, int, list[str]]] = []
    for i in range(n):
        for span in (4, 3, 2, 1):
            if i + span > n:
                continue
            sub = sentence[i : i + span]
            d = word_to_digits.get(sub)
            if not d:
                continue
            peers = digits_to_words.get(d)
            if not peers:
                continue
            alts = [w for w in peers if w != sub]
            if alts:
                candidates.append((i, i + span, alts))

    if not candidates:
        return None

    # Prefer multi-char span collisions (much harder & more realistic for T9)
    multi = [c for c in candidates if (c[1] - c[0]) >= 2]
    pool = multi if multi else candidates
    i, j, alts = rng.choice(pool)
    replacement = rng.choice(alts[:6])
    neg = sentence[:i] + replacement + sentence[j:]
    return neg if neg != sentence else None


def load_excluded_sentences() -> set[str]:
    excluded: set[str] = set()
    if not BENCHMARK_CORPUS.exists():
        return excluded
    for line in BENCHMARK_CORPUS.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2 and len(parts[1].strip()) >= 2:
            excluded.add(parts[1].strip())
    return excluded


class PairDataset(Dataset):
    def __init__(self, pairs: list[tuple[list[int], list[int]]]):
        self.pairs = pairs

    def __len__(self) -> int:
        return len(self.pairs)

    def __getitem__(self, idx: int):
        return self.pairs[idx]


def collate_pairs(batch, pad_id: int):
    pos_seqs = [b[0] for b in batch]
    neg_seqs = [b[1] for b in batch]
    max_pos = max(len(s) for s in pos_seqs)
    max_neg = max(len(s) for s in neg_seqs)

    def pad_to(seqs, max_len):
        arr = torch.full((len(seqs), max_len), pad_id, dtype=torch.long)
        mask = torch.zeros((len(seqs), max_len), dtype=torch.bool)
        for i, s in enumerate(seqs):
            arr[i, : len(s)] = torch.tensor(s, dtype=torch.long)
            mask[i, : len(s)] = True
        return arr, mask

    pos_ids, pos_mask = pad_to(pos_seqs, max_pos)
    neg_ids, neg_mask = pad_to(neg_seqs, max_neg)
    return pos_ids, pos_mask, neg_ids, neg_mask


def sequence_logprob(model: Qwen2ForCausalLM, input_ids: torch.Tensor, mask: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Compute per-sequence sum log-prob and average NLL over non-pad target tokens."""
    inp = input_ids[:, :-1]
    tgt = input_ids[:, 1:]
    tgt_mask = mask[:, 1:]

    logits = model(input_ids=inp).logits
    log_probs = F.log_softmax(logits.float(), dim=-1)
    tok_lp = log_probs.gather(-1, tgt.unsqueeze(-1)).squeeze(-1) * tgt_mask.float()
    seq_lp = tok_lp.sum(dim=-1)
    avg_nll = -seq_lp / tgt_mask.float().sum(dim=-1).clamp(min=1.0)
    return seq_lp, avg_nll


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ckpt", default=str(Path(__file__).resolve().parent / "work/checkpoints/shuishui-t9-v2-46m/best"))
    parser.add_argument("--data-dir", default=str(Path(__file__).resolve().parent / "work/data_v2"))
    parser.add_argument("--out-dir", default=str(Path(__file__).resolve().parent / "work/checkpoints/shuishui-t9-v2-46m/dpo_best"))
    parser.add_argument("--hard-negatives-tsv", default="", help="Optional TSV of mined (positive\\tnegative) T9 pairs")
    parser.add_argument("--max-pairs", type=int, default=120_000)
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--epochs", type=int, default=1)
    parser.add_argument("--lr", type=float, default=3e-5)
    parser.add_argument("--beta", type=float, default=0.2)
    parser.add_argument("--margin", type=float, default=1.0)
    parser.add_argument("--sft-weight", type=float, default=0.6)
    args = parser.parse_args()

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    ckpt = Path(args.ckpt)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    subvocab = json.loads((ckpt / "subvocab.json").read_text(encoding="utf-8"))
    teacher_name = subvocab["teacher"]
    t2s = {int(k): int(v) for k, v in subvocab["teacher_to_student_ids"].items()}
    eos_sid = int(subvocab["eos_student_id"])
    unk_sid = int(subvocab["unk_student_id"])

    try:
        tokenizer = AutoTokenizer.from_pretrained(teacher_name, trust_remote_code=False, local_files_only=True)
    except Exception:
        tokenizer = AutoTokenizer.from_pretrained(teacher_name, trust_remote_code=False)
    excluded = load_excluded_sentences()
    word_to_digits, digits_to_words = load_t9_collision_tables()
    print(f"Loaded T9 collision table: {len(word_to_digits):,} words, {len(digits_to_words):,} colliding digit keys")

    def encode_student(text: str) -> list[int] | None:
        tids = tokenizer.encode(text, add_special_tokens=False)
        if not tids or len(tids) > 48:
            return None
        sids = [eos_sid]
        for tid in tids:
            sid = t2s.get(tid)
            if sid is None:
                return None
            sids.append(sid)
        sids.append(eos_sid)
        return sids

    pairs: list[tuple[list[int], list[int]]] = []
    rng = random.Random(2026)

    # 1. Optional mined hard-negative pairs from real decoder errors
    if args.hard_negatives_tsv and Path(args.hard_negatives_tsv).exists():
        for line in Path(args.hard_negatives_tsv).read_text(encoding="utf-8").splitlines():
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            pos, neg = parts[0].strip(), parts[1].strip()
            if pos in excluded or pos == neg:
                continue
            p_ids, n_ids = encode_student(pos), encode_student(neg)
            if p_ids and n_ids:
                pairs.append((p_ids, n_ids))
        print(f"Loaded {len(pairs):,} mined hard-negative pairs from {args.hard_negatives_tsv}")

    # 2. Synthesize T9 same-digit collision pairs from Stage-1 training corpus blocks
    train_blocks = np.load(Path(args.data_dir) / "train_teacher_ids.npy", mmap_mode="r")
    n_blocks = int(train_blocks.shape[0])
    print(f"Synthesizing up to {args.max_pairs:,} T9 collision pairs from {n_blocks:,} corpus blocks...")

    for b_idx in range(n_blocks):
        if len(pairs) >= args.max_pairs:
            break
        decoded = tokenizer.decode(train_blocks[b_idx].tolist(), skip_special_tokens=True)
        for seg in re.split(r"[\n。！？!?，,]+", decoded):
            seg = seg.strip()
            if not (4 <= len(seg) <= 24) or not HANZI_RE.match(seg):
                continue
            if seg in excluded or any(ex in seg for ex in excluded if len(ex) >= 4):
                continue
            neg = generate_t9_collision_negative(seg, word_to_digits, digits_to_words, rng)
            if not neg:
                continue
            p_ids, n_ids = encode_student(seg), encode_student(neg)
            if p_ids and n_ids:
                pairs.append((p_ids, n_ids))
                if len(pairs) >= args.max_pairs:
                    break

    if len(pairs) < 100:
        raise RuntimeError(f"Too few T9 collision pairs generated ({len(pairs)}).")
    print(f"Total Stage-2 T9 collision pairs: {len(pairs):,}")

    model = Qwen2ForCausalLM.from_pretrained(ckpt, use_kernels=False).to(device)
    model.train()

    loader = DataLoader(
        PairDataset(pairs),
        batch_size=args.batch_size,
        shuffle=True,
        collate_fn=lambda b: collate_pairs(b, pad_id=unk_sid),
        num_workers=0 if os.name == "nt" else 2,
        pin_memory=(device.type == "cuda"),
    )
    optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=0.01)

    t0 = time.time()
    step = 0
    for epoch in range(1, args.epochs + 1):
        win_cnt = 0
        tot_cnt = 0
        run_loss = 0.0
        for pos_ids, pos_mask, neg_ids, neg_mask in loader:
            pos_ids, pos_mask = pos_ids.to(device, non_blocking=True), pos_mask.to(device, non_blocking=True)
            neg_ids, neg_mask = neg_ids.to(device, non_blocking=True), neg_mask.to(device, non_blocking=True)

            optimizer.zero_grad(set_to_none=True)
            with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                pos_lp, pos_nll = sequence_logprob(model, pos_ids, pos_mask)
                neg_lp, _ = sequence_logprob(model, neg_ids, neg_mask)
                diff = pos_lp - neg_lp
                pair_loss = F.softplus(-args.beta * (diff - args.margin)).mean()
                sft_loss = pos_nll.mean()
                loss = pair_loss + args.sft_weight * sft_loss

            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            optimizer.step()

            step += 1
            win_cnt += int((diff > 0).sum().item())
            tot_cnt += int(diff.numel())
            run_loss += float(loss.item())

            if step % 200 == 0 or step == 1:
                print(
                    f"Stage-2 Epoch {epoch}/{args.epochs} | step {step} | "
                    f"loss={run_loss/min(step,200):.4f} | pair_win_rate={win_cnt/max(tot_cnt,1)*100:.1f}% | "
                    f"{(time.time()-t0)/60:.1f}m",
                    flush=True,
                )
                run_loss = 0.0

    model.save_pretrained(out_dir)
    (out_dir / "subvocab.json").write_text(json.dumps(subvocab, ensure_ascii=False), encoding="utf-8")
    print(f"Stage-2 T9 DPO fine-tuning complete -> {out_dir}")


if __name__ == "__main__":
    main()
