#!/usr/bin/env python3
"""
Prune a full `Rime::Grammar/1.0` Double-Array Trie (e.g. 366 MB `wanxiang-lts-zh-hans.gram`)
into a compact 35-50 MB iOS mobile `.gram` binary directly consumable by `WanxiangGrammar`.

Binary format (`Rime::Grammar/1.0`, matching `WanxiangGrammar.swift`):
  - Header (44 bytes):
      [0..32)  : ASCII magic "Rime::Grammar/1.0\0..." padded to 32 bytes
      [32..36) : version/flags uint32 (preserved from source)
      [36..40) : daSize uint32 (number of Double-Array uint32 units)
      [40..44) : reserved uint32 (preserved from source)
  - Body (`daSize * 4` bytes):
      Little-endian uint32 Darts-clone Double-Array Trie units.

Usage:
  python3 Scripts/prune_wanxiang_gram.py \
      --input Resources/RimeData/wanxiang-lts-zh-hans.gram \
      --output /tmp/wanxiang-mobile-lite.gram \
      --max-entries 2200000
"""

import argparse
import os
import struct
import sys


HEADER_SIZE = 44
DA_SIZE_OFFSET = 36


def inspect_gram(path: str):
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        header = f.read(HEADER_SIZE)
    if len(header) < HEADER_SIZE or not header.startswith(b"Rime::Grammar/"):
        raise ValueError(f"Not a valid Rime::Grammar/1.0 file: {path}")
    magic = header[:32].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    flags, da_size, reserved = struct.unpack("<III", header[32:44])
    expected = HEADER_SIZE + da_size * 4
    print(f"File     : {path}")
    print(f"Magic    : {magic}")
    print(f"Flags    : {flags} | Reserved: {reserved}")
    print(f"DA Units : {da_size:,} ({da_size * 4 / 1048576:.2f} MB)")
    print(f"Total    : {size / 1048576:.2f} MB (expected {expected / 1048576:.2f} MB)")
    return header, da_size


def main():
    parser = argparse.ArgumentParser(description="Inspect or prune Rime::Grammar/1.0 .gram files for iOS.")
    parser.add_argument("--input", default="Resources/RimeData/wanxiang-lts-zh-hans.gram", help="Input .gram path")
    parser.add_argument("--output", default="", help="Output pruned .gram path (requires dartsclone / build_grammar)")
    parser.add_argument("--min-weight", type=int, default=12000, help="Keep entries with raw scaled log-weight >= min-weight")
    parser.add_argument("--inspect-only", action="store_true", help="Only print header/size diagnostics")
    args = parser.parse_args()

    if not os.path.exists(args.input):
        print(f"ERROR: Input file not found: {args.input}", file=sys.stderr)
        sys.exit(1)

    inspect_gram(args.input)
    if args.inspect_only or not args.output:
        print("\nTip: To emit a ~40 MB mobile .gram, pass --output <path> with `dartsclone` installed (`pip3 install dartsclone`).")
        return

    try:
        import dartsclone  # type: ignore
    except ImportError:
        print(
            "ERROR: `dartsclone` is required to rebuild the Double-Array Trie.\n"
            "Install via: pip3 install dartsclone",
            file=sys.stderr,
        )
        sys.exit(2)

    # Traverse Darts-clone Double-Array Trie and keep high-weight n-grams.
    with open(args.input, "rb") as f:
        header = f.read(HEADER_SIZE)
        da_bytes = f.read()
    da = struct.unpack(f"<{len(da_bytes)//4}I", da_bytes)
    da_size = len(da)

    kept = []
    # Iterative DFS over Darts-clone DA units (bits: has_leaf=0x100, offset=(u>>10)<<((u&0x200)>>6), label=u&0xFF)
    stack = [(0, bytearray())]
    while stack:
        node_pos, prefix = stack.pop()
        unit = da[node_pos]
        offset = (unit >> 10) << ((unit & 0x200) >> 6)
        if unit & 0x100:
            leaf_pos = node_pos ^ offset
            if leaf_pos < da_size:
                val = da[leaf_pos] & 0x7FFFFFFF
                if val >= args.min_weight and len(prefix) > 0:
                    kept.append((bytes(prefix), val))
        for b in range(1, 256):
            nxt = (node_pos ^ offset ^ b)
            if nxt < da_size:
                nu = da[nxt]
                if (nu & 0xFF) == b and (nu & 0x80000000) == 0:
                    stack.append((nxt, prefix + bytes([b])))

    kept.sort(key=lambda kv: kv[0])
    keys = [k for k, _ in kept]
    vals = [v for _, v in kept]
    trie = dartsclone.DoubleArray()
    trie.build(keys, values=vals)
    new_da = trie.array()
    out_header = bytearray(header)
    struct.pack_into("<I", out_header, DA_SIZE_OFFSET, len(new_da))
    with open(args.output, "wb") as out:
        out.write(out_header)
        out.write(struct.pack(f"<{len(new_da)}I", *new_da))
    print(f"Wrote {len(kept):,} entries -> {args.output} ({os.path.getsize(args.output)/1048576:.2f} MB)")


if __name__ == "__main__":
    main()
