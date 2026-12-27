"""Train the bundled character trigram network. No keyboard history or network data.

Python 3.9, numpy 1.26.4, coremltools 8.3.0, protobuf 4.25.8.
Run with OPENBLAS_NUM_THREADS=2 python Scripts/train_keyboard_model.py.
"""
from collections import Counter
from pathlib import Path
import numpy as np
from generate_predictions import CHAT, ROOT

OUT = ROOT / "Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel"
SIZE, WIDTH = 2048, 64
RNG = np.random.default_rng(20261227)


def corpus():
    phrases = {}
    for filename in ("cn_dicts/base_mobile.dict.yaml", "shuishui_pinyin.dict.yaml"):
        for line in (ROOT / "Resources/RimeData" / filename).read_text(encoding="utf-8").splitlines():
            fields = line.split("\t")
            word = fields[0]
            if len(fields) < 3 or not fields[2].isdigit() or len(word) < 2:
                continue
            if all("一" <= c <= "鿿" for c in word):
                phrases[word] = max(phrases.get(word, 0), int(fields[2]))
    # Hold out whole phrases before constructing the vocabulary or sampling.
    names = sorted(phrases)
    holdout = set(RNG.choice(names, size=len(names) // 20, replace=False))
    examples = Counter()
    frequencies = Counter()

    def add(word, weight, start=1):
        for i in range(start, len(word)):
            examples[word[max(0, i-2):i], word[i]] += weight
        for c in word:
            frequencies[c] += weight

    for word in names:
        if word not in holdout:
            add(word, max(1, phrases[word]) ** 0.56)
    for stem, tails in CHAT.items():
        for rank, tail in enumerate(tails.split()):
            if stem + tail not in holdout:
                add(stem + tail, 20000 / (1 + rank), len(stem))
    # Short, authored conversational examples, including cross-word boundaries.
    for stem in "我们 你们 大家 今天 明天 周末 晚上 一起 下班".split():
        for tail in "去吃饭 去看看 去哪里 一起去 有空吗 见面 再说 回家 怎么样".split():
            if stem != tail[:2] and stem + tail not in holdout:
                add(stem + tail, 1200, len(stem))
    vocab = "□" + "".join(c for c, _ in frequencies.most_common(SIZE - 1))
    ids = {c: i for i, c in enumerate(vocab)}

    def tokens(context, target):
        return (ids.get(context[-2:-1], 0), SIZE + ids[context[-1]], ids[target])

    rows = [(tokens(ctx, c), weight) for (ctx, c), weight in examples.items() if ctx[-1] in ids and c in ids]
    valid = [tokens(word[:-1], word[-1]) for word in sorted(holdout) if word[-2] in ids and word[-1] in ids]
    data, weights = zip(*rows)
    print("Training transitions:", len(data), "held-out final characters:", len(valid))
    return vocab, np.array(data), np.array(weights) / sum(weights), np.array(valid)


def train(data, weights, valid):
    # The first linear layer is a pair of position-specific embedding lookups.
    emb = RNG.normal(0, 0.1, (2 * SIZE, WIDTH)).astype("f")
    out = RNG.normal(0, 0.1, (WIDTH, SIZE)).astype("f")
    bias = np.zeros(SIZE, "f")
    params = [emb, out, bias]
    m, v = [[np.zeros_like(p) for p in params] for _ in range(2)]
    step = 0
    for epoch in range(12):
        batches = RNG.choice(len(data), size=(256, 512), p=weights)
        for batch in batches:
            a, b, y = data[batch].T
            # Randomly omit the older character to support single-character backoff.
            a = np.where(RNG.random(len(y)) < 0.12, 0, a)
            h = np.tanh(emb[a] + emb[b])
            dy = h @ out + bias
            dy -= dy.max(axis=1, keepdims=True)
            np.exp(dy, out=dy)
            dy /= dy.sum(axis=1, keepdims=True)
            dy[np.arange(len(y)), y] -= 1
            dy /= len(y)
            dh = (dy @ out.T) * (1 - h * h)
            de = np.zeros_like(emb)
            np.add.at(de, a, dh)
            np.add.at(de, b, dh)
            step += 1
            lr = (0.013 if epoch < 9 else 0.004) * (1 - 0.999**step)**0.5 / (1 - 0.9**step)
            for i, grad in enumerate((de, h.T @ dy, dy.sum(axis=0))):
                m[i] = 0.9 * m[i] + 0.1 * grad
                v[i] = 0.999 * v[i] + 0.001 * grad**2
                params[i] -= lr * m[i] / (np.sqrt(v[i]) + 1e-8)
        a, b, y = valid.T
        scores = np.tanh(emb[a] + emb[b]) @ out + bias
        rank = (scores > scores[np.arange(len(y)), y, None]).sum(axis=1)
        print(f"epoch {epoch+1}: held-out top-1 {np.mean(rank == 0):.2%}, top-5 {np.mean(rank < 5):.2%}")
    return params


def export(vocab, emb, out, bias):
    import coremltools as ct
    from coremltools.models import datatypes
    from coremltools.proto import FeatureTypes_pb2 as ft
    builder = ct.models.neural_network.NeuralNetworkBuilder(
        [(name, datatypes.Array(1)) for name in ("previous", "recent")],
        [("probabilities", datatypes.Array(SIZE))])
    # Lookups avoid the temporary buffers of a dense 4,096-way one-hot input.
    for i, name in enumerate(("previous", "recent")):
        table = emb[i * SIZE:(i + 1) * SIZE].T
        builder.add_embedding(name + "Lookup", table, None, SIZE, WIDTH, False, name, name + "Vector")
    builder.add_elementwise("sum", ["previousVector", "recentVector"], "hidden", "ADD")
    builder.add_activation("activation", "TANH", "hidden", "features")
    # Bound each output projection to 128 x 64 weights. Normalize once, after joining logits.
    blocks = []
    for start in range(0, SIZE, 128):
        name = "block" + str(start // 128)
        blocks.append(name)
        end = start + 128
        builder.add_inner_product(name, out[:, start:end].T, bias[start:end],
                                  WIDTH, 128, True, "features", name)
    builder.add_elementwise("join", blocks, "scores", "CONCAT")
    builder.add_softmax("normalize", "scores", "probabilities")
    spec = builder.spec
    spec.specificationVersion = 4
    for feature in [*spec.description.input, *spec.description.output]:
        feature.type.multiArrayType.dataType = ft.ArrayFeatureType.FLOAT32
    for layer in spec.neuralNetwork.layers:
        kind = layer.WhichOneof("layer")
        if kind in ("embedding", "innerProduct"):
            params = getattr(layer, kind)
            for field in [params.weights, params.bias]:
                if field.floatValue:
                    field.float16Value = np.asarray(field.floatValue, dtype="<f2").tobytes()
                    field.ClearField("floatValue")
    spec.description.metadata.shortDescription = "睡睡中文 · 双字上下文下一字预测"
    spec.description.metadata.versionString = "1"
    spec.description.metadata.userDefined["vocabulary"] = vocab
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "ShuiNext.mlmodel"
    ct.utils.save_spec(spec, str(path))
    print(path, path.stat().st_size, "bytes")
    emb, out, bias = [value.astype("f") for value in (emb, out, bias)]
    for ctx in ("你", "今天", "天气", "我爱", "中国", "北京", "谢谢", "明天"):
        a = max(0, vocab.find(ctx[-2:-1]))
        b = vocab.index(ctx[-1]) + SIZE
        scores = np.tanh(emb[a] + emb[b]) @ out + bias
        probs = np.exp(scores - scores.max())
        probs /= probs.sum()
        print(ctx, [(vocab[i], round(float(probs[i]), 3)) for i in probs.argsort()[-5:][::-1]])


if __name__ == "__main__":
    vocabulary, samples, distribution, validation = corpus()
    export(vocabulary, *train(samples, distribution, validation))
