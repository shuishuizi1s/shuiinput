"""Offline FP32 replay of the same six-row selection policy as SentenceNetwork.swift."""
import argparse
from pathlib import Path
import torch

from model import load_checkpoint, BOS, UNK


@torch.no_grad()
def replay(net, vocab, file):
    ids = {c: i+4 for i, c in enumerate(vocab)}
    total = before = after = fixed = broken = eligible = recalled = 0
    for line in file.read_text(encoding="utf-8-sig").splitlines():
        if not line.strip():
            continue
        ctx, expected, local, *pool = line.split("\t")
        total += 1
        winner = local
        valid = [s for s in pool if 1 <= len(s) <= 24 and all(c in ids for c in s)][:6]
        if len(valid) > 1 and valid[0] == local:
            eligible += 1
            width = max(map(len, valid))
            t = 16 if width + len(ctx) <= 16 else 24
            history = [ids.get(c, UNK) for c in ctx[-(t-width):]] if t > width else []
            rows = torch.zeros((len(valid), t+1), device=next(net.parameters()).device, dtype=torch.long)
            for i, s in enumerate(valid):
                seq = [BOS] + history + [ids[c] for c in s]
                rows[i, :len(seq)] = torch.tensor(seq, device=rows.device)
            lp = net(rows[:, :-1]).log_softmax(-1).gather(2, rows[:, 1:, None]).squeeze(2).cpu()
            scores = [lp[i, len(history):len(history)+len(s)].mean().item() - .04*i for i, s in enumerate(valid)]
            top = max(range(len(valid)), key=scores.__getitem__)
            if scores[top] > scores[0] + .20:
                winner = valid[top]
        recalled += expected == local or (bool(valid) and local == valid[0] and expected in valid)
        before += local == expected
        after += winner == expected
        fixed += local != expected and winner == expected
        broken += local == expected and winner != expected
    print(f"{file.name} N={total} eligible={eligible} recall@6={recalled} top1={before}->{after} fixed={fixed} broken={broken}")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("checkpoint", type=Path)
    p.add_argument("pools", type=Path, nargs="+")
    a = p.parse_args()
    torch.set_num_threads(2)
    net, vocab = load_checkpoint(a.checkpoint)
    net.eval().to("cuda" if torch.cuda.is_available() else "cpu")
    for file in a.pools:
        replay(net, vocab, file)
