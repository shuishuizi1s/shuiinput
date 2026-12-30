#!/usr/bin/env python3
"""Generate Resources/RimeData/wubi86_ext.dict.yaml from existing modern Chinese dictionaries.

Uses single-character full codes and stems from Resources/RimeData/wubi86.dict.yaml
and standard Wubi 86 phrase-encoding rules:
  - 2 chars: AaAbBaBb
  - 3 chars: AaBaCaCb
  - 4+ chars: AaBaCaZa

Selects high-frequency modern phrases from Resources/RimeData/cn_dicts/base.dict.yaml
plus a curated supplement of contemporary apps, brands, and everyday terms, while
skipping phrases already present in wubi86.dict.yaml and scaling weights below classic
high-frequency Wubi entries so existing #1 candidates remain stable.
"""

from __future__ import annotations

import collections
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WUBI_BASE = ROOT / "Resources/RimeData/wubi86.dict.yaml"
CN_BASE = ROOT / "Resources/RimeData/cn_dicts/base.dict.yaml"
OUT_EXT = ROOT / "Resources/RimeData/wubi86_ext.dict.yaml"

# Threshold tuned so common modern vocabulary is well covered (~61k phrases)
# without breaking classic unique 4-code auto-commits (e.g. imya -> 测试, ltif -> 输入法).
MIN_BASE_WEIGHT = 8000
MAX_PHRASE_LEN = 8

# High-frequency contemporary words that may sit below MIN_BASE_WEIGHT in base.dict.yaml
# or only appear in ext.dict.yaml, boosted so they rank cleanly among modern phrases.
CURATED_MODERN_WORDS: list[tuple[str, int]] = [
    # Apps, platforms & internet services
    ("微信", 790000),
    ("抖音", 260000),
    ("支付宝", 260000),
    ("小红书", 240000),
    ("拼多多", 240000),
    ("美团", 240000),
    ("高德", 220000),
    ("高德地图", 200000),
    ("百度地图", 180000),
    ("腾讯地图", 160000),
    ("哔哩哔哩", 220000),
    ("快手", 200000),
    ("知乎", 200000),
    ("豆瓣", 180000),
    ("闲鱼", 200000),
    ("得物", 160000),
    ("携程", 180000),
    ("飞猪", 160000),
    ("滴滴", 200000),
    ("顺丰", 200000),
    ("菜鸟", 180000),
    ("盒马", 180000),
    ("山姆", 160000),
    ("叮咚买菜", 150000),
    ("钉钉", 200000),
    ("飞书", 200000),
    ("企业微信", 200000),
    ("腾讯会议", 200000),
    ("腾讯视频", 180000),
    ("爱奇艺", 180000),
    ("优酷", 160000),
    ("网易云", 180000),
    ("网易云音乐", 180000),
    ("金山文档", 160000),
    ("石墨文档", 150000),
    ("语雀", 150000),
    ("百度网盘", 180000),
    ("阿里云盘", 180000),
    ("夸克", 160000),
    ("剪映", 180000),
    ("醒图", 150000),
    ("美图秀秀", 160000),
    ("微信公众号", 180000),
    ("微信小程序", 180000),
    ("公众号", 200000),
    ("小程序", 200000),
    ("朋友圈", 200000),
    ("视频号", 180000),
    ("订阅号", 150000),
    ("服务号", 150000),
    ("直播间", 180000),
    ("直播带货", 160000),
    ("短视频", 200000),
    ("刷视频", 160000),
    ("自媒体", 180000),
    ("播客", 160000),
    ("有声书", 150000),
    # Tech, AI & hardware
    ("大模型", 220000),
    ("人工智能", 220000),
    ("智能体", 180000),
    ("具身智能", 150000),
    ("人形机器人", 160000),
    ("自动驾驶", 180000),
    ("智驾", 160000),
    ("低空经济", 150000),
    ("元宇宙", 160000),
    ("光刻机", 180000),
    ("算力", 180000),
    ("鸿蒙", 180000),
    ("华为", 220000),
    ("比亚迪", 200000),
    ("特斯拉", 200000),
    ("字节跳动", 180000),
    ("英伟达", 180000),
    ("马斯克", 180000),
    ("苹果手机", 180000),
    ("苹果手表", 150000),
    ("折叠屏", 160000),
    ("降噪耳机", 160000),
    ("蓝牙耳机", 180000),
    ("机械键盘", 160000),
    ("智能手表", 160000),
    ("充电宝", 200000),
    ("共享充电宝", 160000),
    ("共享单车", 180000),
    ("充电桩", 180000),
    ("换电站", 160000),
    ("固态电池", 160000),
    ("锂电池", 180000),
    ("新能源", 200000),
    ("新能源汽车", 180000),
    ("增程", 150000),
    ("混动", 160000),
    ("纯电", 160000),
    ("无线充", 150000),
    ("数据线", 160000),
    ("充电线", 160000),
    ("钢化膜", 160000),
    ("手机壳", 160000),
    ("扫地机器人", 160000),
    ("空气炸锅", 160000),
    ("洗碗机", 160000),
    ("烘干机", 160000),
    ("投影仪", 160000),
    ("云原生", 150000),
    ("微服务", 150000),
    ("前后端", 150000),
    ("睡睡输入法", 200000),
    # Daily life, payments, transit & consumer brands
    ("二维码", 200000),
    ("收款码", 160000),
    ("付款码", 160000),
    ("乘车码", 160000),
    ("健康码", 160000),
    ("核酸检测", 160000),
    ("扫码", 200000),
    ("网约车", 180000),
    ("顺风车", 160000),
    ("高铁", 200000),
    ("外卖员", 160000),
    ("快递员", 160000),
    ("快递柜", 160000),
    ("自助点餐", 150000),
    ("预制菜", 160000),
    ("瑞幸", 180000),
    ("蜜雪冰城", 180000),
    ("霸王茶姬", 160000),
    ("喜茶", 160000),
    ("海底捞", 180000),
    ("胖东来", 160000),
    # Everyday internet & modern expressions
    ("点赞", 200000),
    ("热搜", 200000),
    ("拼单", 160000),
    ("团购", 180000),
    ("打卡", 180000),
    ("打工人", 160000),
    ("内卷", 160000),
    ("躺平", 160000),
    ("破防", 160000),
    ("显眼包", 150000),
    ("情绪价值", 160000),
    ("性价比", 180000),
    ("松弛感", 160000),
    ("搭子", 160000),
    ("平替", 160000),
    ("种草", 160000),
    ("拔草", 150000),
    ("避雷", 160000),
    ("私域流量", 150000),
    ("碳中和", 160000),
    ("碳达峰", 150000),
    ("普拉提", 150000),
    ("轻食", 150000),
    ("减脂", 160000),
    ("增肌", 160000),
]


def is_cjk(text: str) -> bool:
    return all("\u4e00" <= ch <= "\u9fff" for ch in text)


def load_wubi_base() -> tuple[dict[str, str], set[str]]:
    char_codes: dict[str, list[tuple[str, int]]] = collections.defaultdict(list)
    char_stem: dict[str, str] = {}
    existing_phrases: set[str] = set()

    with WUBI_BASE.open("r", encoding="utf-8") as fh:
        in_body = False
        for line in fh:
            s = line.strip()
            if s == "...":
                in_body = True
                continue
            if not in_body or not s or s.startswith("#"):
                continue
            parts = s.split("\t")
            text = parts[0]
            code = parts[1] if len(parts) > 1 else ""
            weight = int(parts[2]) if len(parts) > 2 and parts[2].isdigit() else 0
            stem = parts[3] if len(parts) > 3 else ""
            if len(text) == 1:
                if stem:
                    char_stem[text] = stem
                if code:
                    char_codes[text].append((code, weight))
            else:
                existing_phrases.add(text)

    best_code: dict[str, str] = {}
    for ch, items in char_codes.items():
        if ch in char_stem:
            best_code[ch] = char_stem[ch]
        else:
            items.sort(key=lambda item: (len(item[0]), item[1]), reverse=True)
            best_code[ch] = items[0][0]

    return best_code, existing_phrases


def encode_phrase(phrase: str, best_code: dict[str, str]) -> str | None:
    codes: list[str] = []
    for ch in phrase:
        c = best_code.get(ch)
        if not c or len(c) < 2:
            return None
        codes.append(c)
    n = len(codes)
    if n == 2:
        return codes[0][:2] + codes[1][:2]
    if n == 3:
        return codes[0][0] + codes[1][0] + codes[2][:2]
    if n >= 4:
        return codes[0][0] + codes[1][0] + codes[2][0] + codes[-1][0]
    return None


def scale_weight(raw_weight: int) -> int:
    # Keep extension weights strictly below classic high-frequency wubi86 entries
    # (median ~1,300,000) while preserving relative frequency ordering.
    return max(10_000, min(800_000, int(raw_weight * 0.8)))


def main() -> None:
    best_code, existing_phrases = load_wubi_base()
    entries: dict[str, tuple[str, int]] = {}

    with CN_BASE.open("r", encoding="utf-8") as fh:
        in_body = False
        for line in fh:
            s = line.strip()
            if s == "...":
                in_body = True
                continue
            if not in_body or not s or s.startswith("#"):
                continue
            parts = s.split("\t")
            text = parts[0]
            if text in existing_phrases or not (2 <= len(text) <= MAX_PHRASE_LEN and is_cjk(text)):
                continue
            raw_weight = int(parts[2]) if len(parts) > 2 and parts[2].isdigit() else 0
            if raw_weight < MIN_BASE_WEIGHT:
                continue
            code = encode_phrase(text, best_code)
            if not code:
                continue
            w = scale_weight(raw_weight)
            prev = entries.get(text)
            if prev is None or w > prev[1]:
                entries[text] = (code, w)

    curated_added = 0
    for text, boosted_weight in CURATED_MODERN_WORDS:
        if text in existing_phrases or not is_cjk(text):
            continue
        code = encode_phrase(text, best_code)
        if not code:
            continue
        prev = entries.get(text)
        if prev is None:
            entries[text] = (code, boosted_weight)
            curated_added += 1
        elif boosted_weight > prev[1]:
            entries[text] = (code, boosted_weight)

    sorted_rows = sorted(entries.items(), key=lambda item: (item[1][0], -item[1][1], item[0]))

    header = [
        "# Rime dictionary: wubi86_ext",
        "# encoding: utf-8",
        "#",
        "# Modern Chinese phrase extension for ShuiShui Wubi 86.",
        "# Generated by Scripts/build_wubi_ext.py from cn_dicts/base.dict.yaml",
        "# plus curated contemporary vocabulary.",
        "",
        "---",
        "name: wubi86_ext",
        'version: "2026.1"',
        "sort: by_weight",
        "columns:",
        "  - text",
        "  - code",
        "  - weight",
        "...",
        "",
    ]

    with OUT_EXT.open("w", encoding="utf-8") as fh:
        fh.write("\n".join(header))
        for text, (code, weight) in sorted_rows:
            fh.write(f"{text}\t{code}\t{weight}\n")

    print(
        f"Generated {OUT_EXT.relative_to(ROOT)}: {len(sorted_rows)} phrases "
        f"(curated new: {curated_added})"
    )


if __name__ == "__main__":
    main()
