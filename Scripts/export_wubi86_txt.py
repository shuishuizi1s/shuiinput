#!/usr/bin/env python3
"""
Export pure 86 Wubi binary-search table (Wubi86.txt) from
Resources/RimeData/wubi86.dict.yaml + Resources/RimeData/wubi86_ext.dict.yaml.

Output format (sorted lexicographically by code, compatible with Wubi86Table.swift):
    <code>\t<word1> <word2> ...
"""

from collections import defaultdict
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
MAIN_DICT = ROOT / "Resources/RimeData/wubi86.dict.yaml"
EXT_DICT = ROOT / "Resources/RimeData/wubi86_ext.dict.yaml"
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Wubi86.txt"

VALID_CODE = re.compile(r"^[a-y]{1,4}$")


def parse_dict(path: Path, source_rank: int):
    in_body = False
    order = 0
    for raw in path.read_text(encoding="utf-8").splitlines():
        if not in_body:
            if raw.strip() == "...":
                in_body = True
            continue
        if not raw or raw.startswith("#"):
            continue
        parts = raw.split("\t")
        if len(parts) < 2:
            continue
        text = parts[0].strip()
        code = parts[1].strip().lower()
        if not text or " " in text or not VALID_CODE.match(code):
            continue
        weight = 0
        if len(parts) >= 3 and parts[2].strip().isdigit():
            weight = int(parts[2].strip())
        yield code, text, weight, source_rank, order
        order += 1


def main():
    # code -> {word: (weight, -source_rank, -order)}
    by_code: dict[str, dict[str, tuple[int, int, int]]] = defaultdict(dict)

    main_count = 0
    for code, text, weight, source_rank, order in parse_dict(MAIN_DICT, source_rank=0):
        main_count += 1
        key = (weight, -source_rank, -order)
        prev = by_code[code].get(text)
        if prev is None or key > prev:
            by_code[code][text] = key

    ext_count = 0
    ext_added = 0
    if EXT_DICT.exists():
        for code, text, weight, source_rank, order in parse_dict(EXT_DICT, source_rank=1):
            ext_count += 1
            key = (weight, -source_rank, -order)
            prev = by_code[code].get(text)
            if prev is None:
                by_code[code][text] = key
                ext_added += 1
            elif key > prev:
                by_code[code][text] = key

    lines = []
    total_pairs = 0
    for code in sorted(by_code.keys()):
        words = sorted(by_code[code].items(), key=lambda kv: kv[1], reverse=True)
        word_list = [w for w, _ in words]
        total_pairs += len(word_list)
        lines.append(f"{code}\t{' '.join(word_list)}\n")

    OUTPUT.write_text("".join(lines), encoding="utf-8")
    print(
        f"Exported Wubi86.txt: {len(lines)} codes, {total_pairs} pairs "
        f"(main={main_count}, ext={ext_count}, ext_new={ext_added}), "
        f"{OUTPUT.stat().st_size / (1024 * 1024):.2f} MB -> {OUTPUT}"
    )


if __name__ == "__main__":
    main()
