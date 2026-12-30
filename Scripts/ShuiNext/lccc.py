"""Pinned LCCC-base train split only. No remote code, login or Hub SDK."""
import argparse
import hashlib
import http.client
import json
import os
import re
import time
import unicodedata
from collections import Counter
from pathlib import Path
from urllib.request import Request, urlopen

REV = "81d998c10513b24cd560be3448d693e80d753fdc"
FILES = (
    ("lccc-train-00000-of-00002.parquet", 339463404,
     "1e8bbfff077ec1a7c74672d156f93b1d443ed8f240383ac3a317eb2afa6a5e5f"),
    ("lccc-train-00001-of-00002.parquet", 293479941,
     "67fe9ee3bd379842002c320154c9bb0db0e8413d95262553aa19f2c431d27620"),
)
CACHE = Path(__file__).resolve().parent / "cache" / "lccc-base"
MB = 1024 * 1024


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(2 * MB), b""):
            h.update(block)
    return h.hexdigest()


def transfer(url, part, size):
    start = part.stat().st_size if part.exists() else 0
    headers = {"Accept-Encoding": "identity", "User-Agent": "ShuiNext-training/2"}
    if start:
        headers["Range"] = f"bytes={start}-"
    with urlopen(Request(url, headers=headers), timeout=60) as response:
        if response.status == 200:
            start = 0  # A server ignoring Range sent a new copy.
        elif response.status == 206:
            span = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", response.headers.get("Content-Range", ""))
            if not span or int(span[1]) != start or int(span[3]) != size:
                raise OSError("Unexpected Content-Range")
        else:
            raise OSError(f"HTTP {response.status}")
        if "text/html" in response.headers.get("Content-Type", ""):
            raise OSError("Expected Parquet, received HTML")
        written = start
        last = time.monotonic()
        with part.open("ab" if start else "wb") as f:
            while True:
                chunk = response.read(MB)
                if not chunk:
                    break
                if written + len(chunk) > size or (written == 0 and not chunk.startswith(b"PAR1")):
                    raise OSError("Invalid Parquet response")
                f.write(chunk)
                written += len(chunk)
                if time.monotonic() - last >= 3 or written == size:
                    print(f"  {written/MB:.1f}/{size/MB:.1f} MiB ({written/size:.1%})", flush=True)
                    last = time.monotonic()
        if written != size:
            raise OSError(f"Partial download: {written}/{size}")


def fetch(cache, spec, attempts=5):
    name, size, sha = spec
    path = cache / name
    part = cache / (name + ".part")
    cache.mkdir(parents=True, exist_ok=True)
    if path.is_file() and path.stat().st_size == size and digest(path) == sha:
        print("Verified cache:", name)
        return path
    override = os.environ.get("HF_ENDPOINT", "").rstrip("/")
    hosts = [override] if override else ["https://huggingface.co", "https://hf-mirror.com"]
    if not all(host.startswith("https://") for host in hosts):
        raise ValueError("HF_ENDPOINT must use HTTPS")
    for attempt in range(attempts):
        host = hosts[attempt % len(hosts)]
        url = f"{host}/datasets/thu-coai/lccc/resolve/{REV}/base/{name}"
        try:
            if part.exists() and part.stat().st_size > size:
                part.unlink()
            offset = part.stat().st_size if part.exists() else 0
            print(f"{name} {host} attempt {attempt+1}/{attempts} offset {offset}", flush=True)
            if offset != size:
                transfer(url, part, size)
            if part.stat().st_size != size or digest(part) != sha:
                part.unlink()
                raise OSError("Checksum mismatch, discarding this transfer")
            part.replace(path)
            return path
        except (OSError, http.client.HTTPException) as error:
            print("Download error:", error, flush=True)
            if attempt + 1 == attempts:
                raise RuntimeError(f"Could not fetch {name}. Check network and restart. Partial data kept.") from error
            time.sleep(min(2 ** attempt, 8))


CLEAN_VERSION = 1
CLEAN_NAME = "clean.txt"
NOISE = re.compile(r"https?[:/]|www\.|t\.cn/|@|\d{7}|转发微博|网页链接|加(?:微信|QQ)|扫码关注", re.I)
PLACEHOLDER = re.compile(r"\[[^\]]{1,32}\]|<[^>]{1,32}>")
REPEAT = re.compile(r"(.)\1{4,}|(.{2,4})\2{3,}")


HAN = re.compile(r"[\u3400-\u9fff]+")


def fragments(text, allowed, stats):
    stats["utterances"] += 1
    compact = "".join(unicodedata.normalize("NFKC", text).split())
    if NOISE.search(compact):
        stats["noisy_turns"] += 1
        return
    for span in HAN.findall(PLACEHOLDER.sub("|", compact)):
        if REPEAT.search(span):
            stats["repetitive"] += 1
            continue
        if not allowed(span):
            stats["excluded"] += 1
            continue
        for i in range(0, len(span), 24):
            chunk = span[i:i+24]
            if len(chunk) < 2:
                stats["short"] += 1
            elif len(span) > 24 and not allowed(chunk):
                stats["excluded"] += 1
            else:
                yield chunk


def clean(paths, cache, source):
    """Deduplicate exact text in independent disk buckets, without keeping the corpus in RAM."""
    from contextlib import ExitStack
    import pyarrow.parquet as pq
    from prepare import exclusion_filter

    allowed = exclusion_filter(source)
    stats = Counter()
    # A deterministic staging area can be overwritten after an interrupted run.
    scratch = cache / "buckets"
    scratch.mkdir(exist_ok=True)
    buckets = [scratch / f"{i}.tmp" for i in range(64)]
    with ExitStack() as stack:
        writers = [stack.enter_context(p.open("wb", buffering=131072)) for p in buckets]
        for path in paths:
            with pq.ParquetFile(path) as table:
                if "dialog" not in table.schema_arrow.names:
                    raise ValueError("Missing LCCC dialog column")
                for batch in table.iter_batches(batch_size=4096, columns=["dialog"]):
                    for dialog in batch.column(0).to_pylist():
                        if not isinstance(dialog, list):
                            raise ValueError("Invalid LCCC dialog")
                        stats["dialogs"] += 1
                        for turn in dialog:
                            for text in fragments(turn, allowed, stats):
                                raw = text.encode("utf8")
                                # Independent of the CRC used for the validation split.
                                bucket = hashlib.blake2s(raw, digest_size=1).digest()[0] % len(buckets)
                                writers[bucket].write(raw + b"\n")
                        if stats["dialogs"] % 100000 == 0:
                            print(f"Cleaning: {stats['dialogs']:,} dialogs", flush=True)

    temp = cache / (CLEAN_NAME + ".tmp")
    with temp.open("wb") as output:
        for i, path in enumerate(buckets, 1):
            seen = set()
            with path.open("rb") as f:
                for line in f:
                    if line in seen:
                        stats["duplicates"] += 1
                        continue
                    seen.add(line)
                    output.write(line)
                    stats["kept"] += 1
            path.unlink()
            if i % 8 == 0:
                print(f"Deduplication: {i}/{len(buckets)}, kept {stats['kept']:,}", flush=True)
    if not stats["kept"]:
        raise ValueError("Cleaning produced no examples")
    temp.replace(cache / CLEAN_NAME)
    return dict(stats)


def ensure_lccc(cache=CACHE):
    from prepare import seed_data

    source = seed_data()
    meta = cache / "clean.json"
    output = cache / CLEAN_NAME
    key = [REV, CLEAN_VERSION, sorted(source["exclude"])]
    if meta.exists() and output.is_file():
        info = json.loads(meta.read_text(encoding="utf8"))
        if info.get("key") == key and info.get("sha256") == digest(output):
            print("Verified clean data:", info["stats"], flush=True)
            return output
    paths = [fetch(cache, spec) for spec in FILES]
    print("Cleaning LCCC-base train...", flush=True)
    stats = clean(paths, cache, source)
    info = {"key": key, "stats": stats, "sha256": digest(output)}
    tmp = meta.with_suffix(".tmp")
    tmp.write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf8")
    tmp.replace(meta)
    print("Cleaned:", stats, flush=True)
    return output


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--cache", type=Path, default=CACHE)
    p.add_argument("--download-only", action="store_true")
    a = p.parse_args()
    if a.download_only:
        for spec in FILES:
            fetch(a.cache, spec)
    else:
        ensure_lccc(a.cache)
