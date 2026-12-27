"""Compile the offline T9 character model. See DEVELOPMENT.md for source files."""
from collections import defaultdict
from hashlib import sha256
from math import log
from pathlib import Path
import struct
import sys

ROOT = Path(__file__).resolve().parents[1]
RIME = ROOT / "Resources/RimeData"
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9"
# Cassotis Lexicon c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a, data/generated (CC BY-SA 4.0).
SOURCES = {
    "dict_char_lm_sc.txt": "77d85609847aca813a376181b26c1aad6bffe37130036475408a47def1ce72d1",
    "dict_conversation_frequency_sc.txt": "10e7d59beebfc42a9983efe3dad909f9c3efe8c03e14e7f41cdbf173d71553de",
}
START, END = "\x02", "\x03"
SCALE = 8


def rows(path):
    for line in path.read_text(encoding="utf-8").split("\n"):
        fields = line.split("\t")
        if not line.startswith("#") and len(fields) >= 2 and fields[1].lstrip("-").isdigit():
            yield fields[0], int(fields[1])


def dictionary(path):
    for line in path.read_text(encoding="utf-8").splitlines():
        fields = line.split("\t")
        if not line.startswith("#") and len(fields) == 3 and fields[2].isdigit():
            yield fields[0], fields[1], int(fields[2])


def compile_model(source):
    for name, digest in SOURCES.items():
        if sha256((source / name).read_bytes()).hexdigest() != digest:
            raise ValueError(f"Unexpected input file: {name}")
    lm = {word: value / 1000 for word, value in rows(source / "dict_char_lm_sc.txt") if len(word) <= 3}
    chat = {word: count for word, count in rows(source / "dict_conversation_frequency_sc.txt")
            if 2 <= len(word) <= 3}

    # 12-bit character IDs. 0 denotes no history, 1/2 are sentence boundaries.
    readings = defaultdict(dict)
    for char, pinyin, count in dictionary(RIME / "cn_dicts/8105.dict.yaml"):
        if char in lm and count:
            readings[char][pinyin] = count
    chars = sorted(readings, key=lambda char: (-lm[char], char))[:4093]
    ids = {char: i for i, char in enumerate([START, END] + chars, 1)}
    alphabet = []
    for char in chars:
        peak = max(readings[char].values())
        for pinyin, count in readings[char].items():
            prior = lm[char] + 0.45 * log(count / peak)
            alphabet.append(f"{ids[char]} {char} {pinyin} {round(SCALE * prior)}\n")

    # Keep existing exact dictionary hits. Five 12-bit IDs fit in a UInt64.
    phrases = set()
    for path in ("cn_dicts/base_mobile.dict.yaml", "shuishui_pinyin.dict.yaml"):
        for word, _, _ in dictionary(RIME / path):
            if 3 <= len(word) <= 5 and all(c in ids for c in word):
                key = 0
                for c in word:
                    key = key << 12 | ids[c]
                phrases.add(key)

    # Store the gain over a shorter history. Unseen pairs have a -0.875
    # penalty, unseen triples add nothing. Quantize to eighths of a log unit.
    buckets = [[] for _ in range(4096)]
    for word in lm.keys() | chat.keys():
        if len(word) < 2 or not all(c in ids for c in word):
            continue
        prev, char = word[-2:]
        if len(word) == 2:
            first = 0
            if prev == START:
                delta = 0.50 * (lm[word] - 9 - lm[char])
            elif char == END:
                delta = 1.1 * (lm[word] + 3)
            else:
                delta = 0.87 * (lm.get(word, lm[char] - 1) - lm[char])
                delta += min(1.6, max(0, chat.get(word, 0) - 200) * 0.008)
        else:
            first = ids[word[0]]
            shorter = lm.get(word[1:], lm[char] - 1)
            delta = 0.77 * (lm.get(word, shorter) - shorter)
            delta += min(2.5, max(0, chat.get(word, 0) - 200) * 0.016)
            if abs(delta) < 0.25:
                continue
        weight = max(-128, min(127, round(SCALE * delta)))
        buckets[ids[prev]].append((first << 20) | (ids[char] << 8) | (weight & 255))

    offsets, records = [0], []
    for bucket in buckets:
        records.extend(sorted(bucket))
        offsets.append(len(records))
    text = "".join(alphabet).encode()
    with OUTPUT.open("wb") as out:
        out.write(struct.pack("<4sIII", b"T9C1", len(phrases), len(records), len(text)))
        out.write(struct.pack(f"<{len(phrases)}Q", *sorted(phrases)))
        out.write(struct.pack("<4097I", *offsets))
        out.write(struct.pack(f"<{len(records)}I", *records))
        out.write(text)
    print(f"{len(chars)} characters, {len(records)} transitions, {OUTPUT.stat().st_size} bytes")


if __name__ == "__main__":
    compile_model(Path(sys.argv[1]))
