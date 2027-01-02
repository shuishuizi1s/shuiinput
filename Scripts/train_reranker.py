#!/usr/bin/env python3
"""
Train the lightweight 18-feature Pairwise Linear + MLP OnDeviceCandidateReranker
from exported JSONL feature groups (strictly disjoint from evaluation corpora).
Outputs calibrated JSON weights loadable directly by `OnDeviceCandidateReranker`.
"""
import argparse
import json
import math
import random
from pathlib import Path


def sigmoid(x):
    if x >= 0:
        z = math.exp(-x)
        return 1.0 / (1.0 + z)
    z = math.exp(x)
    return z / (1.0 + z)


def forward(x, lin, h_w, h_b, out_w):
    d = len(lin)
    score = sum(x[i] * lin[i] for i in range(d))
    acts = []
    pre = []
    for h in range(len(h_b)):
        a = h_b[h] + sum(x[i] * h_w[h][i] for i in range(d))
        pre.append(a)
        act = a if a > 0 else 0.05 * a
        acts.append(act)
        score += act * out_w[h]
    return score, pre, acts


def eval_top1(groups, lin, h_w, h_b, out_w, margin_p26, margin_t9, pen_p26, pen_t9):
    base_hits = 0
    rerank_hits = 0
    fixed = 0
    broken = 0
    for g in groups:
        rows = g["rows"]
        is_t9 = g["mode"] != "pinyin26"
        margin = margin_t9 if is_t9 else margin_p26
        pen = pen_t9 if is_t9 else pen_p26
        base_pos = rows[0]["is_pos"] == 1
        if base_pos:
            base_hits += 1

        s0, _, _ = forward(rows[0]["f"], lin, h_w, h_b, out_w)
        best_idx = 0
        best_val = s0 + margin
        for idx in range(1, len(rows)):
            si, _, _ = forward(rows[idx]["f"], lin, h_w, h_b, out_w)
            adj = si - rows[idx]["rank"] * pen
            if adj > best_val:
                best_val = adj
                best_idx = idx
        new_pos = rows[best_idx]["is_pos"] == 1
        if new_pos:
            rerank_hits += 1
        if not base_pos and new_pos:
            fixed += 1
        elif base_pos and not new_pos:
            broken += 1
    return base_hits, rerank_hits, fixed, broken


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--features", required=True, help="JSONL exported by T9Benchmark --export-rerank-features")
    parser.add_argument("--out", required=True, help="Output JSON weights file")
    parser.add_argument("--epochs", type=int, default=40)
    parser.add_argument("--hidden", type=int, default=4)
    parser.add_argument("--lr", type=float, default=0.04)
    parser.add_argument("--l2", type=float, default=0.004)
    args = parser.parse_args()

    groups = []
    for line in Path(args.features).read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        g = json.loads(line)
        rows = g.get("rows", [])
        if any(r["is_pos"] == 1 for r in rows) and any(r["is_pos"] == 0 for r in rows):
            groups.append(g)

    rng = random.Random(42)
    rng.shuffle(groups)
    split = int(len(groups) * 0.8)
    train_groups = groups[:split]
    val_groups = groups[split:]
    print(f"Loaded {len(groups)} candidate groups -> train={len(train_groups)}, val={len(val_groups)}")
    if not train_groups or not val_groups:
        raise SystemExit("Not enough feature groups to train/validate.")

    d = len(train_groups[0]["rows"][0]["f"])
    H = args.hidden
    lin = [0.0] * d
    # Initialize informative priors
    if d >= 18:
        lin[1] = 0.45  # avgWordGram
        lin[2] = 0.35  # minSeamGram
        lin[5] = 0.25  # avgCharLM
        lin[6] = 0.30  # wordCoverage
        lin[8] = -0.30 # orphanRatio
    h_w = [[rng.uniform(-0.15, 0.15) for _ in range(d)] for _ in range(H)]
    h_b = [0.0] * H
    out_w = [rng.uniform(0.1, 0.25) for _ in range(H)]

    # Build hard pairwise samples (pos vs neg, prioritizing hard negatives ranked ahead of pos)
    pairs = []
    for g in train_groups:
        pos_rows = [r for r in g["rows"] if r["is_pos"] == 1]
        neg_rows = [r for r in g["rows"] if r["is_pos"] == 0]
        for pr in pos_rows:
            for nr in neg_rows:
                # Upweight hard negatives (rank 0 when pos is rank > 0)
                w = 2.0 if (nr["rank"] == 0 and pr["rank"] > 0) else 1.0
                pairs.append((pr["f"], nr["f"], w))
    print(f"Constructed {len(pairs)} training pairs")

    for epoch in range(args.epochs):
        rng.shuffle(pairs)
        lr = args.lr / (1.0 + 0.08 * epoch)
        loss_sum = 0.0
        for xp, xn, w_pair in pairs:
            sp, prep, actp = forward(xp, lin, h_w, h_b, out_w)
            sn, pren, actn = forward(xn, lin, h_w, h_b, out_w)
            diff = sp - sn
            prob = sigmoid(diff)
            loss_sum += -w_pair * math.log(max(1e-9, prob))
            grad = w_pair * (prob - 1.0)  # dL / d(diff)

            # Update linear & MLP weights
            for i in range(d):
                dx = xp[i] - xn[i]
                lin[i] -= lr * (grad * dx + args.l2 * lin[i])
            for h in range(H):
                d_act = actp[h] - actn[h]
                ow_old = out_w[h]
                out_w[h] -= lr * (grad * d_act + args.l2 * out_w[h])
                gp = grad * ow_old * (1.0 if prep[h] > 0 else 0.05)
                gn = -grad * ow_old * (1.0 if pren[h] > 0 else 0.05)
                h_b[h] -= lr * (gp + gn)
                row = h_w[h]
                for i in range(d):
                    row[i] -= lr * (gp * xp[i] + gn * xn[i] + args.l2 * row[i])

        if (epoch + 1) % 10 == 0 or epoch == args.epochs - 1:
            b, r, fx, br = eval_top1(val_groups, lin, h_w, h_b, out_w, 0.35, 0.40, 0.08, 0.07)
            print(f"Epoch {epoch+1:2d}: loss={loss_sum/max(1,len(pairs)):.4f} | val base={b}/{len(val_groups)} -> rerank={r}/{len(val_groups)} (+{fx}/-{br})")

    # Grid-search optimal anti-regression promote margins independently for p26 and t9
    # (stronger anti-regression penalty 2.0x so unknown test sets stay rock-solid).
    p26_val = [g for g in val_groups if g["mode"] == "pinyin26"]
    t9_val = [g for g in val_groups if g["mode"] != "pinyin26"]

    best_mp, best_pp = 0.45, 0.08
    best_p26_obj = -1e9
    for mp in [0.15, 0.25, 0.35, 0.45, 0.55, 0.70, 0.85, 1.00]:
        for pp in [0.04, 0.06, 0.08, 0.12]:
            _, _, fx, br = eval_top1(p26_val, lin, h_w, h_b, out_w, mp, 9.9, pp, 0.08)
            obj = fx - 2.0 * br
            if obj > best_p26_obj:
                best_p26_obj = obj
                best_mp, best_pp = mp, pp

    best_mt, best_pt = 0.35, 0.06
    best_t9_obj = -1e9
    for mt in [0.10, 0.20, 0.30, 0.40, 0.55, 0.70, 0.85]:
        for pt in [0.03, 0.05, 0.08, 0.12]:
            _, _, fx, br = eval_top1(t9_val, lin, h_w, h_b, out_w, 9.9, mt, 0.08, pt)
            obj = fx - 1.8 * br
            if obj > best_t9_obj:
                best_t9_obj = obj
                best_mt, best_pt = mt, pt

    mp, mt, pp, pt = best_mp, best_mt, best_pp, best_pt
    b, r, fx, br = eval_top1(val_groups, lin, h_w, h_b, out_w, mp, mt, pp, pt)
    bp, rp, fxp, brp = eval_top1(p26_val, lin, h_w, h_b, out_w, mp, mt, pp, pt)
    bt, rt, fxt, brt = eval_top1(t9_val, lin, h_w, h_b, out_w, mp, mt, pp, pt)
    print(f"Calibrated val ALL: {b}/{len(val_groups)} ({b*100/max(1,len(val_groups)):.2f}%) -> {r}/{len(val_groups)} ({r*100/max(1,len(val_groups)):.2f}%) | +{fx}/-{br} (net {fx-br:+d})")
    print(f"  p26 (mp={mp}, pp={pp}): {bp}/{len(p26_val)} -> {rp}/{len(p26_val)} (+{fxp}/-{brp})")
    print(f"  t9  (mt={mt}, pt={pt}): {bt}/{len(t9_val)} -> {rt}/{len(t9_val)} (+{fxt}/-{brt})")

    out_obj = {
        "linear": [round(v, 5) for v in lin],
        "hiddenW": [[round(v, 5) for v in row] for row in h_w],
        "hiddenB": [round(v, 5) for v in h_b],
        "outW": [round(v, 5) for v in out_w],
        "promoteMarginP26": mp,
        "promoteMarginT9": mt,
        "rankPenaltyP26": pp,
        "rankPenaltyT9": pt,
    }
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(out_obj, indent=2), encoding="utf-8")
    print(f"Saved trained weights -> {args.out}")


if __name__ == "__main__":
    main()
