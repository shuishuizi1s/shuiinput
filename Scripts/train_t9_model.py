"""Large-scale offline trainer for Mandarin.t9 (T9C3).

Supports two complementary training data sources:
1. ~1.86M weighted phrases from Resources/RimeData/cn_dicts/
   (base.dict.yaml + ext.dict.yaml + tencent.dict.yaml + shuishui_pinyin.dict.yaml)
2. Million-scale real Chinese conversational sentences (e.g. Tsinghua LCCC JSONL.gz),
   providing true cross-word conversational bigrams, trigrams, and sentence-boundary transitions.

Strictly excludes any T9Benchmark evaluation files (zero test leakage).
"""
import argparse
from collections import Counter, defaultdict
import gzip
import json
from math import log, log2
from pathlib import Path
import pickle
import re
import struct
import time

ROOT = Path(__file__).resolve().parents[1]
RIME = ROOT / "Resources/RimeData"
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9"

SCALE = 8
START_ID = 1
END_ID = 2
CLAUSE_RE = re.compile(r"[\u4e00-\u9fff]{2,32}")

LETTER_TO_DIGIT = {
    "a": 0, "b": 0, "c": 0,
    "d": 1, "e": 1, "f": 1,
    "g": 2, "h": 2, "i": 2,
    "j": 3, "k": 3, "l": 3,
    "m": 4, "n": 4, "o": 4,
    "p": 5, "q": 5, "r": 5, "s": 5,
    "t": 6, "u": 6, "v": 6,
    "w": 7, "x": 7, "y": 7, "z": 7,
}


def encode_t9_digits(pinyin_str):
    digits = []
    for ch in pinyin_str.lower():
        if ch in LETTER_TO_DIGIT:
            digits.append(LETTER_TO_DIGIT[ch])
        elif ch in (" ", "'"):
            continue
        else:
            return None
    n = len(digits)
    if n < 3 or n > 19:
        return None
    packed = 0
    for d in digits:
        packed = (packed << 3) | d
    return (n << 57) | packed


def quantize_tier(count):
    if count <= 0:
        return 1
    return max(1, min(15, round(log2(max(count, 1) / 200.0))))


def read_base_t9(path: Path):
    raw = path.read_bytes()
    magic = raw[:4]
    if magic == b"T9C3":
        _, phrase_count, record_count, text_len, _, _ = struct.unpack_from("<4sIIIII", raw, 0)
        header_size = 24
    elif magic in (b"T9C1", b"T9C2"):
        _, phrase_count, record_count, text_len = struct.unpack_from("<4sIII", raw, 0)
        header_size = 16
    else:
        raise ValueError(f"Unsupported T9 magic: {magic!r}")

    offsets_start = header_size + 8 * phrase_count
    records_start = offsets_start + 4097 * 4
    text_start = records_start + record_count * 4
    text_end = text_start + text_len

    offsets = struct.unpack_from("<4097I", raw, offsets_start)
    records = struct.unpack_from(f"<{record_count}I", raw, records_start)
    text_bytes = raw[text_start:text_end]

    ids = {}
    primary_pinyin = {}
    primary_prior = {}
    for line in text_bytes.decode("utf-8").splitlines():
        fields = line.split(" ")
        if len(fields) == 4:
            cid = int(fields[0])
            ch = fields[1]
            py = fields[2]
            prior = int(fields[3])
            ids[ch] = cid
            if ch not in primary_prior or prior > primary_prior[ch]:
                primary_prior[ch] = prior
                primary_pinyin[ch] = py

    cassotis = {}
    for prev in range(4096):
        start, end = offsets[prev], offsets[prev + 1]
        for idx in range(start, end):
            rec = records[idx]
            older = rec >> 20
            nxt = (rec >> 8) & 0xFFF
            w = rec & 0xFF
            if w >= 128:
                w -= 256
            cassotis[(older, prev, nxt)] = w

    return ids, primary_pinyin, text_bytes, cassotis


def extract_lccc_ngrams(lccc_path: Path, ids: dict, save_path: Path, max_dialogues: int = 0):
    """Stream LCCC jsonl.gz, extract char unigram/bigram/trigram counts across clauses, and cache."""
    t0 = time.time()
    uni = Counter()
    bi = Counter()
    tri = Counter()
    dialogues = 0
    clauses = 0
    chars_total = 0

    # Keep only top counts periodically to keep memory bounded if corpus is huge.
    opener = gzip.open if lccc_path.suffix == ".gz" else open
    with opener(lccc_path, "rt", encoding="utf-8", errors="ignore") as f:
        for line in f:
            dialogues += 1
            if max_dialogues and dialogues > max_dialogues:
                break
            try:
                utterances = json.loads(line)
            except Exception:
                continue
            if not isinstance(utterances, list):
                continue
            for utt in utterances:
                if not isinstance(utt, str):
                    continue
                compact = utt.replace(" ", "")
                for match in CLAUSE_RE.finditer(compact):
                    clause = match.group(0)
                    cids = []
                    ok = True
                    for ch in clause:
                        cid = ids.get(ch)
                        if cid is None:
                            ok = False
                            break
                        cids.append(cid)
                    if not ok:
                        continue
                    clauses += 1
                    n = len(cids)
                    chars_total += n
                    # Sentence boundary START -> first, last -> END
                    bi[(START_ID, cids[0])] += 1
                    bi[(cids[-1], END_ID)] += 1
                    if n >= 2:
                        tri[(START_ID, cids[0], cids[1])] += 1
                        tri[(cids[-2], cids[-1], END_ID)] += 1
                    for i in range(n):
                        uni[cids[i]] += 1
                    for i in range(n - 1):
                        bi[(cids[i], cids[i + 1])] += 1
                    for i in range(n - 2):
                        tri[(cids[i], cids[i + 1], cids[i + 2])] += 1
            if dialogues % 500_000 == 0:
                # Prune singleton trigrams periodically to bound RAM during multi-million extraction.
                if len(tri) > 8_000_000:
                    tri = Counter({k: v for k, v in tri.items() if v >= 3})
                print(f"  processed {dialogues:,} dialogues, {clauses:,} clauses ({time.time()-t0:.1f}s)", flush=True)

    # Prune rare tail before saving compact cache
    bi_pruned = {k: v for k, v in bi.items() if v >= 5}
    tri_pruned = {k: v for k, v in tri.items() if v >= 10}
    payload = {
        "dialogues": dialogues,
        "clauses": clauses,
        "chars_total": chars_total,
        "uni": dict(uni),
        "bi": bi_pruned,
        "tri": tri_pruned,
    }
    save_path.parent.mkdir(parents=True, exist_ok=True)
    with save_path.open("wb") as out:
        pickle.dump(payload, out, protocol=pickle.HIGHEST_PROTOCOL)
    print(
        f"Extracted LCCC n-grams in {time.time()-t0:.1f}s | dialogues={dialogues:,}, clauses={clauses:,}, "
        f"chars={chars_total:,}, bi(>4)={len(bi_pruned):,}, tri(>9)={len(tri_pruned):,} -> {save_path}"
    )
    return payload


def load_all_dictionaries(ids):
    best_count = {}
    best_pinyin = {}
    sources = [
        ("cn_dicts/base.dict.yaml", 1.0, True),
        ("shuishui_pinyin.dict.yaml", 1.5, True),
        ("cn_dicts/ext.dict.yaml", 0.55, True),
        ("cn_dicts/tencent.dict.yaml", 0.40, False),
    ]
    total_rows = 0
    for rel, scale, has_pinyin in sources:
        path = RIME / rel
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line[0] == "#":
                continue
            fields = line.split("\t")
            word = fields[0]
            wlen = len(word)
            if wlen < 2 or wlen > 8:
                continue
            if not all(c in ids for c in word):
                continue
            if has_pinyin:
                if len(fields) < 3 or not fields[2].isdigit():
                    continue
                pinyin = fields[1]
                raw_count = int(fields[2])
            else:
                if len(fields) < 2 or not fields[1].isdigit():
                    continue
                pinyin = None
                raw_count = int(fields[1])
            if raw_count <= 0:
                continue
            total_rows += 1
            eff = max(1, int(raw_count * scale))
            if rel == "shuishui_pinyin.dict.yaml" and 2 <= wlen <= 5:
                eff = max(eff, 12800)
            if eff > best_count.get(word, 0):
                best_count[word] = eff
            if pinyin is not None and (word not in best_pinyin or eff >= best_count[word]):
                best_pinyin[word] = pinyin
    return best_count, best_pinyin, total_rows


def train_transitions(
    ids,
    cassotis,
    best_count,
    alpha,
    bi_blend,
    bi_new_scale,
    tri_new_scale,
    min_bi_mass,
    min_tri_mass,
    sentence_ngrams=None,
    sent_bi_blend=0.35,
    sent_tri_blend=0.40,
    sent_bi_min=40,
    sent_tri_min=30,
):
    uni = defaultdict(float)
    bi = defaultdict(float)
    tri = defaultdict(float)

    for word, count in best_count.items():
        w = float(count) ** alpha
        cids = [ids[c] for c in word]
        for cid in cids:
            uni[cid] += w
        for i in range(len(cids) - 1):
            bi[(cids[i], cids[i + 1])] += w
        for i in range(len(cids) - 2):
            tri[(cids[i], cids[i + 1], cids[i + 2])] += w

    n_uni = sum(uni.values())
    n_bi = sum(bi.values())

    merged = dict(cassotis)
    stats = Counter()

    # 1. Dictionary phrase-level PMI (strong for within-word modern compounds)
    for (p, n), mass in bi.items():
        if mass < min_bi_mass:
            continue
        pmi = log((mass / n_bi) / ((uni[p] / n_uni) * (uni[n] / n_uni)))
        dict_w = max(-128, min(127, round(SCALE * 0.85 * pmi)))
        key = (0, p, n)
        if key in merged:
            old_w = merged[key]
            if dict_w > old_w:
                merged[key] = max(-128, min(127, round((1.0 - bi_blend) * old_w + bi_blend * dict_w)))
                stats["dict_upd_bi"] += 1
        elif dict_w >= 14:
            merged[key] = max(-128, min(127, round(dict_w * bi_new_scale)))
            stats["dict_add_bi"] += 1

    for (o, p, n), mass in tri.items():
        if mass < min_tri_mass:
            continue
        bi_op = bi.get((o, p), 0.0)
        bi_pn = bi.get((p, n), 0.0)
        if bi_op <= 0 or bi_pn <= 0:
            continue
        cond_gain = log((mass / bi_op) / (bi_pn / uni[p]))
        if cond_gain < 0.5:
            continue
        dict_w = max(-128, min(127, round(SCALE * 0.70 * cond_gain)))
        key = (o, p, n)
        if key in merged:
            old_w = merged[key]
            if dict_w > old_w:
                merged[key] = max(-128, min(127, round(0.65 * old_w + 0.35 * dict_w)))
                stats["dict_upd_tri"] += 1
        else:
            new_w = max(-128, min(127, round(dict_w * tri_new_scale)))
            if new_w >= 6:
                merged[key] = new_w
                stats["dict_add_tri"] += 1

    # 2. Million-scale conversational sentence-level PMI (cross-word colloquial flow!)
    if sentence_ngrams is not None:
        s_uni = sentence_ngrams["uni"]
        s_bi = sentence_ngrams["bi"]
        s_tri = sentence_ngrams["tri"]
        sn_uni = float(sum(s_uni.values()))
        sn_bi = float(sum(v for (p, n), v in s_bi.items() if p != START_ID and n != END_ID))
        clauses = float(max(1, sentence_ngrams["clauses"]))

        for (p, n), cnt in s_bi.items():
            if cnt < sent_bi_min:
                continue
            if p == START_ID:
                if n not in s_uni:
                    continue
                # Compare P(n | START) vs unigram P(n); blend gently to preserve balanced sentence-start priors
                pmi = log((cnt / clauses) / (s_uni[n] / sn_uni))
                sent_w = max(-128, min(127, round(SCALE * 0.55 * pmi)))
                key = (0, START_ID, n)
                start_blend = sent_bi_blend * 0.25
                if key in merged:
                    merged[key] = max(-128, min(127, round((1.0 - start_blend) * merged[key] + start_blend * sent_w)))
                    stats["sent_upd_bi"] += 1
                elif abs(sent_w) >= 10:
                    merged[key] = sent_w
                    stats["sent_add_bi"] += 1
                continue
            if n == END_ID:
                if p not in s_uni:
                    continue
                pmi = log((cnt / s_uni[p]) / (clauses / sn_uni))
                sent_w = max(-128, min(127, round(SCALE * 0.75 * pmi)))
                key = (0, p, END_ID)
                if key in merged:
                    merged[key] = max(-128, min(127, round((1.0 - sent_bi_blend) * merged[key] + sent_bi_blend * sent_w)))
                    stats["sent_upd_bi"] += 1
                elif abs(sent_w) >= 8:
                    merged[key] = sent_w
                    stats["sent_add_bi"] += 1
                continue
            if p not in s_uni or n not in s_uni:
                continue
            pmi = log((cnt / sn_bi) / ((s_uni[p] / sn_uni) * (s_uni[n] / sn_uni)))
            sent_w = max(-128, min(127, round(SCALE * 0.87 * pmi)))
            key = (0, p, n)
            if key in merged:
                old_w = merged[key]
                # Sentence-level colloquial data is genuine running text: blend bidirectionally
                # but gently so strong lexical compounds aren't collapsed.
                if sent_w > old_w:
                    merged[key] = max(-128, min(127, round((1.0 - sent_bi_blend) * old_w + sent_bi_blend * sent_w)))
                else:
                    merged[key] = max(-128, min(127, round((1.0 - sent_bi_blend * 0.4) * old_w + (sent_bi_blend * 0.4) * sent_w)))
                stats["sent_upd_bi"] += 1
            elif cnt >= max(sent_bi_min * 3, 120) and (sent_w >= 12 or sent_w <= -14):
                merged[key] = max(-128, min(127, round(sent_w * 0.85)))
                stats["sent_add_bi"] += 1

        for (o, p, n), cnt in s_tri.items():
            if cnt < sent_tri_min:
                continue
            if o == START_ID or n == END_ID:
                continue
            bi_op = s_bi.get((o, p), 0)
            bi_pn = s_bi.get((p, n), 0)
            up = s_uni.get(p, 0)
            if bi_op <= 0 or bi_pn <= 0 or up <= 0:
                continue
            cond_gain = log((cnt / bi_op) / (bi_pn / up))
            if abs(cond_gain) < 0.35:
                continue
            sent_w = max(-128, min(127, round(SCALE * 0.77 * cond_gain)))
            key = (o, p, n)
            if key in merged:
                old_w = merged[key]
                merged[key] = max(-128, min(127, round((1.0 - sent_tri_blend) * old_w + sent_tri_blend * sent_w)))
                stats["sent_upd_tri"] += 1
            elif sent_w >= 6 or sent_w <= -10:
                merged[key] = sent_w
                stats["sent_add_tri"] += 1

    buckets = [[] for _ in range(4096)]
    for (older, prev, nxt), w in merged.items():
        buckets[prev].append((older << 20) | (nxt << 8) | (w & 255))

    offsets, records = [0], []
    for bucket in buckets:
        records.extend(sorted(bucket))
        offsets.append(len(records))

    return offsets, records, stats


def build_phrases_and_lattice(ids, primary_pinyin, best_count, best_pinyin, min_count_2, min_count_345, lattice_min_tier, lattice_cap):
    entries = []
    lattice = []
    for word, count in best_count.items():
        wlen = len(word)
        if wlen < 2 or wlen > 5:
            continue
        min_c = min_count_2 if wlen == 2 else min_count_345
        if count < min_c:
            continue
        tier = quantize_tier(count)
        key = 0
        for c in word:
            key = (key << 12) | ids[c]
        entries.append((key << 4) | tier)

        if 2 <= wlen <= 4 and tier >= lattice_min_tier:
            py = best_pinyin.get(word)
            if py is None:
                if tier >= 6 and all(c in primary_pinyin for c in word):
                    py = " ".join(primary_pinyin[c] for c in word)
            if py is not None:
                digit_key = encode_t9_digits(py)
                if digit_key is not None:
                    payload = (key << 16) | (wlen << 8) | (tier & 0xFF)
                    lattice.append((digit_key, tier, payload))

    entries.sort()
    lattice.sort(key=lambda item: (item[0], -item[1], item[2]))
    capped = []
    prev_key = None
    run = 0
    for digit_key, _, payload in lattice:
        if digit_key == prev_key:
            run += 1
            if run > lattice_cap:
                continue
        else:
            prev_key = digit_key
            run = 1
        capped.append((digit_key, payload))
    return entries, capped


def write_t9c3(output_path: Path, phrases, offsets, records, text_bytes, lattice):
    text_end = 24 + 8 * len(phrases) + 4097 * 4 + 4 * len(records) + len(text_bytes)
    pad = (-text_end) % 8
    with output_path.open("wb") as out:
        out.write(struct.pack("<4sIIIII", b"T9C3", len(phrases), len(records), len(text_bytes), len(lattice), 0))
        out.write(struct.pack(f"<{len(phrases)}Q", *phrases))
        out.write(struct.pack("<4097I", *offsets))
        out.write(struct.pack(f"<{len(records)}I", *records))
        out.write(text_bytes)
        if pad:
            out.write(b"\x00" * pad)
        for digit_key, payload in lattice:
            out.write(struct.pack("<QQ", digit_key, payload))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--extract-lccc", type=Path, default=None)
    parser.add_argument("--save-ngrams", type=Path, default=None)
    parser.add_argument("--max-dialogues", type=int, default=0)
    parser.add_argument("--sentence-ngrams", type=Path, default=None)
    parser.add_argument("--alpha", type=float, default=0.60)
    parser.add_argument("--bi-blend", type=float, default=0.50)
    parser.add_argument("--bi-new-scale", type=float, default=0.95)
    parser.add_argument("--tri-new-scale", type=float, default=0.90)
    parser.add_argument("--min-bi-mass", type=float, default=80.0)
    parser.add_argument("--min-tri-mass", type=float, default=100.0)
    parser.add_argument("--sent-bi-blend", type=float, default=0.35)
    parser.add_argument("--sent-tri-blend", type=float, default=0.40)
    parser.add_argument("--sent-bi-min", type=int, default=40)
    parser.add_argument("--sent-tri-min", type=int, default=30)
    parser.add_argument("--min-count-2", type=int, default=400)
    parser.add_argument("--min-count-345", type=int, default=150)
    parser.add_argument("--lattice-min-tier", type=int, default=4)
    parser.add_argument("--lattice-cap", type=int, default=12)
    args = parser.parse_args()

    t0 = time.time()
    ids, primary_pinyin, text_bytes, cassotis = read_base_t9(args.base)

    if args.extract_lccc is not None:
        if args.save_ngrams is None:
            raise ValueError("--save-ngrams is required with --extract-lccc")
        extract_lccc_ngrams(args.extract_lccc, ids, args.save_ngrams, max_dialogues=args.max_dialogues)
        return

    sentence_ngrams = None
    if args.sentence_ngrams is not None and args.sentence_ngrams.exists():
        with args.sentence_ngrams.open("rb") as f:
            sentence_ngrams = pickle.load(f)

    best_count, best_pinyin, total_rows = load_all_dictionaries(ids)
    offsets, records, stats = train_transitions(
        ids, cassotis, best_count,
        alpha=args.alpha,
        bi_blend=args.bi_blend,
        bi_new_scale=args.bi_new_scale,
        tri_new_scale=args.tri_new_scale,
        min_bi_mass=args.min_bi_mass,
        min_tri_mass=args.min_tri_mass,
        sentence_ngrams=sentence_ngrams,
        sent_bi_blend=args.sent_bi_blend,
        sent_tri_blend=args.sent_tri_blend,
        sent_bi_min=args.sent_bi_min,
        sent_tri_min=args.sent_tri_min,
    )
    phrases, lattice = build_phrases_and_lattice(
        ids, primary_pinyin, best_count, best_pinyin,
        min_count_2=args.min_count_2,
        min_count_345=args.min_count_345,
        lattice_min_tier=args.lattice_min_tier,
        lattice_cap=args.lattice_cap,
    )
    write_t9c3(args.output, phrases, offsets, records, text_bytes, lattice)
    dt = time.time() - t0
    size_mb = args.output.stat().st_size / (1024 * 1024)
    print(
        f"Trained Mandarin.t9 in {dt:.1f}s | dict_rows={total_rows:,} | "
        f"phrases={len(phrases):,}, lattice={len(lattice):,}, transitions={len(records):,} | "
        f"stats={dict(stats)} | size={size_mb:.2f} MB"
    )


if __name__ == "__main__":
    main()
