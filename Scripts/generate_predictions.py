"""Compile the bundled Rime word frequencies into a sorted prefix lookup table."""
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Predictions.txt"
# Common conversational transitions that are rarely standalone dictionary entries.
CHAT = {
    "你好": "啊 吗 呀 请问 世界", "您好": "请问 有什么 需要", "大家好": "我是 今天",
    "谢谢": "你 啦 大家 你的 帮忙", "感谢": "你 大家 支持", "不客气": "啦 以后",
    "今天": "天气 晚上 下午 是 怎么样", "明天": "见 早上 晚上 可以 一起",
    "昨天": "晚上 下午 去了", "早上": "好 起来 吃", "晚上": "好 见 一起",
    "早安": "呀 今天", "晚安": "啦 明天见 好梦", "天气": "真好 怎么样 预报 不错",
    "我": "的 们 想 是 在 也 有", "你": "好 的 们 是 在 要", "他": "的 们 是 在",
    "我们": "一起 可以 去 的 都", "可以": "吗 的 了 一起", "好的": "谢谢 没问题 我知道了",
    "知道": "了 吗 的", "收到": "了 谢谢", "没事": "的 啦 儿", "再见": "啦 明天见",
    "时间": "到了 不够 是", "现在": "就 在 可以 怎么样", "一起": "去 吃饭 玩 看",
    "吃饭": "了 吗 去", "回家": "了 吧 吗", "下班": "了 吗 回家", "工作": "顺利 时间 日",
    "辛苦": "了 你 啦", "生日": "快乐 礼物 蛋糕", "快乐": "每一天 的", "新年": "快乐 好",
    "我想": "要 你 去 问一下", "喜欢": "你 的 吗", "我爱": "你 中国", "输入": "法 文字",
    "睡睡": "输入法", "输入法": "设置 键盘 词库", "中国": "人 人民 银行 国际",
    "北京": "市 大学 时间 天安门", "上海": "市 交通大学 外滩", "怎么": "了 办 样",
    "什么": "时候 意思 地方", "为什么": "呢 不 是", "没问题": "的 谢谢",
}


def main():
    entries = defaultdict(dict)
    for name in ("cn_dicts/base_mobile.dict.yaml", "shuishui_pinyin.dict.yaml"):
        for line in (ROOT / "Resources/RimeData" / name).read_text(encoding="utf-8").splitlines():
            fields = line.split("\t")
            if len(fields) < 3 or not fields[2].isdigit():
                continue
            word = fields[0]
            if not all("一" <= ch <= "鿿" for ch in word):
                continue
            for i in range(1, min(len(word), 5)):
                if len(word) - i > 5:
                    continue
                choices = entries[word[:i]]
                choices[word[i:]] = max(int(fields[2]), choices.get(word[i:], 0))
    for prefix, words in CHAT.items():
        entries[prefix].update({word: 10**10 - n for n, word in enumerate(words.split())})

    OUTPUT.parent.mkdir(exist_ok=True, parents=True)
    with OUTPUT.open("w", encoding="utf-8") as out:
        for prefix, choices in sorted(entries.items()):
            best = sorted(choices, key=lambda word: -choices[word])[:8]
            out.write("\t".join([prefix] + best) + "\n")


if __name__ == "__main__":
    main()
