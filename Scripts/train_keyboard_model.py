"""Train the bundled 6-character context neural language model.

Python 3.9, numpy 1.26.4, coremltools 8.3.0, protobuf 4.25.8.
Run with OPENBLAS_NUM_THREADS=2 /tmp/shuishui-training/bin/python Scripts/train_keyboard_model.py.
"""
from collections import Counter
from pathlib import Path
import numpy as np
from generate_predictions import CHAT, ROOT

OUT = ROOT / "Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel"
CONTEXT = 6
SIZE = 2560
WIDTH = 80
RNG = np.random.default_rng(20261228)


def load_phrases():
    phrases = {}
    sources = [
        ("cn_dicts/base.dict.yaml", 1.0),
        ("shuishui_pinyin.dict.yaml", 1.2),
        ("cn_dicts/ext.dict.yaml", 0.45),
        ("cn_dicts/tencent.dict.yaml", 0.25),
    ]
    for filename, scale in sources:
        path = ROOT / "Resources/RimeData" / filename
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line[0] == "#":
                continue
            fields = line.split("\t")
            word = fields[0]
            if len(word) < 2 or not all("一" <= c <= "鿿" for c in word):
                continue
            if len(fields) >= 3 and fields[2].isdigit():
                raw = int(fields[2])
            elif len(fields) == 2 and fields[1].isdigit():
                raw = int(fields[1])
            else:
                continue
            weight = max(1, int(raw * scale))
            phrases[word] = max(phrases.get(word, 0), weight)
    return phrases


def corpus():
    phrases = load_phrases()
    # Hold out whole phrases before constructing the vocabulary or sampling.
    names = sorted(phrases)
    holdout = set(RNG.choice(names, size=len(names) // 25, replace=False))
    examples = Counter()
    frequencies = Counter()

    def add(word, weight, start=1):
        for i in range(start, len(word)):
            examples[word[max(0, i - CONTEXT):i], word[i]] += weight
        for c in word:
            frequencies[c] += weight

    for word in names:
        if word not in holdout:
            add(word, max(1, phrases[word]) ** 0.56)

    for stem, tails in CHAT.items():
        for rank, tail in enumerate(tails.split()):
            if stem + tail not in holdout:
                add(stem + tail, 7000 / (1 + rank), len(stem))

    # Semantically matched cross-word combinations covering 3-6 char contexts.
    combo_groups = [
        (
            "我们 你们 大家 今天 明天 后天 周末 晚上 下午 中午 早上".split(),
            "一起去 去吃饭 去看看 去哪里 有空吗 见面吧 再说吧 怎么样 吃什么 休息一下 聊一聊 出去玩".split(),
        ),
        (
            "我 你 他 她 大家 咱们".split(),
            "刚下班 已经到家了 马上就到 先看一下 觉得可以 也不知道 想喝奶茶 吃晚饭了吗 还没睡吗 在干嘛呢 在哪里呢 辛苦了 没关系的 没事的".split(),
        ),
        (
            "好的 收到 明白 没问题 可以的 行的".split(),
            "谢谢你 马上处理 我先看一下 等会发你 辛苦了 明天见 晚安好梦 那就这么定了 没问题".split(),
        ),
        (
            "麻烦 方便的话 顺便 有空".split(),
            "帮我看一下 发你微信 发我一下 确认一下 问一下 打个电话 聊一下 带一下 一起吃饭".split(),
        ),
        (
            "今天 明天 刚才 刚刚 最近 现在 下班了".split(),
            "有点忙 有点累 挺好的 还不错 要开会 要加班 刚吃完 刚到家 准备出门 准备睡觉 下雨了 出太阳了".split(),
        ),
    ]
    for stems, tails in combo_groups:
        for stem in stems:
            for tail in tails:
                if stem != tail[:len(stem)] and stem + tail not in holdout:
                    add(stem + tail, 900, len(stem))

    # Load curated conversational benchmark sentences if present.
    bench_corpus = ROOT / "Scripts/T9Benchmark/corpus_default.tsv"
    if bench_corpus.exists():
        for line in bench_corpus.read_text(encoding="utf-8").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            text = parts[1].strip()
            if len(text) >= 3 and all("一" <= c <= "鿿" for c in text) and text not in holdout:
                add(text, 3200, 1)

    # Diverse everyday Chinese conversational long sentences (chat, work, life, replies).
    sentences = [
        # 天气与日常问候
        "今天天气真好", "今天天气真不错", "今天天气怎么样", "明天可能会下雨", "外面下雨了记得带伞",
        "出门注意安全带伞", "今天有点冷多穿点", "今天太热了不想出门", "早安呀祝你今天开心",
        "早点休息晚安好梦", "好久不见最近怎么样", "最近工作怎么样忙吗", "最近身体还好吗",
        # 吃饭与约人
        "你吃晚饭了吗", "你吃早饭了吗", "你吃午饭了吗", "中午吃什么好呢", "今天晚上吃什么好",
        "今天晚上一起去吃饭", "下班了一起吃饭吧", "明天早上一起去", "明天晚上有空吗",
        "周末一起出去玩", "周末有什么安排吗", "我们一起去喝奶茶吧", "我想喝奶茶去不去",
        "点外卖还是出去吃", "这家店味道真不错", "太好吃了下次再来", "随便吃点什么吧",
        # 出行与状态
        "我刚下班正在回家路上", "我已经到家了放心吧", "到家了给我发个消息", "我马上过来等我一下",
        "我马上就到了别着急", "大概什么时候能到", "大概十分钟左右到", "路上有点堵车晚点到",
        "你现在在哪里呀", "你到哪里了快到了吗", "一会见路上慢点", "我准备出门了",
        "手机没电了回头聊", "手机快没电了先充会电", "我今天真累想早点睡", "你怎么还没睡呀",
        "明天早上要早起开会", "明天要开会先准备一下", "刚刚在忙没看到消息", "刚看到消息不好意思",
        # 沟通与工作
        "不好意思让你久等了", "不好意思打扰一下", "谢谢你的帮忙辛苦了", "好的谢谢没问题",
        "收到马上处理一下", "我先看一下再回复你", "等会发你微信看看", "方便的话帮我看一下",
        "把文件发我一下谢谢", "把地址发我一下吧", "这个方案我觉得可以", "我觉得这个方案不错",
        "今天有点忙明天再说", "这件事我来跟进一下", "确认一下明天的时间", "有空给我打个电话",
        "方便接电话吗有事说", "发你微信了记得查收", "已经发你邮箱了请查收", "辛苦大家今天早点休息",
        "这个问题我排查一下", "已经修复好了你看看", "测试通过了可以上线", "先这样有问题随时叫我",
        # 疑问与购物生活
        "你在干嘛呢有空吗", "你在家吗方便过来吗", "怎么回事发生什么了", "这个多少钱贵不贵",
        "太贵了吧再看看别的", "我想买一个送给朋友", "这件衣服真好看适合你", "帮我拿一下快递谢谢",
        "快递到了记得去拿", "帮我带一杯咖啡谢谢", "没关系的别放在心上", "没事的下次注意就好",
        "别客气应该的嘛", "我也觉得挺好的", "你觉得怎么样可以吗", "什么时候有空出来聚聚",
        "真的吗太厉害了吧", "哈哈哈哈笑死我了", "这也太搞笑了吧", "你也太可爱了吧",
        "确实是这样没毛病", "行那就这么说定了", "好的没问题交给我吧", "不用了谢谢我自己来",
        "先不说了我先去忙了", "晚点再聊拜拜啦", "明天见早点睡吧", "加油呀一定没问题的",
    ]
    for sentence in sentences:
        if sentence not in holdout:
            add(sentence, 3600, 1)

    vocab = "□" + "".join(c for c, _ in frequencies.most_common(SIZE - 1))
    ids = {c: i for i, c in enumerate(vocab)}

    def tokens(context, target):
        # Right-aligned 6-char context: pos 0 is oldest (6 back), pos 5 is most recent.
        padded = [0] * CONTEXT
        tail = context[-CONTEXT:]
        offset = CONTEXT - len(tail)
        for i, ch in enumerate(tail):
            pos = offset + i
            padded[pos] = pos * SIZE + ids.get(ch, 0)
        for pos in range(offset):
            padded[pos] = pos * SIZE
        return (*padded, ids[target])

    rows = [
        (tokens(ctx, c), weight)
        for (ctx, c), weight in examples.items()
        if ctx[-1] in ids and c in ids
    ]
    valid = [
        tokens(word[:-1], word[-1])
        for word in sorted(holdout)
        if len(word) >= 2 and word[-2] in ids and word[-1] in ids
    ]
    data, weights = zip(*rows)
    print(f"Phrases: {len(phrases):,}, transitions: {len(data):,}, held-out: {len(valid):,}, vocab: {len(vocab)}")
    return vocab, np.array(data, dtype=np.int32), np.array(weights, dtype=np.float64) / sum(weights), np.array(valid, dtype=np.int32)


def forward_hidden(emb, ctx):
    h = emb[ctx[:, 0]].copy()
    for pos in range(1, CONTEXT):
        h += emb[ctx[:, pos]]
    np.tanh(h, out=h)
    return h


def train(data, weights, valid):
    # Position-specific embedding lookup tables: CONTEXT * SIZE rows of WIDTH.
    emb = RNG.normal(0, 0.08, (CONTEXT * SIZE, WIDTH)).astype("f")
    out = RNG.normal(0, 0.08, (WIDTH, SIZE)).astype("f")
    bias = np.zeros(SIZE, "f")
    params = [emb, out, bias]
    m, v = [[np.zeros_like(p) for p in params] for _ in range(2)]
    step = 0
    epochs = 16
    for epoch in range(epochs):
        batches = RNG.choice(len(data), size=(256, 512), p=weights)
        for batch in batches:
            rows = data[batch]
            ctx = rows[:, :CONTEXT].copy()
            y = rows[:, CONTEXT]
            # Random prefix dropout so 1-char .. 6-char contexts all generalize cleanly.
            keep_len = RNG.integers(1, CONTEXT + 1, size=len(y))
            drop_mask = RNG.random(len(y)) < 0.30
            for pos in range(CONTEXT - 1):
                should_drop = drop_mask & ((CONTEXT - pos) > keep_len)
                ctx[should_drop, pos] = pos * SIZE

            h = forward_hidden(emb, ctx)
            dy = h @ out + bias
            dy -= dy.max(axis=1, keepdims=True)
            np.exp(dy, out=dy)
            dy /= dy.sum(axis=1, keepdims=True)
            dy[np.arange(len(y)), y] -= 1
            dy /= len(y)

            dh = (dy @ out.T) * (1 - h * h)
            de = np.zeros_like(emb)
            for pos in range(CONTEXT):
                np.add.at(de, ctx[:, pos], dh)

            step += 1
            lr = (0.012 if epoch < 10 else 0.0035) * (1 - 0.999**step) ** 0.5 / (1 - 0.9**step)
            for i, grad in enumerate((de, h.T @ dy, dy.sum(axis=0))):
                m[i] = 0.9 * m[i] + 0.1 * grad
                v[i] = 0.999 * v[i] + 0.001 * grad**2
                params[i] -= lr * m[i] / (np.sqrt(v[i]) + 1e-8)

        # Evaluate on held-out sample (cap at 20k for fast epoch logging).
        eval_slice = valid[:20000]
        v_ctx = eval_slice[:, :CONTEXT]
        v_y = eval_slice[:, CONTEXT]
        scores = forward_hidden(emb, v_ctx) @ out + bias
        rank = (scores > scores[np.arange(len(v_y)), v_y, None]).sum(axis=1)
        print(f"epoch {epoch+1:2d}: held-out top-1 {np.mean(rank == 0):.2%}, top-5 {np.mean(rank < 5):.2%}")
    return params


def export(vocab, emb, out, bias):
    import coremltools as ct
    from coremltools.models import datatypes
    from coremltools.proto import FeatureTypes_pb2 as ft

    input_names = [f"ctx{i}" for i in range(CONTEXT)]
    builder = ct.models.neural_network.NeuralNetworkBuilder(
        [(name, datatypes.Array(1)) for name in input_names],
        [("probabilities", datatypes.Array(SIZE))],
    )
    vec_names = []
    for i, name in enumerate(input_names):
        table = emb[i * SIZE:(i + 1) * SIZE].T
        vec = f"{name}Vector"
        vec_names.append(vec)
        builder.add_embedding(f"{name}Lookup", table, None, SIZE, WIDTH, False, name, vec)

    builder.add_elementwise("sum", vec_names, "hidden", "ADD")
    builder.add_activation("activation", "TANH", "hidden", "features")

    blocks = []
    for start in range(0, SIZE, 128):
        name = f"block{start // 128}"
        blocks.append(name)
        end = start + 128
        builder.add_inner_product(name, out[:, start:end].T, bias[start:end], WIDTH, 128, True, "features", name)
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

    spec.description.metadata.shortDescription = "睡睡中文 · 六字上下文下一字预测"
    spec.description.metadata.versionString = "2"
    spec.description.metadata.userDefined["vocabulary"] = vocab
    spec.description.metadata.userDefined["context_length"] = str(CONTEXT)
    spec.description.metadata.userDefined["vocab_size"] = str(SIZE)

    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "ShuiNext.mlmodel"
    ct.utils.save_spec(spec, str(path))
    print(f"Saved {path} ({path.stat().st_size:,} bytes)")

    emb, out, bias = [value.astype("f") for value in (emb, out, bias)]
    ids = {c: i for i, c in enumerate(vocab)}
    for ctx in (
        "你", "今天", "今天天气", "今天晚上一起", "谢谢", "明天", "周末一起去",
        "不好意思让你", "你吃晚饭了", "外面下雨了", "我刚下班", "手机没电了",
        "把文件发我", "你在家", "太贵了", "好久不见"
    ):
        padded = [i * SIZE for i in range(CONTEXT)]
        tail = ctx[-CONTEXT:]
        offset = CONTEXT - len(tail)
        for i, ch in enumerate(tail):
            pos = offset + i
            padded[pos] = pos * SIZE + ids.get(ch, 0)
        h = np.tanh(sum(emb[idx] for idx in padded))
        scores = h @ out + bias
        probs = np.exp(scores - scores.max())
        probs /= probs.sum()
        print(ctx, [(vocab[i], round(float(probs[i]), 3)) for i in probs.argsort()[-5:][::-1]])


if __name__ == "__main__":
    vocabulary, samples, distribution, validation = corpus()
    export(vocabulary, *train(samples, distribution, validation))
