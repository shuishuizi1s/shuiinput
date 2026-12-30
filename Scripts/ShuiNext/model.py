"""ShuiNext v2. The vocabulary string in the checkpoint starts at ID 4."""
import torch
from torch import nn
from torch.nn import functional as F

PAD, BOS, EOS, UNK = range(4)
V, D, T, HEADS = 5632, 256, 24, 4
SHAPES = [(6, 16, 3), (6, 24, 3), (1, 16, 3)]


class Block(nn.Module):
    def __init__(self):
        super().__init__()
        self.norm1 = nn.LayerNorm(D)
        self.qkv = nn.Linear(D, 3 * D, bias=False)
        self.out = nn.Linear(D, D, bias=False)
        self.norm2 = nn.LayerNorm(D)
        self.ff = nn.Sequential(nn.Linear(D, 4 * D, bias=False), nn.GELU(),
                                nn.Linear(4 * D, D, bias=False))
        self.dropout = nn.Dropout(.1)

    def forward(self, x, mask):
        b, t, _ = x.shape
        qkv = self.qkv(self.norm1(x)).reshape(b, t, 3, HEADS, D // HEADS)
        q, k, v = qkv.permute(2, 0, 3, 1, 4).unbind(0)
        if self.training:
            y = F.scaled_dot_product_attention(q, k, v, is_causal=True)
        else:
            att = (q @ k.transpose(-2, -1)) * 0.125 + mask
            y = F.softmax(att, dim=-1) @ v
        x = x + self.dropout(self.out(y.transpose(1, 2).reshape(b, t, D)))
        return x + self.dropout(self.ff(self.norm2(x)))


class ShuiNext(nn.Module):
    def __init__(self):
        super().__init__()
        self.embedding = nn.Embedding(V, D)
        self.position = nn.Parameter(torch.empty(T, D))
        self.layers = nn.ModuleList(Block() for _ in range(5))
        self.norm = nn.LayerNorm(D)
        self.register_buffer("mask", torch.full((T, T), -1e4).triu(1), persistent=False)
        for p in self.parameters():
            if p.ndim > 1:
                nn.init.normal_(p, std=0.02)
        assert sum(p.numel() for p in self.parameters()) == 5385728

    def forward(self, ids):
        t = ids.shape[1]
        x = self.embedding(ids) + self.position[:t]
        mask = self.mask[:t, :t]
        for layer in self.layers:
            x = layer(x, mask)
        return F.linear(self.norm(x), self.embedding.weight)


def load_checkpoint(path):
    ckpt = torch.load(path, map_location="cpu", weights_only=True)
    model = ShuiNext()
    model.load_state_dict(ckpt["model"])
    vocab = ckpt["vocab"]
    if len(vocab) != V - 4 or len(set(vocab)) != len(vocab):
        raise ValueError("Wrong character vocabulary")
    return model, vocab


class Inference(nn.Module):
    """One graph, shared weights. Last field selects a next-character position in row zero."""
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, packed):
        logits = self.model(packed[:, :, 0])
        target = packed[:, :, 1:2].long()
        token = F.log_softmax(logits, -1).gather(2, target).squeeze(2)
        nxt = (logits[0] * packed[0, :, 2:3].float()).sum(0)
        return token, nxt
