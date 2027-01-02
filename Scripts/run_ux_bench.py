#!/usr/bin/env python3
"""
睡睡输入法 · 防走偏真实手感与回归门禁评测脚本 (UX Guardrail Benchmark)

设计原则（反古德哈特定律）：
1. 贴近真实手机输入分布：
   - 句长分布：2-4 字高频短词/回复 45% | 5-8 字日常短句 35% | 9-15 字中长句 20%
   - 场景分布：标准全拼 35% + 标准九键 35%（合计 70% 正常输入）| 自然简拼 15% | 轻度物理邻键/转置错拼 15%
   - 逐键增量输入（--keystroke），拒绝仅测整串一次性灌入。
2. 三道硬性体验门禁（独立于随机抽样池）：
   - [防误纠红线] 合法拼音人名/网词/口语集：对比 correction=off 与 standard，严控「明明打对了却被改错」的误纠率。
   - [首屏前缀可达率] 6-12 字长串输入下，前 2-4 字正确前缀词能否留在候选栏前 5 格（防整句霸屏挤飞前缀词）。
   - [逐键延迟参考] 统计 P95 / P99（单线程真机严格性能请配合 Scripts/run_perf_bench.sh）。

用法示例：
  python3 Scripts/run_ux_bench.py                        # 默认: 1200 句真实分布 + 专项门禁，iOS 内置版
  python3 Scripts/run_ux_bench.py --profile both         # 同批语料同时测 iOS 内置版 + macOS 桌面万象版
  python3 Scripts/run_ux_bench.py --seed 20261231        # 固定随机种子做严格 A/B 回归对比
  python3 Scripts/run_ux_bench.py --count 600            # 快速烟雾测试
"""

from __future__ import annotations

import argparse
import gzip
import json
import os
import random
import re
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CN_DICTS_DIR = REPO_ROOT / "Resources" / "RimeData" / "cn_dicts"
RAW_CACHE_DIR = Path("/tmp/shuishui-natural-cache")
WORK_DIR = Path("/tmp/shuishui-ux-bench")
POOL_PATH = WORK_DIR / "ux_pool_v1.tsv.gz"
BUILD_DIR = Path("/tmp/shuishui-ux-build")

# 日常口语/问答/评论优先（排除生僻医疗问答）
NATURAL_SOURCES = [
    ("日常口语", "ocnli-train.jsonl", "datasets/shibing624/nli-zh-all/resolve/main/ocnli-train.jsonl"),
    ("日常问答", "nli_zh-train.jsonl", "datasets/shibing624/nli-zh-all/resolve/main/nli_zh-train.jsonl"),
    ("电商评论", "amazon_reviews-train.jsonl", "datasets/shibing624/nli-zh-all/resolve/main/amazon_reviews-train.jsonl"),
    ("生活百科", "webqa-train.jsonl", "datasets/shibing624/nli-zh-all/resolve/main/webqa-train.jsonl"),
]

NOISE_RE = re.compile(
    r"https?[:/]|www\.|@|#|【|】|转发|微博|微信|QQ|扫码|客服|订单号|点击链接|\*{2,}|_{2,}",
    re.I,
)
SPLIT_RE = re.compile(r"[。！？!?；;，,、：:\.\n\r]+")
PURE_HAN_RE = re.compile(r"^[\u4e00-\u9fff]+$")
REPEAT_RE = re.compile(r"(.)\1{3,}|(.{2,3})\2{2,}")

# T9 键盘映射与物理邻键
T9_MAP = {
    "a": "2", "b": "2", "c": "2",
    "d": "3", "e": "3", "f": "3",
    "g": "4", "h": "4", "i": "4",
    "j": "5", "k": "5", "l": "5",
    "m": "6", "n": "6", "o": "6",
    "p": "7", "q": "7", "r": "7", "s": "7",
    "t": "8", "u": "8", "v": "8",
    "w": "9", "x": "9", "y": "9", "z": "9",
}
T9_NEIGHBORS = {
    "2": "35", "3": "26",
    "4": "57", "5": "2468", "6": "359",
    "7": "48", "8": "579", "9": "68",
}
QWERTY_NEIGHBORS = {
    "q": "wa", "w": "qeas", "e": "wrds", "r": "etdf", "t": "ryfg",
    "y": "tugh", "u": "yihj", "i": "uojk", "o": "ipkl", "p": "ol",
    "a": "qwsz", "s": "awedxz", "d": "serfcx", "f": "drtgvc", "g": "ftyhbv",
    "h": "gyujnb", "j": "huikmn", "k": "jiolm", "l": "kop",
    "z": "asx", "x": "zsdc", "c": "xdfv", "v": "cfgb", "b": "vghn",
    "n": "bhjm", "m": "njk",
}

# 固定防误纠红线集：100% 合法无错拼音（常见人名、地名、网词、口语、多音/易被过度纠错词）
# 绝不用于调参，仅用于检测「开纠错后是否把用户打对的合法拼音改错」
VALID_FP_GUARD: list[tuple[str, str, str]] = [
    # 人名 / 常见姓名组合
    ("人名", "张伟", "zhang wei"), ("人名", "王芳", "wang fang"), ("人名", "李娜", "li na"),
    ("人名", "刘洋", "liu yang"), ("人名", "陈静", "chen jing"), ("人名", "杨帆", "yang fan"),
    ("人名", "黄磊", "huang lei"), ("人名", "周杰伦", "zhou jie lun"), ("人名", "林俊杰", "lin jun jie"),
    ("人名", "蔡徐坤", "cai xu kun"), ("人名", "王一博", "wang yi bo"), ("人名", "易烊千玺", "yi yang qian xi"),
    ("人名", "雷军", "lei jun"), ("人名", "马斯克", "ma si ke"), ("人名", "任正非", "ren zheng fei"),
    ("人名", "张一鸣", "zhang yi ming"), ("人名", "李彦宏", "li yan hong"), ("人名", "沈腾", "shen teng"),
    ("人名", "贾玲", "jia ling"), ("人名", "胡歌", "hu ge"), ("人名", "刘亦菲", "liu yi fei"),
    ("人名", "迪丽热巴", "di li re ba"), ("人名", "王心凌", "wang xin ling"), ("人名", "邓紫棋", "deng zi qi"),
    # 易触发 omissionValidMap / neighborValidMap 的合法词（如 shen/sheng, zong/zhong, zi/zai, hu/hua, sui/shui）
    ("易误纠", "深海", "shen hai"), ("易误纠", "深夜", "shen ye"), ("易误纠", "深圳", "shen zhen"),
    ("易误纠", "申通", "shen tong"), ("易误纠", "身份", "shen fen"), ("易误纠", "审稿", "shen gao"),
    ("易误纠", "总算", "zong suan"), ("易误纠", "总结", "zong jie"), ("易误纠", "总裁", "zong cai"),
    ("易误纠", "棕色", "zong se"), ("易误纠", "自己", "zi ji"), ("易误纠", "自然", "zi ran"),
    ("易误纠", "自拍", "zi pai"), ("易误纠", "自由", "zi you"), ("易误纠", "字数", "zi shu"),
    ("易误纠", "湖边", "hu bian"), ("易误纠", "互相", "hu xiang"), ("易误纠", "护照", "hu zhao"),
    ("易误纠", "胡说", "hu shuo"), ("易误纠", "忽然", "hu ran"), ("易误纠", "随便", "sui bian"),
    ("易误纠", "虽然", "sui ran"), ("易误纠", "随时", "sui shi"), ("易误纠", "岁数", "sui shu"),
    ("易误纠", "碎片", "sui pian"), ("易误纠", "真心", "zhen xin"), ("易误纠", "真的", "zhen de"),
    ("易误纠", "珍惜", "zhen xi"), ("易误纠", "枕头", "zhen tou"), ("易误纠", "阵雨", "zhen yu"),
    ("易误纠", "新奇", "xin qi"), ("易误纠", "辛苦", "xin ku"), ("易误纠", "心疼", "xin teng"),
    ("易误纠", "信息", "xin xi"), ("易误纠", "今年", "jin nian"), ("易误纠", "紧张", "jin zhang"),
    ("易误纠", "尽量", "jin liang"), ("易误纠", "进口", "jin kou"), ("易误纠", "民航", "min hang"),
    ("易误纠", "敏感", "min gan"), ("易误纠", "南方", "nan fang"), ("易误纠", "男生", "nan sheng"),
    ("易误纠", "蓝天", "lan tian"), ("易误纠", "懒得", "lan de"), ("易误纠", "反正", "fan zheng"),
    ("易误纠", "翻译", "fan yi"), ("易误纠", "烦恼", "fan nao"), ("易误纠", "单身", "dan shen"),
    ("易误纠", "担心", "dan xin"), ("易误纠", "但是", "dan shi"), ("易误纠", "安全", "an quan"),
    ("易误纠", "安排", "an pai"), ("易误纠", "安静", "an jing"), ("易误纠", "安慰", "an wei"),
    # 高频手机短回复 / 网词 / 口语
    ("口语", "好的", "hao de"), ("口语", "收到", "shou dao"), ("口语", "马上", "ma shang"),
    ("口语", "没事", "mei shi"), ("口语", "算了", "suan le"), ("口语", "可以", "ke yi"),
    ("口语", "不行", "bu xing"), ("口语", "等下", "deng xia"), ("口语", "知道了", "zhi dao le"),
    ("口语", "晚安", "wan an"), ("口语", "早安", "zao an"), ("口语", "哈哈", "ha ha"),
    ("口语", "离谱", "li pu"), ("口语", "绝绝子", "jue jue zi"), ("口语", "破防了", "po fang le"),
    ("口语", "太难了", "tai nan le"), ("口语", "真香", "zhen xiang"), ("口语", "内卷", "nei juan"),
    ("口语", "摸鱼", "mo yu"), ("口语", "摆烂", "bai lan"), ("口语", "社恐", "she kong"),
    ("口语", "显眼包", "xian yan bao"), ("口语", "松弛感", "song chi gan"), ("口语", "情绪价值", "qing xu jia zhi"),
    ("口语", "你吃饭了吗", "ni chi fan le ma"), ("口语", "我在路上了", "wo zai lu shang le"),
    ("口语", "等会儿聊", "deng hui er liao"), ("口语", "发我一下", "fa wo yi xia"),
    ("口语", "回头联系", "hui tou lian xi"), ("口语", "辛苦啦", "xin ku la"),
]

# 固定首屏前缀可达率测试集：(期望前2-4字前缀词, 完整模拟长串拼音, 备注)
# 模拟真实场景：用户打了一长串（后半段可能敲偏或生僻），希望候选栏前 5 格里能直接点到前 2-4 字前缀词
PREFIX_GUARD_CASES: list[tuple[str, str]] = [
    ("明天", "ming tian wo men qu chi huo guo"),
    ("今天", "jin tian tian qi zhen bu cuo ya"),
    ("晚上", "wan shang yi qi qu kan dian ying"),
    ("周末", "zhou mo you kong yi qi chi fan"),
    ("公司", "gong si zui jin kai hui tai duo"),
    ("手机", "shou ji dian chi kuai mei dian le"),
    ("微信", "wei xin fa gei ni de wen jian"),
    ("快递", "kuai di yi jing fang zai men kou"),
    ("电脑", "dian nao xi tong geng xin hen man"),
    ("北京", "bei jing zhe ji tian feng hen da"),
    ("上海", "shang hai chu cha xu yao dai san"),
    ("深圳", "shen zhen tian qi zhen de hen re"),
    ("朋友", "peng you tui jian de zhe jia dian"),
    ("老板", "lao ban rang wo ming tian jiao gao"),
    ("项目", "xiang mu jin du you dian jin zhang"),
    ("代码", "dai ma ti jiao zhi qian xian ce shi"),
    ("输入法", "shu ru fa zhe ge ban ben hen kuai"),
    ("数据库", "shu ju ku cha xun you dian ka dun"),
    ("人工智能", "ren gong zhi neng fa zhan zhen kuai"),
    ("不好意思", "bu hao yi si rang ni jiu deng le"),
    ("没关系", "mei guan xi xia ci zai shuo ba"),
    ("差不多", "cha bu duo shi dian neng dao jia"),
    ("一会儿", "yi hui er wo gei ni da dian hua"),
    ("顺便", "shun bian bang wo mai bei ka fei"),
    ("刚才", "gang cai kai hui mei kan dao xiao xi"),
    ("记得", "ji de xia ban lu shang mai dian cai"),
    ("准备", "zhun bei hao le jiu chu fa ba"),
    ("应该", "ying gai bu hui tai wan hui lai"),
    ("感觉", "gan jue zhe ci xiao guo hao hen duo"),
    ("麻烦", "ma fan bang wo kan yi xia zhe ge"),
]


class DictPinyinAnnotator:
    """用项目自带 Rime 词典做多音字安全的词级+字级注音（零第三方依赖）。"""

    def __init__(self, cn_dicts_dir: Path):
        self.char_py: dict[str, tuple[str, int]] = {}
        self.word_py: dict[str, tuple[str, int]] = {}
        self.max_word_len = 1
        self._load(cn_dicts_dir)

    def _load(self, d: Path) -> None:
        for fname in ("8105.dict.yaml", "base.dict.yaml", "ext.dict.yaml"):
            path = d / fname
            if not path.is_file():
                continue
            in_body = False
            with path.open("r", encoding="utf-8", errors="ignore") as f:
                for raw in f:
                    line = raw.strip()
                    if not in_body:
                        if line == "...":
                            in_body = True
                        continue
                    if not line or line.startswith("#"):
                        continue
                    parts = line.split("\t")
                    if len(parts) < 2:
                        continue
                    word = parts[0].strip()
                    if not word or not PURE_HAN_RE.match(word):
                        continue
                    raw_py = parts[1].strip().lower()
                    # 去掉万象辅助码（如 ;ab）
                    syls = [s.split(";")[0] for s in raw_py.split() if s]
                    if len(syls) != len(word) or any(not s.isalpha() for s in syls):
                        continue
                    freq = 1
                    if len(parts) >= 3:
                        try:
                            freq = int(parts[2])
                        except ValueError:
                            freq = 1
                    py_str = " ".join(syls)
                    if len(word) == 1:
                        prev = self.char_py.get(word)
                        if prev is None or freq > prev[1]:
                            self.char_py[word] = (py_str, freq)
                    elif len(word) <= 6:
                        prev = self.word_py.get(word)
                        if prev is None or freq > prev[1]:
                            self.word_py[word] = (py_str, freq)
                        if len(word) > self.max_word_len:
                            self.max_word_len = len(word)

    def annotate(self, text: str) -> str | None:
        n = len(text)
        out: list[str] = []
        i = 0
        while i < n:
            matched = False
            for L in range(min(self.max_word_len, n - i), 1, -1):
                sub = text[i : i + L]
                hit = self.word_py.get(sub)
                if hit is not None:
                    out.append(hit[0])
                    i += L
                    matched = True
                    break
            if not matched:
                ch = text[i]
                hit = self.char_py.get(ch)
                if hit is None:
                    return None
                out.append(hit[0])
                i += 1
        return " ".join(out)


def to_t9(pinyin_compact: str) -> str:
    return "".join(T9_MAP[c] for c in pinyin_compact if c in T9_MAP)


def make_jianpin(syls: list[str], rng: random.Random) -> str:
    """自然简拼：纯首字母或半简拼（保留部分完整音节）。"""
    if len(syls) <= 4 or rng.random() < 0.65:
        return "".join(s[0] for s in syls)
    # 混合简拼：随机保留 1-2 个完整音节，其余首字母
    keep_idx = set(rng.sample(range(len(syls)), k=min(2, max(1, len(syls) // 3))))
    return "".join(s if idx in keep_idx else s[0] for idx, s in enumerate(syls))


def make_light_p26_typo(syls: list[str], rng: random.Random) -> str:
    """轻度真实误触：仅 1 处物理邻键替换或相邻转置（模拟真实手滑，不做夸张破坏）。"""
    compact = "".join(syls)
    if len(compact) < 4:
        return compact
    pos = rng.randint(1, len(compact) - 2)
    if rng.random() < 0.45 and compact[pos] != compact[pos + 1]:
        # 相邻两键敲反（高频手速错）
        return compact[:pos] + compact[pos + 1] + compact[pos] + compact[pos + 2 :]
    ch = compact[pos]
    nb = QWERTY_NEIGHBORS.get(ch, "")
    if nb:
        return compact[:pos] + rng.choice(nb) + compact[pos + 1 :]
    return compact


def make_light_t9_typo(syls: list[str], rng: random.Random) -> str:
    """轻度九键误触：仅 1 位物理邻键误触（长度>=5位时触发）。"""
    digits = to_t9("".join(syls))
    if len(digits) < 5:
        return digits
    pos = rng.randint(1, len(digits) - 2)
    nb = T9_NEIGHBORS.get(digits[pos], "")
    if nb:
        return digits[:pos] + rng.choice(nb) + digits[pos + 1 :]
    return digits


def download_source(rel_path: str, dest: Path) -> bool:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_file() and dest.stat().st_size > 10_000:
        return True
    hosts = [os.environ.get("HF_ENDPOINT", "").rstrip("/")] if os.environ.get("HF_ENDPOINT") else [
        "https://hf-mirror.com",
        "https://huggingface.co",
    ]
    tmp = dest.with_suffix(dest.suffix + ".part")
    for host in hosts:
        url = f"{host}/{rel_path}"
        res = subprocess.run(
            ["curl", "-fSL", "--connect-timeout", "12", "--max-time", "120", "-o", str(tmp), url],
            capture_output=True,
            text=True,
        )
        if res.returncode == 0 and tmp.is_file() and tmp.stat().st_size > 10_000:
            tmp.replace(dest)
            return True
    return False


def ensure_pool(rebuild: bool = False) -> Path:
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    if POOL_PATH.is_file() and not rebuild:
        return POOL_PATH

    print("[Pool] 正在构建 2-15 字真实中文日常语料池（含高频短词与口语短句）...", flush=True)
    annotator = DictPinyinAnnotator(CN_DICTS_DIR)
    seen: set[str] = set()
    rows: list[tuple[str, str, str]] = []

    # 1. 从高频词典补充真实 2-4 字常用词（确保手机端核心短词覆盖）
    short_words = [
        (w, py, freq)
        for w, (py, freq) in annotator.word_py.items()
        if 2 <= len(w) <= 4 and freq >= 500
    ]
    short_words.sort(key=lambda x: -x[2])
    for w, py, _ in short_words[:35_000]:
        if w not in seen:
            seen.add(w)
            rows.append(("高频短词", w, py))

    # 2. 从真实人类自然语料提取 2-15 字子句与自然句
    for domain, fname, rel_path in NATURAL_SOURCES:
        src_path = RAW_CACHE_DIR / fname
        if not src_path.is_file():
            download_source(rel_path, src_path)
        if not src_path.is_file():
            continue
        added = 0
        with src_path.open("r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                if added >= 60_000:
                    break
                try:
                    obj = json.loads(line)
                except json.JSONDecodeError:
                    continue
                for key in ("text1", "text2", "sentence1", "sentence2", "text", "question", "title"):
                    val = obj.get(key)
                    if not isinstance(val, str) or not val or NOISE_RE.search(val):
                        continue
                    for seg in SPLIT_RE.split(val):
                        seg = seg.strip()
                        if not (2 <= len(seg) <= 15):
                            continue
                        if not PURE_HAN_RE.match(seg) or REPEAT_RE.search(seg):
                            continue
                        if seg in seen:
                            continue
                        py = annotator.annotate(seg)
                        if not py:
                            continue
                        seen.add(seg)
                        rows.append((domain, seg, py))
                        added += 1

    with gzip.open(POOL_PATH, "wt", encoding="utf-8") as gz:
        gz.write("domain\ttext\tpinyin\n")
        for d, t, p in rows:
            gz.write(f"{d}\t{t}\t{p}\n")
    print(f"[Pool] 已生成 {len(rows):,} 条语料 -> {POOL_PATH}", flush=True)
    return POOL_PATH


def load_pool_buckets(pool_path: Path) -> dict[str, list[tuple[str, str, str]]]:
    buckets: dict[str, list[tuple[str, str, str]]] = {
        "short_2_4": [],
        "mid_5_8": [],
        "long_9_15": [],
    }
    with gzip.open(pool_path, "rt", encoding="utf-8") as gz:
        next(gz, None)
        for line in gz:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 3:
                continue
            domain, text, py = parts
            n = len(text)
            if 2 <= n <= 4:
                buckets["short_2_4"].append((domain, text, py))
            elif 5 <= n <= 8:
                buckets["mid_5_8"].append((domain, text, py))
            elif 9 <= n <= 15:
                buckets["long_9_15"].append((domain, text, py))
    return buckets


def build_main_corpus(
    buckets: dict[str, list[tuple[str, str, str]]],
    count: int,
    seed: int,
    mode_filter: str = "all",
) -> list[dict]:
    rng = random.Random(seed)
    # 贴近手机端真实长度占比：短词 45%，短句 35%，长句 20%
    len_plan = [
        ("short_2_4", int(count * 0.45)),
        ("mid_5_8", int(count * 0.35)),
        ("long_9_15", count - int(count * 0.45) - int(count * 0.35)),
    ]
    # 70% 标准输入 + 15% 简拼 + 15% 轻度误触
    if mode_filter == "p26":
        scenario_weights = [
            ("p26_std", "pinyin26", 0.70),
            ("p26_jianpin", "pinyin26", 0.15),
            ("p26_typo", "pinyin26", 0.15),
        ]
    elif mode_filter == "t9":
        scenario_weights = [
            ("t9_std", "t9", 0.70),
            ("t9_jianpin", "t9", 0.15),
            ("t9_typo", "t9", 0.15),
        ]
    else:
        scenario_weights = [
            ("p26_std", "pinyin26", 0.35),
            ("t9_std", "t9", 0.35),
            ("p26_jianpin", "pinyin26", 0.08),
            ("t9_jianpin", "t9", 0.07),
            ("p26_typo", "pinyin26", 0.08),
            ("t9_typo", "t9", 0.07),
        ]

    items: list[dict] = []
    next_id = 1
    for bucket_name, target_n in len_plan:
        pool = buckets[bucket_name]
        if not pool:
            continue
        sampled = rng.sample(pool, k=min(target_n, len(pool)))
        # 分配场景
        sc_list: list[tuple[str, str]] = []
        for sc, mode, w in scenario_weights:
            sc_list.extend([(sc, mode)] * max(1, int(round(len(sampled) * w))))
        while len(sc_list) < len(sampled):
            sc_list.append(scenario_weights[0][:2])
        sc_list = sc_list[: len(sampled)]
        rng.shuffle(sc_list)

        for (domain, text, py), (sc, mode) in zip(sampled, sc_list):
            syls = py.split()
            compact = "".join(syls)
            if sc == "p26_std":
                keys = compact
            elif sc == "t9_std":
                keys = to_t9(compact)
            elif sc == "p26_jianpin":
                keys = make_jianpin(syls, rng)
            elif sc == "t9_jianpin":
                keys = to_t9(make_jianpin(syls, rng))
            elif sc == "p26_typo":
                keys = make_light_p26_typo(syls, rng)
            elif sc == "t9_typo":
                keys = make_light_t9_typo(syls, rng)
            else:
                keys = compact

            items.append({
                "id": next_id,
                "text": text,
                "pinyin": py,
                "mode": mode,
                "scenario": sc,
                "bucket": bucket_name,
                "domain": domain,
                "keys": keys,
                "context": "",
            })
            next_id += 1
    return items


def build_fp_guard_corpus() -> list[dict]:
    items: list[dict] = []
    for idx, (domain, text, py) in enumerate(VALID_FP_GUARD, start=1):
        items.append({
            "id": idx,
            "text": text,
            "pinyin": py,
            "mode": "pinyin26",
            "scenario": "guard_valid_fp",
            "bucket": f"len_{len(text)}",
            "domain": domain,
            "keys": "".join(py.split()),
            "context": "",
        })
    return items


def build_prefix_guard_corpus() -> list[dict]:
    items: list[dict] = []
    idx = 1
    for prefix_word, full_py in PREFIX_GUARD_CASES:
        compact = "".join(full_py.split())
        items.append({
            "id": idx,
            "text": prefix_word,
            "pinyin": full_py,
            "mode": "pinyin26",
            "scenario": "guard_prefix_p26",
            "bucket": "prefix",
            "domain": "前缀可达",
            "keys": compact,
            "context": "",
        })
        idx += 1
        items.append({
            "id": idx,
            "text": prefix_word,
            "pinyin": full_py,
            "mode": "t9",
            "scenario": "guard_prefix_t9",
            "bucket": "prefix",
            "domain": "前缀可达",
            "keys": to_t9(compact),
            "context": "",
        })
        idx += 1
    return items


def compile_bench_bin() -> Path:
    build_log = WORK_DIR / "build.log"
    res = subprocess.run(
        [
            "swift", "build", "-c", "release",
            "--package-path", str(REPO_ROOT),
            "--scratch-path", str(BUILD_DIR),
            "--product", "T9Benchmark",
        ],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        build_log.write_text(res.stdout + "\n" + res.stderr, encoding="utf-8")
        print(f"编译 T9Benchmark 失败，详见 {build_log}", file=sys.stderr)
        print(res.stderr[-2000:], file=sys.stderr)
        sys.exit(1)
    return BUILD_DIR / "release" / "T9Benchmark"


def profile_args(profile: str) -> list[str]:
    if profile == "ios":
        return ["--no-grammar"]
    if profile == "ios-full":
        return ["--mandarin-full", str(REPO_ROOT / "Resources" / "Mandarin_full.t9"), "--no-grammar"]
    if profile == "desktop":
        return ["--desktop-wanxiang"]
    raise ValueError(f"Unsupported profile: {profile}")


def run_t9bench(
    bench_bin: Path,
    corpus_path: Path,
    profile: str,
    p26_strength: str,
    t9_strength: str,
    keystroke: bool,
    jobs: int,
    label: str,
    summary_out: Path,
    records_out: Path,
    decoding_profile: str = "daily",
) -> tuple[dict, list[dict]]:
    cmd = [
        str(bench_bin),
        "--json-corpus", str(corpus_path),
        "--p26-strength", p26_strength,
        "--t9-strength", t9_strength,
        "--decoding-profile", decoding_profile,
        "--jobs", str(jobs),
        "--label", label,
        "--dump-json", str(summary_out),
        "--dump-records", str(records_out),
        *profile_args(profile),
    ]
    if keystroke:
        cmd.append("--keystroke")
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        print(f"运行 T9Benchmark 失败 ({label}):\n{res.stderr}", file=sys.stderr)
        sys.exit(1)
    summary = json.loads(summary_out.read_text(encoding="utf-8"))
    records = json.loads(records_out.read_text(encoding="utf-8"))
    return summary, records


def gate_tag(ok: bool, warn: bool = False) -> str:
    if ok:
        return "PASS"
    return "WARN" if warn else "FAIL"


def evaluate_profile(
    bench_bin: Path,
    profile: str,
    main_corpus_path: Path,
    fp_corpus_path: Path,
    prefix_corpus_path: Path,
    p26_strength: str,
    t9_strength: str,
    jobs: int,
    ts: str,
    decoding_profile: str = "daily",
) -> None:
    print(f"\n{'=' * 72}")
    print(f"睡睡输入法 · 防走偏手感体检报告  [profile={profile} | decoding={decoding_profile} | p26={p26_strength} | t9={t9_strength}]")
    print(f"{'=' * 72}")

    # 1. 主分布集（逐键模式）
    main_sum, main_recs = run_t9bench(
        bench_bin, main_corpus_path, profile, p26_strength, t9_strength,
        keystroke=True, jobs=jobs, label=f"ux-{profile}-{decoding_profile}-{ts}",
        summary_out=WORK_DIR / f"main_sum_{profile}_{decoding_profile}_{ts}.json",
        records_out=WORK_DIR / f"main_rec_{profile}_{decoding_profile}_{ts}.json",
        decoding_profile=decoding_profile,
    )

    # 2. 合法拼音防误纠红线：对比 off vs 当前纠错档位
    _, fp_off_recs = run_t9bench(
        bench_bin, fp_corpus_path, profile, "off", "off",
        keystroke=True, jobs=jobs, label=f"fp-off-{profile}-{decoding_profile}",
        summary_out=WORK_DIR / f"fp_off_sum_{profile}_{decoding_profile}_{ts}.json",
        records_out=WORK_DIR / f"fp_off_rec_{profile}_{decoding_profile}_{ts}.json",
        decoding_profile=decoding_profile,
    )
    _, fp_on_recs = run_t9bench(
        bench_bin, fp_corpus_path, profile, p26_strength, t9_strength,
        keystroke=True, jobs=jobs, label=f"fp-on-{profile}-{decoding_profile}",
        summary_out=WORK_DIR / f"fp_on_sum_{profile}_{decoding_profile}_{ts}.json",
        records_out=WORK_DIR / f"fp_on_rec_{profile}_{decoding_profile}_{ts}.json",
        decoding_profile=decoding_profile,
    )

    # 3. 首屏前缀词可达率
    _, prefix_recs = run_t9bench(
        bench_bin, prefix_corpus_path, profile, p26_strength, t9_strength,
        keystroke=True, jobs=jobs, label=f"prefix-{profile}-{decoding_profile}",
        summary_out=WORK_DIR / f"prefix_sum_{profile}_{decoding_profile}_{ts}.json",
        records_out=WORK_DIR / f"prefix_rec_{profile}_{decoding_profile}_{ts}.json",
        decoding_profile=decoding_profile,
    )

    # --- 统计各长度桶 ---
    bucket_stats: dict[str, dict[str, int]] = defaultdict(lambda: {"n": 0, "t1": 0, "t5": 0})
    for r in main_recs:
        b = bucket_stats[r["bucket"]]
        b["n"] += 1
        if r["rank"] == 1:
            b["t1"] += 1
        if 1 <= r["rank"] <= 5:
            b["t5"] += 1

    short_t1 = bucket_stats["short_2_4"]["t1"] * 100.0 / max(1, bucket_stats["short_2_4"]["n"])
    short_t5 = bucket_stats["short_2_4"]["t5"] * 100.0 / max(1, bucket_stats["short_2_4"]["n"])
    mid_t1 = bucket_stats["mid_5_8"]["t1"] * 100.0 / max(1, bucket_stats["mid_5_8"]["n"])
    long_t1 = bucket_stats["long_9_15"]["t1"] * 100.0 / max(1, bucket_stats["long_9_15"]["n"])

    # --- 统计防误纠红线 ---
    off_map = {r["id"]: r for r in fp_off_recs}
    fp_off_top1_hits = 0
    fp_regressions: list[tuple[str, str, str, str]] = []  # (expected, keys, off_top1, on_top1)
    for r_on in fp_on_recs:
        r_off = off_map[r_on["id"]]
        if r_off["rank"] == 1:
            fp_off_top1_hits += 1
            if r_on["rank"] != 1:
                fp_regressions.append((r_on["expected"], r_on["keys"], r_off["top1"], r_on["top1"]))
    fp_rate = len(fp_regressions) * 100.0 / max(1, fp_off_top1_hits)
    fp_on_top1 = sum(1 for r in fp_on_recs if r["rank"] == 1) * 100.0 / max(1, len(fp_on_recs))

    # --- 统计首屏前缀可达率（检查 top5 是否包含期望前缀词，或 top1 整句以该前缀词开头） ---
    def prefix_reachable(rec: dict) -> bool:
        target = rec["expected"]
        if target in rec["top5"]:
            return True
        return False

    p26_pref = [r for r in prefix_recs if r["scenario"] == "guard_prefix_p26"]
    t9_pref = [r for r in prefix_recs if r["scenario"] == "guard_prefix_t9"]
    p26_pref_pct = sum(1 for r in p26_pref if prefix_reachable(r)) * 100.0 / max(1, len(p26_pref))
    t9_pref_pct = sum(1 for r in t9_pref if prefix_reachable(r)) * 100.0 / max(1, len(t9_pref))
    all_pref_pct = sum(1 for r in prefix_recs if prefix_reachable(r)) * 100.0 / max(1, len(prefix_recs))

    # --- 打印 5 维体检总表 ---
    print("\n【一、核心体验门禁（五维体检表）】")
    print(f"  1. 日常短词 (2-4字, n={bucket_stats['short_2_4']['n']}): "
          f"Top-1 {short_t1:5.2f}% | Top-5 {short_t5:5.2f}%  [{gate_tag(short_t1 >= 80.0, warn=short_t1 >= 70.0)}]")
    print(f"  2. 短句/长句准确度: "
          f"5-8字 Top-1 {mid_t1:5.2f}% (n={bucket_stats['mid_5_8']['n']}) | "
          f"9-15字 Top-1 {long_t1:5.2f}% (n={bucket_stats['long_9_15']['n']})")
    print(f"  3. 合法拼音防误纠红线 (n={len(fp_on_recs)}): "
          f"误纠率 {fp_rate:4.2f}% ({len(fp_regressions)}/{fp_off_top1_hits}) | 合法词Top-1 {fp_on_top1:5.2f}%  "
          f"[{gate_tag(fp_rate <= 2.0, warn=fp_rate <= 5.0)} | 红线 <=2%]")
    print(f"  4. 长串首屏前缀可达率 (前5格独立前缀词): "
          f"综合 {all_pref_pct:5.1f}% (P26 {p26_pref_pct:5.1f}% / T9 {t9_pref_pct:5.1f}%)  "
          f"[{gate_tag(all_pref_pct >= 60.0, warn=all_pref_pct >= 35.0)} | 红线 >=60%]")
    print(f"  5. 整串解码耗时参考 (逐键模式): "
          f"Avg {main_sum['avgMs']:.2f}ms | P95 {main_sum['p95Ms']:.2f}ms | P99 {main_sum['p99Ms']:.2f}ms")

    print("\n【二、分场景明细（70% 正常输入 + 15% 简拼 + 15% 轻度误触）】")
    print(f"  综合: Top-1 {main_sum['top1Pct']:.2f}% | Top-5 {main_sum['top5Pct']:.2f}% | 字级 {main_sum['charAccPct']:.2f}%")
    for s in main_sum["scenarios"]:
        n = max(1, s["count"])
        t1 = s["top1"] * 100.0 / n
        t5 = s["top5"] * 100.0 / n
        ca = s["charHits"] * 100.0 / max(1, s["charTotal"])
        print(f"    {s['scenario']:12s} (n={s['count']:4d}): Top-1 {t1:5.2f}% | Top-5 {t5:5.2f}% | 字级 {ca:5.2f}% | P95 {s['p95Ms']:5.2f}ms")

    if fp_regressions:
        print("\n【三、合法拼音被过度纠错样本（最高优先级修复）】")
        for exp, keys, off_t1, on_t1 in fp_regressions[:12]:
            print(f"    [误纠] {keys} -> 期望「{exp}」(关纠错={off_t1})，开纠错后被改为「{on_t1}」")

    prefix_misses = [r for r in prefix_recs if not prefix_reachable(r)]
    if prefix_misses:
        print(f"\n【四、首屏前缀词被挤出前5格样本（共 {len(prefix_misses)}/{len(prefix_recs)} 条，展示前 8 条）】")
        for r in prefix_misses[:8]:
            print(f"    [{r['scenario']}] 期望前缀「{r['expected']}」| top5={r['top5']}")

    # 保存本次汇总并与上次同 profile 自动对比
    snapshot = {
        "ts": ts,
        "profile": profile,
        "top1Pct": main_sum["top1Pct"],
        "top5Pct": main_sum["top5Pct"],
        "charAccPct": main_sum["charAccPct"],
        "shortTop1": short_t1,
        "midTop1": mid_t1,
        "longTop1": long_t1,
        "fpRate": fp_rate,
        "prefixReachPct": all_pref_pct,
        "p95Ms": main_sum["p95Ms"],
    }
    latest_path = WORK_DIR / f"latest-{profile}.json"
    if latest_path.is_file():
        prev = json.loads(latest_path.read_text(encoding="utf-8"))
        print(f"\n【对比上次 {profile} ({prev.get('ts')} -> {ts})】")
        print(
            f"  综合Top-1: {snapshot['top1Pct'] - prev['top1Pct']:+.2f}% | "
            f"短词Top-1: {snapshot['shortTop1'] - prev['shortTop1']:+.2f}% | "
            f"误纠率: {snapshot['fpRate'] - prev['fpRate']:+.2f}% | "
            f"前缀可达: {snapshot['prefixReachPct'] - prev['prefixReachPct']:+.1f}% | "
            f"P95: {snapshot['p95Ms'] - prev['p95Ms']:+.2f}ms"
        )
    else:
        print(f"\n[已记录基线] {latest_path}（下次运行将自动对比涨跌）")
    latest_path.write_text(json.dumps(snapshot, ensure_ascii=False, indent=2), encoding="utf-8")


def main() -> None:
    ap = argparse.ArgumentParser(description="睡睡输入法 · 防走偏真实手感与回归门禁评测脚本")
    ap.add_argument("-n", "--count", type=int, default=1200, help="主分布随机抽样句数（默认 1200）")
    ap.add_argument("--seed", type=int, default=None, help="固定随机种子（用于严格 A/B 回归）")
    ap.add_argument("--profile", choices=["ios", "ios-full", "desktop", "both"], default="ios")
    ap.add_argument("--mode", choices=["all", "p26", "t9"], default="all", help="测试模式过滤（默认 all）")
    ap.add_argument("--generate-only", type=str, default=None, help="仅生成主分布 JSON 语料到指定路径并退出")
    ap.add_argument("--p26-strength", default="standard", choices=["off", "conservative", "standard", "enhanced"])
    ap.add_argument("--t9-strength", default="standard", choices=["off", "conservative", "standard", "enhanced"])
    ap.add_argument("--decoding-profile", default="daily", choices=["daily", "sentence"], help="候选偏好档位（默认 daily）")
    ap.add_argument("--jobs", type=int, default=max(1, min(8, os.cpu_count() or 4)))
    ap.add_argument("--rebuild-pool", action="store_true", help="强制重建本地语料池")
    args = ap.parse_args()

    seed = args.seed if args.seed is not None else int(time.time()) % 1_000_000
    ts = time.strftime("%Y%m%d-%H%M%S")

    pool_path = ensure_pool(rebuild=args.rebuild_pool)
    buckets = load_pool_buckets(pool_path)
    print(
        f"[Corpus] seed={seed} | 语料池可用: 2-4字={len(buckets['short_2_4']):,}, "
        f"5-8字={len(buckets['mid_5_8']):,}, 9-15字={len(buckets['long_9_15']):,}",
        flush=True,
    )

    main_items = build_main_corpus(buckets, args.count, seed, mode_filter=args.mode)
    if args.generate_only:
        out = Path(args.generate_only)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(main_items, ensure_ascii=False), encoding="utf-8")
        print(f"[Corpus] 已导出 {len(main_items)} 条语料 -> {out}", flush=True)
        return
    fp_items = build_fp_guard_corpus()
    prefix_items = build_prefix_guard_corpus()

    main_path = WORK_DIR / f"corpus_main_{ts}.json"
    fp_path = WORK_DIR / "corpus_guard_fp.json"
    prefix_path = WORK_DIR / "corpus_guard_prefix.json"
    main_path.write_text(json.dumps(main_items, ensure_ascii=False), encoding="utf-8")
    fp_path.write_text(json.dumps(fp_items, ensure_ascii=False), encoding="utf-8")
    prefix_path.write_text(json.dumps(prefix_items, ensure_ascii=False), encoding="utf-8")

    bench_bin = compile_bench_bin()
    profiles = ["ios", "desktop"] if args.profile == "both" else [args.profile]
    for prof in profiles:
        evaluate_profile(
            bench_bin=bench_bin,
            profile=prof,
            main_corpus_path=main_path,
            fp_corpus_path=fp_path,
            prefix_corpus_path=prefix_path,
            p26_strength=args.p26_strength,
            t9_strength=args.t9_strength,
            jobs=args.jobs,
            ts=ts,
            decoding_profile=args.decoding_profile,
        )


if __name__ == "__main__":
    main()
