"""Build disjoint character LM splits and same-code pair data without loading a teacher."""
import argparse
import json
import random
import re
import struct
import zlib
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HAN = re.compile(r"[\u3400-\u9fff]+")
DIGITS = str.maketrans("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999")


def seed_data():
    bundled = HERE / "seed.json"
    if bundled.exists():
        return json.loads(bundled.read_text(encoding="utf8"))
    data = (ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9").read_bytes()
    fmt, phrases, records, length = struct.unpack_from("<4sIII", data)
    if fmt not in (b"T9C3", b"T9C4"):
        raise ValueError("Expected the project's T9C3 or T9C4 lexicon")
    start = 24 + 8 * phrases + 4097 * 4 + records * 4
    alphabet = [line.split() for line in data[start:start + length].decode().splitlines()]
    freq = Counter()
    path = ROOT / "Resources/RimeData/cn_dicts/8105.dict.yaml"
    for row in path.read_text(encoding="utf8").splitlines():
        fields = row.split("\t")
        if len(fields) >= 3 and len(fields[0]) == 1 and fields[2].isdigit():
            freq[fields[0]] += int(fields[2])
    tests = (ROOT / "Scripts/T9Benchmark/corpus_default.tsv").read_text(encoding="utf8")
    excluded = [r.split("\t")[1] for r in tests.splitlines() if r and not r.startswith("#")]
    # Word-level collisions include alternatives with different syllable counts.
    words = {}
    with (path.parent / "base.dict.yaml").open(encoding="utf8") as f:
        for row in f:
            parts = row.strip().split("\t")
            if len(parts) < 3 or not parts[2].isdigit() or int(parts[2]) < 8000:
                continue
            word, reading = parts[:2]
            code = reading.replace(" ", "")
            if 2 <= len(word) <= 4 and HAN.fullmatch(word) and re.fullmatch("[a-z]+", code):
                if int(parts[2]) > words.get(word, (0, ""))[0]:
                    words[word] = (int(parts[2]), code)
    return {"words": [(w, py) for w, (_, py) in sorted(words.items(), key=lambda e: -e[1][0])],
            "alphabet": alphabet, "fallback": "".join(c for c, _ in freq.most_common()), "exclude": excluded}


def strings(obj):
    if isinstance(obj, str):
        yield obj
    elif isinstance(obj, list):
        for v in obj:
            yield from strings(v)
    elif isinstance(obj, dict):
        for key in ("text", "dialog", "dialogue", "utterances", "messages", "content"):
            if key in obj:
                yield from strings(obj[key])
                break


def rows(path):
    if path.suffix.lower() == ".json":
        import ijson
        with path.open("rb") as f:
            for obj in ijson.items(f, "item"):
                yield from strings(obj)
    else:
        with path.open(encoding="utf-8-sig") as f:
            for line in f:
                if line.strip():
                    yield from strings(json.loads(line) if path.suffix.lower() == ".jsonl" else line)


def is_val(text):
    return zlib.crc32(text.encode()) % 100 == 0


def exclusion_filter(source):
    excluded = set(source["exclude"])
    prefixes = defaultdict(list)
    for text in excluded:
        if len(text) >= 4:
            prefixes[text[:4]].append(text)
    matches = {key: tuple(texts) for key, texts in prefixes.items()}

    def allowed(s):
        if s in excluded:
            return False
        for i in range(len(s) - 3):
            candidates = matches.get(s[i:i+4])
            if candidates and s.startswith(candidates, i):
                return False
        return True

    return allowed


def prepare(inputs, work, pairs, max_pairs, seed):
    work.mkdir(exist_ok=True, parents=True)
    rng = random.Random(seed)
    source = seed_data()
    allowed = exclusion_filter(source)

    def sentences():
        for path in inputs:
            for n, text in enumerate(rows(path), 1):
                if n % 1000000 == 0:
                    print(f"  {path.name}: {n:,} lines", flush=True)
                for span in HAN.findall(text.replace(" ", "")):
                    if len(span) >= 2 and allowed(span):
                        yield span

    print("Pass 1/3: counting characters...", flush=True)
    freq = Counter()
    for text in sentences():
        if not is_val(text):
            freq.update(text)
    if not freq:
        raise ValueError("No Chinese training sentences found")
    alphabet = source["alphabet"]
    vocab = "".join(dict.fromkeys([a[1] for a in alphabet] +
                                 [c for c, _ in freq.most_common()] + list(source["fallback"])))[:5628]
    assert len(vocab) == 5628 and all(a[1] in vocab for a in alphabet)
    ids = {c: i + 4 for i, c in enumerate(vocab)}
    (work / "vocab.txt").write_text(vocab, encoding="utf8")
    # Each row is BOS + up to 24 targets. Padding, EOS and unknown have separate IDs.
    print("Pass 2/3: writing training and validation rows...", flush=True)
    counts = [0, 0]
    with (work / "train.bin").open("wb") as train, (work / "val.bin").open("wb") as val:
        for s in sentences():
            split = int(is_val(s))
            for i in range(0, len(s), 24):
                chunk = s[i:i+24]
                if len(s) > 24 and not allowed(chunk):
                    continue
                row = [1] + [ids.get(c, 3) for c in chunk]
                if len(row) < 25:
                    row.append(2)
                (val if split else train).write(struct.pack("<25H", *(row + [0] * (25 - len(row)))))
                counts[split] += 1
    if min(counts) == 0:
        raise ValueError("Empty train/validation split. Supply more distinct sentences.")
    # High-prior readings only. Both replacements must share the same literal pinyin or T9 key.
    groups = defaultdict(list)
    readings = {}
    for _, c, py, prior in sorted(alphabet, key=lambda a: -int(a[3])):
        readings.setdefault(c, py)
        for key in (py, py.translate(DIGITS)):
            if c not in groups[key] and len(groups[key]) < 12:
                groups[key].append(c)

    for word, py in source["words"]:
        if not all(c in ids for c in word) or not allowed(word):
            continue
        readings[word] = py
        for key in (py, py.translate(DIGITS)):
            if len(groups[key]) < 12:
                groups[key].append(word)

    print("Pass 3/3: making same-code pairs...", flush=True)
    seen = set()
    mined = 0
    with (work / "pairs.bin").open("wb") as output:
        def put(ctx, good, bad):
            if len(seen) >= max_pairs or good == bad or not (1 <= len(good) <= 24 and 1 <= len(bad) <= 24):
                return
            ctx = ctx[-min(6, 24 - max(len(good), len(bad))):] if max(len(good), len(bad)) < 24 else ""
            if (any(c not in ids for c in ctx + good + bad) or
                    any(not allowed(t) or is_val(t) for t in (good, bad, ctx + good, ctx + bad))):
                return
            key = (ctx, good, bad)
            if key in seen:
                return
            seen.add(key)
            row = [len(ctx)]
            for target in (good, bad):
                sample = [1] + [ids[c] for c in ctx + target]
                row.extend(sample + [0] * (25 - len(sample)))
            output.write(struct.pack("<51H", *row))

        for path in pairs:
            with path.open(encoding="utf-8-sig") as f:
                for line in f:
                    if not line.strip() or line.startswith("#"):
                        continue
                    fields = line.rstrip("\r\n").split("\t")
                    if len(fields) == 2:
                        put("", *fields)
                    elif len(fields) == 3:
                        put(*fields)
                    elif len(fields) > 3:
                        ctx, good, first, *pool = fields
                        if good in pool[:6]:
                            wrong = next((s for s in pool[:6] if s != good), None)
                            if wrong:
                                put(ctx, good, wrong)
                    else:
                        raise ValueError("Expected TSV: correct,wrong or context,correct,wrong")
        mined = len(seen)
        if mined < max_pairs:
            for s in sentences():
                if len(seen) >= max_pairs:
                    break
                if not 4 <= len(s) <= 24 or is_val(s):
                    continue
                i = rng.randrange(len(s))
                width = 1
                if rng.random() < .65:
                    spans = [(j, w) for w in (2, 3, 4) for j in range(len(s)-w+1)
                             if s[j:j+w] in readings]
                    if spans:
                        i, width = rng.choice(spans)
                word = s[i:i+width]
                py = readings.get(word)
                if not py:
                    continue
                group = groups[py if rng.random() < .5 else py.translate(DIGITS)]
                choices = [c for c in group if c != word]
                if not choices:
                    continue
                bad = s[:i] + rng.choice(choices) + s[i+width:]
                cut = rng.randint(0, min(i, 6)) if rng.random() < .5 else 0
                put(s[:cut], s[cut:], bad[cut:])
    print(f"train={counts[0]} validation={counts[1]} vocab={len(ids)+4} pairs={len(seen)} mined={mined}")
    if not seen:
        raise ValueError("No usable contrastive pairs. Supply longer sentences or --pairs.")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("corpus", type=Path, nargs="+")
    p.add_argument("--work", type=Path, default=HERE / "work")
    p.add_argument("--pairs", type=Path, action="append", default=[])
    p.add_argument("--max-pairs", type=int, default=200000)
    p.add_argument("--seed", type=int, default=42)
    a = p.parse_args()
    prepare(a.corpus, a.work, a.pairs, a.max_pairs, a.seed)
