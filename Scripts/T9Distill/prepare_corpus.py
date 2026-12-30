"""Prepare large-scale Chinese conversational & daily text corpus for T9 V2 distillation.

V2 upgrades:
1. Streams 4 verified public Chinese datasets (Zhihu-KOL + Firefly-1.1M + Belle-2M + Wiki-CN)
   to reach 50M-80M+ clean Chinese tokens (~8-10x larger than V1).
2. Uses teacher EOS token as sentence boundary separator so training and inference prefixes match 100%.
3. Strictly excludes every sentence in Scripts/T9Benchmark/corpus_default.tsv (zero test leakage).
"""
from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

import numpy as np
from datasets import load_dataset
from tqdm import tqdm
from transformers import AutoTokenizer

ROOT = Path(__file__).resolve().parents[2]
BENCHMARK_CORPUS = ROOT / "Scripts/T9Benchmark/corpus_default.tsv"
HANZI_RATIO_RE = re.compile(r"[\u4e00-\u9fff]")


def load_excluded_sentences() -> set[str]:
    excluded: set[str] = set()
    if not BENCHMARK_CORPUS.exists():
        return excluded
    for line in BENCHMARK_CORPUS.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) >= 2:
            s = fields[1].strip()
            if len(s) >= 2:
                excluded.add(s)
    return excluded


def is_clean_chinese(text: str, min_len: int = 4, max_len: int = 96) -> bool:
    text = text.strip()
    if not (min_len <= len(text) <= max_len):
        return False
    hanzi = len(HANZI_RATIO_RE.findall(text))
    return hanzi >= max(3, int(len(text) * 0.75))


def iter_open_chinese_texts(max_samples: int, excluded: set[str]):
    """Stream verified open Chinese conversational & general datasets."""
    # (repo, split, columns, share_weight)
    sources = [
        ("wangrui6/Zhihu-KOL", "train", ["INSTRUCTION", "RESPONSE"], 0.35),
        ("YeungNLP/firefly-train-1.1M", "train", ["input", "target"], 0.30),
        ("BelleGroup/train_2M_CN", "train", ["instruction", "output"], 0.25),
        ("pleisto/wikipedia-cn-20230720-filtered", "train", ["completion"], 0.10),
    ]
    yielded = 0
    for ds_name, split, cols, weight in sources:
        if yielded >= max_samples:
            break
        cap = int(max_samples * weight) + 50_000
        print(f"Streaming dataset: {ds_name} (target ~{cap:,} sentences) ...")
        try:
            ds = load_dataset(ds_name, split=split, streaming=True)
        except Exception as exc:
            print(f"  Warning: failed to load {ds_name}: {exc}")
            continue

        src_count = 0
        for row in ds:
            if yielded >= max_samples or src_count >= cap:
                break
            for col in cols:
                val = row.get(col)
                if not isinstance(val, str) or len(val) < 4:
                    continue
                for seg in re.split(r"[\n。！？!?；;]+", val):
                    seg = seg.strip()
                    if not is_clean_chinese(seg):
                        continue
                    if seg in excluded or any(ex in seg for ex in excluded if len(ex) >= 4):
                        continue
                    yield seg
                    yielded += 1
                    src_count += 1
                    if yielded >= max_samples or src_count >= cap:
                        break
        print(f"  -> Collected {src_count:,} sentences from {ds_name} (total={yielded:,})")


def iter_local_corpus(local_path: Path, excluded: set[str]):
    print(f"Reading local corpus: {local_path}")
    with local_path.open("r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            if local_path.suffix == ".jsonl":
                try:
                    obj = json.loads(line)
                    texts = obj if isinstance(obj, list) else [obj.get("text", "")]
                except Exception:
                    continue
            else:
                texts = [line]
            for t in texts:
                if not isinstance(t, str):
                    continue
                t = t.replace(" ", "").strip()
                if is_clean_chinese(t) and t not in excluded:
                    if not any(ex in t for ex in excluded if len(ex) >= 4):
                        yield t


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--teacher", default="Qwen/Qwen2.5-3B-Instruct")
    parser.add_argument("--subvocab", default=str(Path(__file__).resolve().parent / "work/subvocab/subvocab.json"))
    parser.add_argument("--out-dir", default=str(Path(__file__).resolve().parent / "work/data_v2"))
    parser.add_argument("--local-corpus", default="", help="Optional local .txt or .jsonl conversational corpus")
    parser.add_argument("--max-samples", type=int, default=3_000_000)
    parser.add_argument("--seq-len", type=int, default=128)
    parser.add_argument("--val-ratio", type=float, default=0.005)
    args = parser.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    subvocab = json.loads(Path(args.subvocab).read_text(encoding="utf-8"))
    t2s = {int(k): v for k, v in subvocab["teacher_to_student_ids"].items()}
    excluded = load_excluded_sentences()
    print(f"Loaded {len(excluded)} excluded benchmark sentences for zero-leakage guard.")

    tokenizer = AutoTokenizer.from_pretrained(args.teacher, trust_remote_code=False)
    eos_tid = tokenizer.eos_token_id

    if args.local_corpus:
        text_iter = iter_local_corpus(Path(args.local_corpus), excluded)
    else:
        text_iter = iter_open_chinese_texts(args.max_samples, excluded)

    all_tids: list[int] = []
    covered = 0
    total_toks = 0
    count = 0

    for text in tqdm(text_iter, total=args.max_samples, desc="Tokenizing V2"):
        ids = tokenizer.encode(text, add_special_tokens=False)
        if len(ids) < 3:
            continue
        in_sub = sum(1 for tid in ids if tid in t2s)
        if in_sub / len(ids) < 0.92:
            continue
        covered += in_sub
        total_toks += len(ids)
        all_tids.extend(ids)
        # Always separate sentences with EOS so sentence-start prefix matches inference (<|im_end|>)
        all_tids.append(eos_tid)
        count += 1
        if count >= args.max_samples:
            break

    seq_len = args.seq_len
    n_blocks = len(all_tids) // seq_len
    if n_blocks < 200:
        raise RuntimeError(f"Too few token blocks ({n_blocks}); check network or --local-corpus.")

    arr = np.array(all_tids[: n_blocks * seq_len], dtype=np.uint32).reshape(n_blocks, seq_len)
    rng = np.random.default_rng(2026)
    perm = rng.permutation(n_blocks)
    arr = arr[perm]

    n_val = max(256, min(2048, int(n_blocks * args.val_ratio)))
    val_arr = arr[:n_val]
    train_arr = arr[n_val:]

    np.save(out_dir / "train_teacher_ids.npy", train_arr)
    np.save(out_dir / "val_teacher_ids.npy", val_arr)

    meta = {
        "teacher": args.teacher,
        "seq_len": seq_len,
        "sentences": count,
        "train_blocks": int(train_arr.shape[0]),
        "val_blocks": int(val_arr.shape[0]),
        "total_tokens": int(train_arr.size + val_arr.size),
        "subvocab_coverage": round(covered / max(total_toks, 1), 4),
    }
    (out_dir / "corpus_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"Done! V2 Corpus summary:\n{json.dumps(meta, indent=2, ensure_ascii=False)}")


if __name__ == "__main__":
    main()
