"""Compile Rime grammar N-grams + curated chat + cleaned dictionary completions
into a UTF-8 byte-sorted, mmap-friendly prefix lookup table (Predictions.txt)."""
from collections import defaultdict
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Predictions.txt"
EXTRACTOR_SRC = ROOT / "Scripts/extract_gram_predictions.cpp"
BGW_GRAM = ROOT / "Resources/RimeDataIOS/zh-hans-t-essay-bgw.gram"
WANXIANG_GRAM = ROOT / "Resources/RimeData/wanxiang-lts-zh-hans.gram"

CJK_DIGITS = set("零〇一二三四五六七八九十百千万亿两")

# Common conversational transitions that are rarely top entries in written corpora.
CHAT = {
    # 问候与礼貌
    "你好": "啊 吗 呀 请问 世界",
    "您好": "请问 有什么 需要",
    "大家好": "我是 今天 欢迎",
    "谢谢": "你 啦 大家 你的 帮忙 老板",
    "感谢": "你 大家 支持 理解 配合",
    "不客气": "啦 以后 应该的",
    "不好意思": "啊 刚刚 迟到了 打扰一下 让你久等了",
    "对不起": "啊 我错了 让你久等了",
    "没关系": "的 啦 下次注意 没事",
    "没事": "的 啦 儿 不用客气",
    "打扰一下": "请问 方便吗",
    "辛苦": "了 你 啦 大家",
    "麻烦": "你了 帮忙 问一下 看看",
    "拜托": "了 你 啦",
    "再见": "啦 明天见 拜拜 下次见",
    "拜拜": "啦 明天见 晚安",
    "早安": "呀 今天 亲爱的",
    "晚安": "啦 明天见 好梦 早点睡",
    "生日": "快乐 礼物 蛋糕",
    "快乐": "每一天 的 呀",
    "新年": "快乐 好 恭喜发财",
    "恭喜": "发财 你 啦 呀",
    "祝你": "生日快乐 开心 顺利 幸福",

    # 时间与行程
    "今天": "天气 晚上 下午 是 怎么样 有空吗",
    "明天": "见 早上 晚上 可以 一起 有空吗",
    "后天": "见 晚上 下午 可以",
    "昨天": "晚上 下午 去了 刚",
    "早上": "好 起来 吃 出门",
    "上午": "好 有空吗 开会 去",
    "中午": "好 吃什么 一起吃饭 休息",
    "下午": "好 见 有空吗 开会 茶",
    "晚上": "好 见 一起 吃什么 回家",
    "周末": "愉快 一起 去哪玩 有空吗 休息",
    "下周": "一 见 再说 安排",
    "刚才": "在 去了 说的 忘了",
    "刚刚": "好 到家 看到 下班 吃完",
    "马上": "就来 到了 好 开始 发你",
    "等会": "见 再说 发你 聊 吃饭",
    "一会儿": "见 再说 发你 聊",
    "待会": "见 再说 发你 聊",
    "现在": "就 在 可以 怎么样 出发 方便吗",
    "时间": "到了 不够 是 安排 紧",
    "时候": "到了 再说 方便",
    "最近": "怎么样 忙吗 还好吗 挺好的",
    "以后": "再说 见 慢慢来",
    "天气": "真好 怎么样 预报 不错 太热了 太冷了",
    "今天天气": "真好 好 怎么样 不错",

    # 高频代词与主语
    "我": "的 们 想 是 在 也 有 觉得",
    "你": "好 的 们 是 在 要 觉得",
    "他": "的 们 是 在 说",
    "她": "的 们 是 在 说",
    "我们": "一起 可以 去 的 都 走吧",
    "你们": "好 可以 一起 在哪 怎么样",
    "他们": "都 已经 在 说",
    "大家": "好 都 一起 辛苦了 注意",
    "自己": "的 做 决定 看着办",
    "别人": "的 说 怎么看",

    # 日常回复与确认
    "好的": "谢谢 没问题 我知道了 收到 马上",
    "好呀": "没问题 走吧 那就这么定了",
    "行": "没问题 可以 那就这样",
    "可以": "吗 的 了 一起 呀 试试",
    "没问题": "的 谢谢 交给我 放心",
    "收到": "了 谢谢 明白 马上处理",
    "知道": "了 吗 的 啦",
    "明白": "了 谢谢 收到",
    "了解": "了 一下 情况",
    "确实": "是 如此 不错 有道理",
    "应该": "可以 是 没问题 吧",
    "可能": "要 是 会 有点",
    "大概": "需要 几点 是",
    "差不多": "了 吧 可以",
    "挺好的": "呀 呢 那就好",
    "太好了": "谢谢 终于",
    "那就": "这样吧 好 这么定了 走吧",
    "顺便": "问一下 看看 带一下 买",
    "反正": "都是 也不急 没事",
    "其实": "也 还好 我觉得 就是",
    "但是": "我觉得 还是 不过",
    "因为": "我 最近 所以",
    "所以": "我 就 还是",
    "如果": "可以的话 有空 不行的话 需要",
    "虽然": "但是 还是",
    "不过": "还是 也好 没关系",
    "而且": "还 也 挺",

    # 疑问与沟通
    "怎么": "了 办 样 回事 说 搞的",
    "怎么样": "了 呀 还可以吗 觉得",
    "什么": "时候 意思 地方 情况 东西 时候有空",
    "为什么": "呢 不 是 会这样",
    "哪里": "呀 去 在 有",
    "在哪": "里 呢 呀 儿",
    "几点": "了 钟 见 出发 下班",
    "多久": "能到 才能 啊",
    "多少": "钱 个 呀",
    "有没有": "时间 空 推荐 办法",
    "能不能": "帮忙 一起 再",
    "是不是": "啊 的 有点",
    "方便": "吗 的时候 问一下 接电话吗",
    "有空": "吗 一起 聊聊 出来",
    "在吗": "方便吗 问你个事",
    "干嘛": "呢 呀 去",
    "在干嘛": "呢 呀",

    # 工作与协作
    "工作": "顺利 时间 日 安排 忙吗",
    "下班": "了 吗 回家 一起吃饭 没",
    "上班": "了 吗 路上 去了",
    "加班": "中 了 呢 辛苦了",
    "开会": "中 呢 去了 等会回你",
    "会议": "室 纪要 时间 链接",
    "方案": "已经 确定 看看 发你",
    "需求": "文档 评审 变更 确认",
    "进度": "怎么样 更新一下 正常",
    "问题": "不大 解决了 已经 定位到了",
    "处理": "好了 一下 完 中",
    "确认": "一下 好了 没问题 收到",
    "沟通": "一下 清楚 好了",
    "同步": "一下 给你 进展",
    "反馈": "一下 问题 意见",
    "安排": "一下 好了 时间 上",
    "发你": "了 微信 邮箱 看看",
    "发我": "一下 看看 微信",
    "看看": "怎么样 这个 情况 行不行",
    "看一下": "这个 帮我 微信",
    "问一下": "这个 情况 什么时候",
    "帮我": "看一下 查一下 弄一下 带一下",
    "稍等": "一下 马上 我看看",
    "马上好": "稍等 很快",
    "正在": "处理 路上 忙 弄",
    "已经": "好了 发你了 到了 完成了 收到",

    # 生活、餐饮与出行
    "一起": "去 吃饭 玩 看 走吧",
    "吃饭": "了 吗 去 没 呢",
    "吃什么": "好呢 呀 今天 晚上",
    "点外卖": "吧 了吗 吃什么",
    "喝奶茶": "吗 呀 去",
    "喝咖啡": "吗 去 呀",
    "回家": "了 吧 吗 路上 吃饭",
    "到家": "了 吗 啦 给我发消息",
    "出门": "了 吗 啦 注意安全",
    "路上": "了 呢 注意安全 堵车",
    "快到了": "马上 还有几分钟",
    "到了": "告诉我 吗 叫我",
    "注意": "安全 休息 保暖 身体",
    "早点": "休息 睡 回家 出门",
    "好好": "休息 吃饭 玩 照顾自己",
    "休息": "一下 吧 好了 吗",
    "睡觉": "了 吧 去了 晚安",
    "出门注意": "安全 防晒 带伞",
    "买东西": "去 了 吗",
    "快递": "到了 吗 柜 单号",
    "微信": "发你 群 转你 聊 联系 支付",
    "手机": "号码 壳 屏幕 没电了 充电",
    "电脑": "版 上 端 屏幕 蓝屏",
    "抖音": "上 直播 视频 刷",
    "小红书": "上 搜 看看 笔记",
    "外卖": "到了 吗 点 骑手",
    "电话": "联系 打给你 方便吗",

    # 想法与情绪
    "我想": "要 你 去 问一下 吃 买",
    "我觉得": "可以 还不错 挺好的 没问题 有道理",
    "我也是": "呀 哈哈 同感",
    "我也": "想去 觉得 是 刚",
    "喜欢": "你 的 吗 这个",
    "我爱": "你 中国",
    "开心": "就好 呀 每一天",
    "哈哈": "哈哈 真的吗 太逗了",
    "哈哈哈": "哈哈 太好笑了 真的吗",
    "真的": "吗 假的 很好 太棒了",
    "不错": "呀 哦 挺好的",
    "厉害": "了 呀 牛",
    "加油": "呀 你可以的 冲",
    "放心": "吧 交给我 没事的",
    "别忘了": "带 啊 哦",
    "记得": "吃饭 休息 带伞 告诉我",
    "感觉": "不错 还好 有点 挺好的",
    "好像": "是的 有点 没看到",

    # 品牌与常用专名
    "输入": "法 文字 内容",
    "睡睡": "输入法",
    "输入法": "设置 键盘 词库 很好用",
    "中国": "人 人民 银行 国际",
    "北京": "市 大学 时间 天安门",
    "上海": "市 交通大学 外滩",
    "深圳": "市 南山 福田",
    "广州": "市 天河 塔",
    "杭州": "市 西湖",
}

MAX_GRAM_PREFIXES = 50_000
MAX_DICT_ONLY_PREFIXES = 15_000
MAX_CHOICES_PER_PREFIX = 8


def is_cjk(word: str) -> bool:
    return bool(word) and all("\u4e00" <= ch <= "\u9fff" for ch in word)


def is_digit_noise(word: str) -> bool:
    # Filter out multi-char Chinese numeral noise such as "一一七一" -> "年".
    return len(word) >= 2 and all(ch in CJK_DIGITS for ch in word)


def load_dict_weights() -> dict[str, int]:
    sources = [
        ("cn_dicts/base.dict.yaml", 1.0),
        ("shuishui_pinyin.dict.yaml", 1.2),
        ("cn_dicts/ext.dict.yaml", 0.35),
    ]
    weights: dict[str, int] = {}
    for name, scale in sources:
        path = ROOT / "Resources/RimeData" / name
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if not line or line[0] == "#":
                continue
            fields = line.split("\t")
            word = fields[0]
            if not is_cjk(word) or len(word) > 8:
                continue
            if len(fields) >= 3 and fields[2].isdigit():
                weight = int(int(fields[2]) * scale)
            elif len(fields) == 2 and fields[1].isdigit():
                weight = int(int(fields[1]) * scale)
            else:
                continue
            if weight > weights.get(word, 0):
                weights[word] = weight
    return weights


def extract_gram_transitions(vocab: dict[str, int], prefixes: list[str]) -> dict[str, list[str]]:
    if not BGW_GRAM.exists() or not EXTRACTOR_SRC.exists():
        print("Warning: gram file or extractor missing; falling back to dictionary-only predictions.")
        return {}
    with tempfile.TemporaryDirectory(prefix="ss_gram_") as tmp:
        tmp_dir = Path(tmp)
        bin_path = tmp_dir / "extract_gram_predictions"
        vocab_path = tmp_dir / "vocab.tsv"
        prefix_path = tmp_dir / "prefixes.txt"

        subprocess.run(
            ["clang++", "-O2", "-std=c++17", str(EXTRACTOR_SRC), "-o", str(bin_path)],
            check=True,
        )
        with vocab_path.open("w", encoding="utf-8") as vf:
            for w, wt in vocab.items():
                if 1 <= len(w) <= 4 and not is_digit_noise(w):
                    vf.write(f"{w}\t{wt}\n")
        prefix_path.write_text("\n".join(prefixes) + "\n", encoding="utf-8")

        wx_arg = str(WANXIANG_GRAM) if WANXIANG_GRAM.exists() else "-"
        proc = subprocess.run(
            [str(bin_path), str(BGW_GRAM), wx_arg, str(vocab_path), str(prefix_path)],
            check=True,
            capture_output=True,
            text=True,
        )
        if proc.stderr:
            print(proc.stderr.strip())
        result: dict[str, list[str]] = {}
        for line in proc.stdout.splitlines():
            parts = line.split("\t")
            if len(parts) >= 2:
                result[parts[0]] = parts[1:]
        return result


def main():
    vocab = load_dict_weights()

    # 1. Select top-frequency 1..4 char Chinese prefixes for real-corpus gram extraction.
    ranked_prefixes = [
        w for w, wt in sorted(vocab.items(), key=lambda kv: -kv[1])
        if 1 <= len(w) <= 4 and wt >= 20 and not is_digit_noise(w)
    ][:MAX_GRAM_PREFIXES]
    prefix_set = set(ranked_prefixes)
    for p in CHAT:
        if p not in prefix_set:
            ranked_prefixes.append(p)
            prefix_set.add(p)

    gram_map = extract_gram_transitions(vocab, ranked_prefixes)

    # 2. Build cleaned dictionary prefix completions as fallback for phrases not in gram.
    dict_completions: dict[str, dict[str, int]] = defaultdict(dict)
    dict_prefix_strength: dict[str, int] = defaultdict(int)
    for word, weight in vocab.items():
        if len(word) < 2 or weight < 50 or is_digit_noise(word):
            continue
        for i in range(1, min(len(word), 5)):
            if len(word) - i > 4:
                continue
            prefix = word[:i]
            suffix = word[i:]
            if is_digit_noise(prefix) or is_digit_noise(suffix):
                continue
            choices = dict_completions[prefix]
            if weight > choices.get(suffix, 0):
                choices[suffix] = weight
            if weight > dict_prefix_strength[prefix]:
                dict_prefix_strength[prefix] = weight

    # 3. Merge in priority order: CHAT -> gram real transitions -> cleaned dict completions.
    final_entries: dict[str, list[str]] = {}

    def merge_for(prefix: str, chat_words: list[str], gram_words: list[str], dict_words: list[str]):
        merged: list[str] = []
        seen: set[str] = set()
        for src in (chat_words, gram_words, dict_words):
            for w in src:
                if w and w != prefix and w not in seen:
                    seen.add(w)
                    merged.append(w)
                    if len(merged) >= MAX_CHOICES_PER_PREFIX:
                        final_entries[prefix] = merged
                        return
        if merged:
            final_entries[prefix] = merged

    # All prefixes covered by CHAT or gram.
    primary_prefixes = set(CHAT.keys()) | set(gram_map.keys())
    for prefix in primary_prefixes:
        chat_words = CHAT[prefix].split() if prefix in CHAT else []
        gram_words = gram_map.get(prefix, [])
        dmap = dict_completions.get(prefix)
        dict_words = sorted(dmap, key=lambda w: -dmap[w])[:MAX_CHOICES_PER_PREFIX] if dmap else []
        merge_for(prefix, chat_words, gram_words, dict_words)

    # Top dictionary-only prefixes not covered by gram (keeps coverage for rare/long compounds).
    extra_prefixes = sorted(
        (p for p in dict_completions if p not in final_entries),
        key=lambda p: -dict_prefix_strength[p],
    )[:MAX_DICT_ONLY_PREFIXES]
    for prefix in extra_prefixes:
        dmap = dict_completions[prefix]
        dict_words = sorted(dmap, key=lambda w: -dmap[w])[:MAX_CHOICES_PER_PREFIX]
        merge_for(prefix, [], [], dict_words)

    # 4. Write strictly sorted by UTF-8 byte order (required by WordPrediction binary search).
    OUTPUT.parent.mkdir(exist_ok=True, parents=True)
    with OUTPUT.open("w", encoding="utf-8", newline="\n") as out:
        for prefix, words in sorted(final_entries.items(), key=lambda kv: kv[0].encode("utf-8")):
            out.write("\t".join([prefix] + words) + "\n")

    print(
        f"Wrote {len(final_entries):,} prefixes "
        f"(gram={len(gram_map):,}, extra_dict={len(extra_prefixes):,}) "
        f"to {OUTPUT} ({OUTPUT.stat().st_size:,} bytes)"
    )


if __name__ == "__main__":
    main()
