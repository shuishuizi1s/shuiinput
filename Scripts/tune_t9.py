#!/usr/bin/env python3
"""Coordinate-descent hyperparameter tuner for T9SentenceDecoder using T9Benchmark."""
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BENCH_BIN = ROOT / ".build/release/T9Benchmark"

TOP1_RE = re.compile(r"睡睡最终\s+Top-1\s*:\s*([\d.]+)%\s*\((\d+)/(\d+)\)")
TOP3_RE = re.compile(r"睡睡最终\s+Top-3\s*:\s*([\d.]+)%\s*\((\d+)/(\d+)\)")
LAT_RE = re.compile(r"平均耗时\s*:\s*([\d.]+)\s*ms")
CAT_RE = re.compile(r"\[([^\]]+)\]\s+Rime@1\s+[\d.]+%\s+\(\d+/\d+\)\s+->\s+睡睡@1\s+([\d.]+)%\s+\((\d+)/(\d+)\)")


def ensure_release_benchmark():
    print("Building T9Benchmark (release)...")
    subprocess.run(["swift", "build", "-c", "release", "--product", "T9Benchmark"], cwd=ROOT, check=True)


def evaluate(params):
    env = os.environ.copy()
    for k, v in params.items():
        env[k] = str(v)
    proc = subprocess.run([str(BENCH_BIN)], cwd=ROOT, env=env, capture_output=True, text=True, check=True)
    out = proc.stdout
    m1 = TOP1_RE.search(out)
    m3 = TOP3_RE.search(out)
    ml = LAT_RE.search(out)
    cats = {m.group(1): (int(m.group(3)), int(m.group(4))) for m in CAT_RE.finditer(out)}
    top1 = (int(m1.group(2)), int(m1.group(3))) if m1 else (0, 1)
    top3 = (int(m3.group(2)), int(m3.group(3))) if m3 else (0, 1)
    lat = float(ml.group(1)) if ml else 0.0
    # Objective: maximize total Top-1, tie-break by Top-3 and validation hits.
    val_hits = cats.get("回归集-验证", (0, 1))[0]
    score = top1[0] * 100 + top3[0] * 5 + val_hits * 2
    return score, top1, top3, lat, cats


def main():
    ensure_release_benchmark()
    current = {
        "T9_WORD_BIGRAM_SCALE": 10,
        "T9_CHAR_BONUS": -4,
        "T9_COMPOUND_THRESHOLD": 24,
        "T9_COMPOUND_DIVISOR": 3,
        "T9_LEXICAL_TIER_BASE": 5,
        "T9_MARGIN_PLAIN": 8,
        "T9_MARGIN_STRONG2": 24,
        "T9_MARGIN_PHRASE": 34,
        "T9_LENGTH_SLACK": 2,
    }
    search_space = {
        "T9_WORD_BIGRAM_SCALE": [0, 6, 10, 14, 18, 24],
        "T9_CHAR_BONUS": [-6, -5, -4, -3, -2],
        "T9_LEXICAL_TIER_BASE": [4, 5, 6],
        "T9_COMPOUND_THRESHOLD": [20, 24, 28],
        "T9_COMPOUND_DIVISOR": [2, 3, 4],
        "T9_MARGIN_PLAIN": [4, 6, 8, 10, 12],
        "T9_MARGIN_STRONG2": [16, 20, 24, 28],
        "T9_MARGIN_PHRASE": [26, 30, 34, 38],
        "T9_LENGTH_SLACK": [0, 1, 2, 3],
    }

    best_score, top1, top3, lat, cats = evaluate(current)
    print(f"Baseline: Top1={top1[0]}/{top1[1]} ({100*top1[0]/top1[1]:.2f}%) Top3={top3[0]}/{top3[1]} ({100*top3[0]/top3[1]:.2f}%) lat={lat:.2f}ms")

    for round_idx in range(2):
        improved = False
        print(f"\n--- Coordinate Descent Round {round_idx + 1} ---")
        for key, candidates in search_space.items():
            orig = current[key]
            best_val = orig
            for val in candidates:
                if val == orig:
                    continue
                trial = dict(current)
                trial[key] = val
                sc, t1, t3, lt, _ = evaluate(trial)
                if sc > best_score:
                    best_score = sc
                    best_val = val
                    top1, top3, lat = t1, t3, lt
                    improved = True
                    print(f"  + {key}={val} -> Top1={t1[0]}/{t1[1]} ({100*t1[0]/t1[1]:.2f}%) Top3={t3[0]}/{t3[1]} ({100*t3[0]/t3[1]:.2f}%) lat={lt:.2f}ms")
            current[key] = best_val
        if not improved:
            break

    print("\n=== Best Parameters ===")
    for k, v in current.items():
        print(f"  {k} = {v}")
    _, top1, top3, lat, cats = evaluate(current)
    print(f"Final: Top1={top1[0]}/{top1[1]} ({100*top1[0]/top1[1]:.2f}%) Top3={top3[0]}/{top3[1]} ({100*top3[0]/top3[1]:.2f}%) lat={lat:.2f}ms")
    for name, (hit, total) in cats.items():
        print(f"  [{name}] {100*hit/total:.1f}% ({hit}/{total})")


if __name__ == "__main__":
    main()
