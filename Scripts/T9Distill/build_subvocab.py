"""Build a 12,288-token Chinese-focused sub-vocabulary from Qwen2.5.

Why sub-vocabulary instead of training a new tokenizer?
Because every student token ID maps 1-to-1 to an exact teacher token ID in Qwen2.5,
enabling zero-alignment-error token-level KL divergence distillation directly from
Qwen2.5-1.5B / Qwen2.5-3B logits, while shrinking embedding size by 92%.
"""
from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

from transformers import AutoTokenizer

ROOT = Path(__file__).resolve().parents[2]
HANZI_RE = re.compile(r"^[\u4e00-\u9fff]+$")
PURE_PUNCT_OR_SPACE_RE = re.compile(r"^[\s\u3000-\u303f\uff00-\uffef.,!?;:'\"()\-—…《》【】“”‘’、，。！？；：]+$")
TARGET_VOCAB_SIZE = 12288  # multiple of 128 for Tensor Core efficiency


def load_rime_frequencies() -> dict[str, int]:
    """Load word/char frequencies from bundled Rime dictionaries to prioritize common Chinese."""
    freqs: dict[str, int] = {}
    dict_paths = [
        ROOT / "Resources/RimeData/shuishui_pinyin.dict.yaml",
        ROOT / "Resources/RimeData/cn_dicts/base.dict.yaml",
        ROOT / "Resources/RimeData/cn_dicts/ext.dict.yaml",
    ]
    for path in dict_paths:
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            text = parts[0]
            if not HANZI_RE.match(text):
                continue
            weight = 1
            if len(parts) >= 3 and parts[2].isdigit():
                weight = int(parts[2])
            elif len(parts) == 2 and parts[1].isdigit():
                weight = int(parts[1])
            freqs[text] = max(freqs.get(text, 0), weight)
            if len(text) > 1:
                for ch in text:
                    freqs[ch] = freqs.get(ch, 0) + max(1, weight // 10)
    return freqs


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--teacher", default="Qwen/Qwen2.5-1.5B-Instruct")
    parser.add_argument("--vocab-size", type=int, default=TARGET_VOCAB_SIZE)
    parser.add_argument("--out-dir", default=str(Path(__file__).resolve().parent / "work/subvocab"))
    args = parser.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"Loading teacher tokenizer: {args.teacher}")
    tokenizer = AutoTokenizer.from_pretrained(args.teacher, trust_remote_code=False)
    rime_freqs = load_rime_frequencies()
    print(f"Loaded {len(rime_freqs):,} Chinese entries from Rime dictionaries")

    selected: list[int] = []
    seen: set[int] = set()

    def add_id(tid: int) -> None:
        if tid is not None and 0 <= tid < len(tokenizer) and tid not in seen:
            seen.add(tid)
            selected.append(tid)

    # 1. Special tokens (EOS / PAD / IM_START / IM_END)
    for tok_str in [
        tokenizer.eos_token,
        tokenizer.pad_token,
        "<|endoftext|>",
        "<|im_start|>",
        "<|im_end|>",
    ]:
        if tok_str:
            add_id(tokenizer.convert_tokens_to_ids(tok_str))

    # Reserve student ID 0 as UNK/PAD fallback if needed (map to eos_token_id in teacher)
    eos_tid = tokenizer.eos_token_id
    add_id(eos_tid)

    # 2. Essential punctuation, digits, quotes, newlines (needed for natural prompt & EOS closure)
    essential_strs = [
        "\n", " ", "，", "。", "！", "？", "、", "：", "；", "“", "”", "‘", "’",
        "（", "）", "《", "》", "—", "…", ",", ".", "!", "?", ":", ";", "\"", "'",
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    ]
    for s in essential_strs:
        ids = tokenizer.encode(s, add_special_tokens=False)
        for tid in ids:
            add_id(tid)

    # 3. Rank all pure-Hanzi tokens in Qwen2.5 vocab by Rime frequency + native BPE rank
    hanzi_candidates: list[tuple[float, int, str]] = []
    punct_candidates: list[tuple[int, int]] = []

    vocab_size_teacher = len(tokenizer)
    for tid in range(vocab_size_teacher):
        if tid in seen:
            continue
        piece = tokenizer.decode([tid], skip_special_tokens=False)
        if not piece or "\ufffd" in piece:
            continue
        if HANZI_RE.match(piece):
            # Combine Rime frequency with native Qwen BPE merge order (lower tid = more frequent)
            freq = rime_freqs.get(piece, 0)
            is_single = 1 if len(piece) == 1 else 0
            # Prioritize common single chars (so every valid syllable is reachable) + high-freq words
            score = (
                (1e9 if (is_single and freq > 0) else 0.0)
                + float(freq) * (2.0 if len(piece) <= 3 else 1.0)
                + max(0.0, 200000.0 - float(tid)) * 0.5
            )
            hanzi_candidates.append((score, tid, piece))
        elif PURE_PUNCT_OR_SPACE_RE.match(piece) and len(piece) <= 2:
            punct_candidates.append((tid, len(piece)))

    hanzi_candidates.sort(key=lambda x: (-x[0], x[1]))
    punct_candidates.sort(key=lambda x: x[0])

    # Take top Chinese tokens up to target vocab size
    for _, tid, _ in hanzi_candidates:
        if len(selected) >= args.vocab_size:
            break
        add_id(tid)

    # Fill any remaining slots with punctuation/common tokens
    for tid, _ in punct_candidates:
        if len(selected) >= args.vocab_size:
            break
        add_id(tid)

    for tid in range(vocab_size_teacher):
        if len(selected) >= args.vocab_size:
            break
        add_id(tid)

    assert len(selected) == args.vocab_size, f"Expected {args.vocab_size}, got {len(selected)}"

    teacher_to_student = {str(tid): sid for sid, tid in enumerate(selected)}
    unk_sid = teacher_to_student[str(eos_tid)]

    # Build token piece list for T9 Trie mapping & inspection
    id_to_piece = [tokenizer.decode([tid], skip_special_tokens=False) for tid in selected]
    hanzi_count = sum(1 for p in id_to_piece if HANZI_RE.match(p))
    single_hanzi = sum(1 for p in id_to_piece if HANZI_RE.match(p) and len(p) == 1)

    meta = {
        "teacher": args.teacher,
        "vocab_size": args.vocab_size,
        "unk_student_id": unk_sid,
        "eos_student_id": teacher_to_student[str(eos_tid)],
        "student_to_teacher_ids": selected,
        "teacher_to_student_ids": teacher_to_student,
        "id_to_piece": id_to_piece,
    }
    meta_path = out_dir / "subvocab.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")

    print(f"Saved sub-vocabulary -> {meta_path}")
    print(f"  Total tokens : {args.vocab_size:,}")
    print(f"  Hanzi tokens : {hanzi_count:,} (single-char: {single_hanzi:,}, multi-char: {hanzi_count - single_hanzi:,})")


if __name__ == "__main__":
    main()
