#!/usr/bin/env python3
"""
Package ShuiShuiInput full offline Rime lexicon files into a single streaming .sspack
archive + manifest.json ready for GitHub Releases (e.g. tag `lexicon-v1`).

Wire format (SSPACK01):
  magic:       8 bytes  b"SSPACK01"
  entry_count: uint32 LE
  entries[entry_count]:
    name_len:  uint16 LE
    name:      UTF-8 bytes (basename only)
    raw_size:  uint64 LE
    comp_size: uint64 LE
    sha256:    32 raw bytes (digest of uncompressed file)
    payload:   raw deflate stream (RFC 1951, wbits=-15, Apple COMPRESSION_ZLIB)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

MAGIC = b"SSPACK01"
CHUNK_SIZE = 256 * 1024

LITE_MANDARIN_REL = "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9"


def compress_file_to_temp(src: Path, level: int) -> tuple[Path, int, int, bytes]:
    raw_size = 0
    comp_size = 0
    sha = hashlib.sha256()
    compressor = zlib.compressobj(level=level, method=zlib.DEFLATED, wbits=-15)

    fd, tmp_name = tempfile.mkstemp(prefix="sspack-entry-")
    tmp_path = Path(tmp_name)
    try:
        with src.open("rb") as fin, os.fdopen(fd, "wb") as fout:
            while True:
                chunk = fin.read(CHUNK_SIZE)
                if not chunk:
                    break
                raw_size += len(chunk)
                sha.update(chunk)
                compressed = compressor.compress(chunk)
                if compressed:
                    fout.write(compressed)
                    comp_size += len(compressed)
            tail = compressor.flush()
            if tail:
                fout.write(tail)
                comp_size += len(tail)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise
    return tmp_path, raw_size, comp_size, sha.digest()


def build_pack(
    files: list[tuple[str, Path]],
    out_dir: Path,
    version: str,
    release_tag: str,
    repo: str,
    level: int,
) -> tuple[Path, Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    archive_name = f"shuishui-lexicon-full-{version}.sspack"
    archive_path = out_dir / archive_name
    manifest_path = out_dir / "manifest.json"

    staged: list[tuple[str, Path, int, int, bytes]] = []
    try:
        for name, src in files:
            if not src.is_file():
                raise FileNotFoundError(f"Missing required lexicon file: {src}")
            tmp_path, raw_size, comp_size, digest = compress_file_to_temp(src, level=level)
            staged.append((name, tmp_path, raw_size, comp_size, digest))
            print(
                f"  packed {name}: {raw_size / (1024 * 1024):.2f} MB -> "
                f"{comp_size / (1024 * 1024):.2f} MB"
            )

        archive_sha = hashlib.sha256()
        with archive_path.open("wb") as fout:
            header = MAGIC + struct.pack("<I", len(staged))
            fout.write(header)
            archive_sha.update(header)

            for name, tmp_path, raw_size, comp_size, digest in staged:
                name_bytes = name.encode("utf-8")
                entry_hdr = struct.pack("<H", len(name_bytes)) + name_bytes + struct.pack(
                    "<QQ", raw_size, comp_size
                ) + digest
                fout.write(entry_hdr)
                archive_sha.update(entry_hdr)
                with tmp_path.open("rb") as fin:
                    while True:
                        chunk = fin.read(CHUNK_SIZE)
                        if not chunk:
                            break
                        fout.write(chunk)
                        archive_sha.update(chunk)
    finally:
        for _, tmp_path, _, _, _ in staged:
            tmp_path.unlink(missing_ok=True)

    archive_size = archive_path.stat().st_size
    total_raw_bytes = sum(item[2] for item in staged)
    manifest = {
        "schemaVersion": 1,
        "version": version,
        "releaseTag": release_tag,
        "archiveFileName": archive_name,
        "archiveURL": f"https://github.com/{repo}/releases/download/{release_tag}/{archive_name}",
        "archiveBytes": archive_size,
        "archiveSHA256": archive_sha.hexdigest(),
        "uncompressedBytes": total_raw_bytes,
        "files": [
            {
                "name": name,
                "bytes": raw_size,
                "sha256": digest.hex(),
            }
            for name, _, raw_size, _, digest in staged
        ],
    }
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return archive_path, manifest_path


def main() -> None:
    parser = argparse.ArgumentParser(description="Build ShuiShuiInput full offline Mandarin_full.t9 .sspack archive")
    parser.add_argument("--version", default="2026.1.13", help="Lexicon bundle version")
    parser.add_argument("--tag", default="lexicon-v1", help="GitHub Releases tag")
    parser.add_argument("--repo", default="shuishuizi1s/shuiinput", help="GitHub owner/repo")
    parser.add_argument("--out-dir", default="build/lexicon-release", help="Output directory")
    parser.add_argument("--level", type=int, default=6, help="zlib compression level (1-9)")
    parser.add_argument("--mandarin-full", default=None, help="Use an already-compiled Mandarin_full.t9 path")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    out_dir = (repo_root / args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.mandarin_full:
        mandarin_full_path = Path(args.mandarin_full).resolve()
    else:
        mandarin_full_path = out_dir / "Mandarin_full.t9"
        print("Step 1/2: Compiling full T9C5 Mandarin_full.t9 (all Rime dicts + full Wanxiang bigrams)...")
        subprocess.run(
            [
                sys.executable,
                str(repo_root / "Scripts/build_t9.py"),
                "--upgrade-from",
                str(repo_root / LITE_MANDARIN_REL),
                "--full",
                "--output",
                str(mandarin_full_path),
            ],
            check=True,
        )

    files = [("Mandarin_full.t9", mandarin_full_path)]

    print(f"Step 2/2: Packaging full offline lexicon pack v{args.version} -> {out_dir}")
    archive_path, manifest_path = build_pack(
        files=files,
        out_dir=out_dir,
        version=args.version,
        release_tag=args.tag,
        repo=args.repo,
        level=args.level,
    )
    print(f"\nDone:")
    print(f"  Model:    {mandarin_full_path} ({mandarin_full_path.stat().st_size / (1024 * 1024):.2f} MB)")
    print(f"  Archive:  {archive_path} ({archive_path.stat().st_size / (1024 * 1024):.2f} MB)")
    print(f"  Manifest: {manifest_path}")
    print(f"\nUpload to GitHub Releases:")
    print(
        f"  gh release create {args.tag} '{archive_path}' '{manifest_path}' "
        f"--repo {args.repo} --title 'ShuiShui Offline Lexicon {args.version}'"
    )


if __name__ == "__main__":
    main()
