"""Windows launcher. Automatic LCCC runs resume only with matching training data."""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

import torch

import lccc

HERE = Path(__file__).resolve().parent
PREPARED = ("vocab.txt", "train.bin", "val.bin", "pairs.bin")


def run(script, *args):
    cmd = [sys.executable, "-u", str(HERE / script), *map(str, args)]
    with (LOG_DIR / "training.log").open("a", encoding="utf8", buffering=1) as log:
        print(f"---- {script} ----", file=log)
        with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              env=dict(os.environ, PYTHONUTF8="1"), encoding="utf8",
                              errors="replace") as child:
            for line in child.stdout:
                print(line, end="", flush=True)
                log.write(line)
        if child.returncode:
            sys.exit(f"{script} failed. See {log.name}")


def automatic(a):
    marker = a.work / "auto-ready.json"
    config = dict(revision=lccc.REV, cleaning=lccc.CLEAN_VERSION, tokens=a.tokens,
                  max_pairs=a.max_pairs, batch=a.batch, accum=a.accum,
                  seed=lccc.digest(HERE / "seed.json") if (HERE / "seed.json").exists() else None)
    if marker.exists():
        info = json.loads(marker.read_text(encoding="utf8"))
        if info["config"] != config:
            sys.exit("Run settings changed. Use the original training folder or a new --work.")
        print("Checking prepared training data...", flush=True)
        for name in PREPARED:
            path = a.work / name
            if not path.is_file() or lccc.digest(path) != info["sha256"][name]:
                sys.exit(f"Missing or modified {name}. Restore original data or use a new --work.")
        for stage in (2, 1):
            if (a.work / f"resume{stage}.pt").is_file():
                if not (a.work / f"stage{stage}.pt").is_file():
                    sys.exit(f"Missing best checkpoint stage{stage}.pt. Restore before resuming.")
                return stage
        return None

    if any(a.work.glob("*.pt")):
        sys.exit("Existing manual checkpoints. Use --resume 1/2 or a new --work.")
    run("lccc.py")
    run("prepare.py", lccc.CACHE / lccc.CLEAN_NAME, "--work", a.work, "--max-pairs", a.max_pairs)
    info = dict(config=config, sha256={f: lccc.digest(a.work / f) for f in PREPARED})
    temp = marker.with_suffix(".tmp")
    temp.write_text(json.dumps(info, indent=2), encoding="utf8")
    temp.replace(marker)
    return None


def pipeline(a):
    if not a.smoke:
        if not torch.cuda.is_available() or not torch.cuda.is_bf16_supported():
            sys.exit("CUDA BF16 unavailable. Check NVIDIA driver and CUDA-enabled torch.")
        print(torch.cuda.get_device_name(0), torch.__version__, torch.version.cuda, flush=True)
        torch.ones(8, device="cuda").sum().item()
    else:
        a.batch, a.accum = 8, 1
    common = ["--work", a.work]
    if a.auto:
        a.resume = automatic(a)
    elif not a.resume and not a.start_stage2:
        files = a.corpus or sorted(f for f in (HERE / "data").glob("*") if f.suffix.lower() in {".txt", ".jsonl", ".json"})
        if a.smoke and not a.corpus:
            import random
            from prepare import seed_data
            rng = random.Random(42)
            chars = [r[1] for r in seed_data()["alphabet"]]
            fixture = a.work / "fixture.txt"
            fixture.write_text("\n".join("".join(rng.choices(chars, k=12)) for _ in range(1200)), encoding="utf8")
            files = [fixture]
        if not a.smoke and (any(a.work.glob("*.pt")) or (a.work / "auto-ready.json").exists()):
            sys.exit("Training data already exists. Select --resume 1/2, --start-stage2 or a new --work.")
        if not files:
            run("lccc.py")
            files = [lccc.CACHE / lccc.CLEAN_NAME]
        extra = [v for path in a.pairs for v in ("--pairs", path)]
        run("prepare.py", *files, *common, *extra, "--max-pairs", a.max_pairs)
    for stage in range(2 if a.start_stage2 else a.resume or 1, 3):
        flags = ["--resume"] if stage == a.resume else []
        if a.smoke:
            flags += ["--device", "cpu", "--steps", "2"]
        run("train.py", *common, "--stage", stage, "--tokens", a.tokens, "--batch", a.batch,
            "--accum", a.accum, "--eval-every", 250 if stage == 1 else 100, *flags)
        checkpoint = a.work / f"stage{stage}.pt"
        pools = sorted((HERE / "evaluation").glob("*.tsv"))
        if pools:
            run("evaluate.py", checkpoint, *pools)
        print("Saved", checkpoint, flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("corpus", type=Path, nargs="*")
    p.add_argument("--work", type=Path, default=HERE / "work")
    p.add_argument("--pairs", type=Path, action="append", default=[])
    p.add_argument("--tokens", type=int, default=200000000)
    p.add_argument("--max-pairs", type=int, default=200000)
    p.add_argument("--batch", type=int, default=128)
    p.add_argument("--accum", type=int, default=4)
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--auto", action="store_true", help="LCCC only, automatically resume matching checkpoints")
    mode.add_argument("--resume", type=int, choices=[1, 2])
    mode.add_argument("--start-stage2", action="store_true")
    mode.add_argument("--smoke", action="store_true", help="temporary CPU pipeline check, never for shipping")
    a = p.parse_args()
    if a.auto and (a.corpus or a.pairs):
        p.error("--auto uses only LCCC. For custom data use a separate --work without --auto.")
    if a.smoke:
        a.work = a.work / "smoke"
    a.work.mkdir(exist_ok=True, parents=True)
    LOG_DIR = a.work
    if os.name == "nt":
        import msvcrt
        lock = (a.work / "pipeline.lock").open("a+b")
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError:
            sys.exit("Training already running in this folder.")
    pipeline(a)
