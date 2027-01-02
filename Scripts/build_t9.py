"""Compile the offline T9 character + word-lattice + word-bigram + exact-pinyin-abbrev model (T9C5). See DEVELOPMENT.md for source files."""
from collections import defaultdict
from hashlib import sha256
from math import log, log2
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RIME = ROOT / "Resources/RimeData"
RIME_IOS = ROOT / "Resources/RimeDataIOS"
OUTPUT = ROOT / "Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9"
EXTRACTOR_CPP = ROOT / "Scripts/extract_t9_word_bigrams.cpp"
# Cassotis Lexicon c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a, data/generated (CC BY-SA 4.0).
SOURCES = {
    "dict_char_lm_sc.txt": "77d85609847aca813a376181b26c1aad6bffe37130036475408a47def1ce72d1",
    "dict_conversation_frequency_sc.txt": "10e7d59beebfc42a9983efe3dad909f9c3efe8c03e14e7f41cdbf173d71553de",
}
START, END = "\x02", "\x03"
SCALE = 8
# Minimum frequency thresholds in rime-ice base.dict.yaml to keep T9 vocabulary clean
# and avoid low-frequency obscure compounds polluting high-ambiguity 9-key decoding.
BASE_MIN_COUNT = {2: 1500, 3: 500, 4: 500, 5: 500}
FULL_MIN_COUNT = {2: 100, 3: 50, 4: 30, 5: 50}
FULL_TENCENT_MIN_COUNT = {2: 500, 3: 300, 4: 200, 5: 200}


def rows(path):
    for line in path.read_text(encoding="utf-8").split("\n"):
        fields = line.split("\t")
        if not line.startswith("#") and len(fields) >= 2 and fields[1].lstrip("-").isdigit():
            yield fields[0], int(fields[1])


def dictionary(path):
    for line in path.read_text(encoding="utf-8").splitlines():
        fields = line.split("\t")
        if not line.startswith("#") and len(fields) == 3 and fields[2].isdigit():
            yield fields[0], fields[1], int(fields[2])


def quantize_tier(count):
    if count <= 0:
        return 1
    return max(1, min(15, round(log2(max(count, 1) / 200.0))))


LETTER_TO_DIGIT = {
    "a": 0, "b": 0, "c": 0,
    "d": 1, "e": 1, "f": 1,
    "g": 2, "h": 2, "i": 2,
    "j": 3, "k": 3, "l": 3,
    "m": 4, "n": 4, "o": 4,
    "p": 5, "q": 5, "r": 5, "s": 5,
    "t": 6, "u": 6, "v": 6,
    "w": 7, "x": 7, "y": 7, "z": 7,
}


def encode_t9_digits(pinyin_str, min_len=3):
    """Pack up to 19 T9 digits ('2'..'9' -> 0..7) into a UInt64: (len << 57) | packed_3bit_digits."""
    digits = []
    for ch in pinyin_str.lower():
        if ch in LETTER_TO_DIGIT:
            digits.append(LETTER_TO_DIGIT[ch])
        elif ch in (" ", "'"):
            continue
        else:
            return None
    n = len(digits)
    if n < min_len or n > 19:
        return None
    packed = 0
    for d in digits:
        packed = (packed << 3) | d
    return (n << 57) | packed


def build_weighted_phrases_and_lattice(ids, full=False):
    """Build sorted T9C2 phrase table AND sorted T9C3 word-lattice index (16 bytes/entry)."""
    best_count = {}
    best_pinyin = {}
    min_counts = FULL_MIN_COUNT if full else BASE_MIN_COUNT

    dict_sources = [(RIME / "cn_dicts/base.dict.yaml", min_counts)]
    if full:
        for rel, thresholds in [
            ("cn_dicts/ext.dict.yaml", FULL_MIN_COUNT),
            ("cn_dicts/others.dict.yaml", FULL_MIN_COUNT),
            ("cn_dicts/tencent.dict.yaml", FULL_TENCENT_MIN_COUNT),
        ]:
            path = RIME / rel
            if path.exists():
                dict_sources.append((path, thresholds))

    for dict_path, thresholds in dict_sources:
        for word, pinyin, count in dictionary(dict_path):
            length = len(word)
            min_count = thresholds.get(length)
            if min_count is None or count < min_count or not all(c in ids for c in word):
                continue
            if count > best_count.get(word, 0):
                best_count[word] = count
                best_pinyin[word] = pinyin
    for word, pinyin, count in dictionary(RIME / "shuishui_pinyin.dict.yaml"):
        if 2 <= len(word) <= 5 and all(c in ids for c in word):
            effective = max(count, 12800)
            if effective > best_count.get(word, 0):
                best_count[word] = effective
                best_pinyin[word] = pinyin

    entries = []
    lattice = []
    min_lattice_tier = 1 if full else 3
    max_per_digit_key = 24 if full else 18
    for word, count in best_count.items():
        tier = quantize_tier(count)
        key = 0
        for c in word:
            key = (key << 12) | ids[c]
        entries.append((key << 4) | tier)
        # Include 2..4 char words in the mmap'd word lattice.
        if 2 <= len(word) <= 4 and tier >= min_lattice_tier:
            digit_key = encode_t9_digits(best_pinyin[word])
            if digit_key is not None:
                payload = (key << 16) | (len(word) << 8) | (tier & 0xFF)
                lattice.append((digit_key, tier, payload))

    entries.sort()
    # Sort by digit_key ASC, tier DESC so binary search finds highest-frequency words first.
    lattice.sort(key=lambda item: (item[0], -item[1], item[2]))
    capped = []
    prev_key = None
    run = 0
    for digit_key, _, payload in lattice:
        if digit_key == prev_key:
            run += 1
            if run > max_per_digit_key:
                continue
        else:
            prev_key = digit_key
            run = 1
        capped.append((digit_key, payload))
    return entries, capped, best_count, best_pinyin


MASK64 = (1 << 64) - 1


def splitmix64(x):
    x = (x + 0x9E3779B97F4A7C15) & MASK64
    x = ((x ^ (x >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    x = ((x ^ (x >> 27)) * 0x94D049BB133111EB) & MASK64
    return (x ^ (x >> 31)) & MASK64


def hash_word_pair_58(prev_key, next_key):
    """Deterministic 58-bit hash for a (prev_word_key, next_word_key) pair; mirrors Swift."""
    h = splitmix64(prev_key ^ splitmix64(next_key ^ 0x517CC1B727220A95))
    return (h >> 6) & ((1 << 58) - 1)


def word_key(word, ids):
    key = 0
    for c in word:
        cid = ids.get(c)
        if cid is None:
            return None
        key = (key << 12) | cid
    return key


def build_word_bigrams(ids, best_count, max_entries=1_300_000, full=False):
    """Extract high-confidence 1..4 char word-to-word bigrams from Rime .gram tries."""
    bgw = RIME_IOS / "zh-hans-t-essay-bgw.gram"
    wx = RIME / "wanxiang-lts-zh-hans.gram"
    if not EXTRACTOR_CPP.exists() or (not bgw.exists() and not wx.exists()):
        print("Skipping T9C5 word bigrams: extractor or .gram files not found.")
        return []

    if full:
        max_entries = max(max_entries, 2_500_000)

    vocab_words = []
    # Include top high-frequency single characters for 1-char <-> 2..4-char word transitions.
    single_char_limit = 1202 if full else 802
    for ch, cid in ids.items():
        if 3 <= cid <= single_char_limit:
            tier = 12 if cid <= 102 else (10 if cid <= 252 else 8)
            vocab_words.append((ch, tier))
    min_bigram_tier = 2 if full else 3
    for word, count in best_count.items():
        if 2 <= len(word) <= 4:
            tier = quantize_tier(count)
            if tier >= min_bigram_tier:
                vocab_words.append((word, tier))

    with tempfile.TemporaryDirectory(prefix="t9c4_") as tmp:
        tmp_dir = Path(tmp)
        bin_path = tmp_dir / "extract_t9_word_bigrams"
        vocab_path = tmp_dir / "vocab.tsv"
        subprocess.run(
            ["clang++", "-O3", "-std=c++17", str(EXTRACTOR_CPP), "-o", str(bin_path)],
            check=True,
        )
        with vocab_path.open("w", encoding="utf-8") as vf:
            for word, tier in vocab_words:
                vf.write(f"{word}\t{tier}\n")
        proc = subprocess.run(
            [
                str(bin_path),
                str(bgw) if bgw.exists() else "-",
                str(wx) if wx.exists() else "-",
                str(vocab_path),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        if proc.stderr:
            print(proc.stderr.strip())

        pairs_len4 = []
        pairs_len5 = []
        pairs_len6p = []
        char_word_pairs = []
        for line in proc.stdout.splitlines():
            parts = line.split("\t")
            if len(parts) != 3:
                continue
            w1, w2, sc_str = parts
            k1 = word_key(w1, ids)
            k2 = word_key(w2, ids)
            if k1 is None or k2 is None:
                continue
            sc = int(sc_str)
            if len(w1) >= 2 and len(w2) >= 2:
                total_len = len(w1) + len(w2)
                if total_len == 4:
                    pairs_len4.append((sc, k1, k2))
                elif total_len == 5:
                    pairs_len5.append((sc, k1, k2))
                else:
                    pairs_len6p.append((sc, k1, k2))
            else:
                char_word_pairs.append((sc, k1, k2))

    if not pairs_len4 and not pairs_len5 and not pairs_len6p and not char_word_pairs:
        return []

    # Length-stratified budget so raw .gram length bias never lets 6..8-char phrases evict 2+2 or 1-char <-> word collocations:
    # 48% 2+2 (4-char), 22% 2+3/3+2 (5-char), 8% 6..8-char, 22% 1-char <-> word.
    q4 = int(max_entries * 0.48)
    q5 = int(max_entries * 0.22)
    q6 = int(max_entries * 0.08)
    qc = max_entries - q4 - q5 - q6
    strata = [
        (pairs_len4, q4),
        (pairs_len5, q5),
        (pairs_len6p, q6),
        (char_word_pairs, qc),
    ]

    # Rank-based quantization into 4..31 independently per stratum so every length band keeps full dynamic range.
    dedup = {}
    for stratum, quota in strata:
        if not stratum or quota <= 0:
            continue
        stratum.sort(key=lambda item: item[0], reverse=True)
        selected = stratum[:quota]
        total = len(selected)
        for rank, (_, k1, k2) in enumerate(selected):
            ratio = 1.0 - (rank / max(total - 1, 1))
            bonus = max(4, min(31, round(4 + 27 * (ratio ** 1.35))))
            h58 = hash_word_pair_58(k1, k2)
            if bonus > dedup.get(h58, 0):
                dedup[h58] = bonus

    packed = [((h58 << 6) | (bonus & 0x3F)) for h58, bonus in dedup.items()]
    packed.sort()
    return packed


CURATED_ABBREVS = [
    # 2-key everyday staples
    ("你好", "n h", 130), ("收到", "s d", 130), ("微信", "w x", 130), ("没事", "m s", 128),
    ("好的", "h d", 130), ("可以", "k y", 130), ("谢谢", "x x", 130), ("没有", "m y", 128),
    ("知道", "z d", 128), ("明天", "m t", 126), ("今天", "j t", 126), ("什么", "s m", 128),
    ("怎么", "z m", 126), ("我们", "w m", 128), ("一起", "y q", 125), ("回家", "h j", 124),
    ("吃饭", "c f", 124), ("上班", "s b", 124), ("下班", "x b", 124), ("在吗", "z m", 124),
    ("晚安", "w a", 125), ("早安", "z a", 124), ("电话", "d h", 124), ("手机", "s j", 122),
    ("现在", "x z", 122), ("时间", "s j", 121), ("问题", "w t", 122), ("喜欢", "x h", 122),
    ("开心", "k x", 122), ("加油", "j y", 122), ("哈哈", "h h", 125), ("拜拜", "b b", 125),
    ("不行", "b x", 122), ("不用", "b y", 122), ("不是", "b s", 123), ("不能", "b n", 122),
    ("不要", "b y", 123), ("已经", "y j", 122), ("刚才", "g c", 121), ("马上", "m s", 124),
    ("等会", "d h", 120), ("东西", "d x", 121), ("地方", "d f", 120), ("朋友", "p y", 121),
    ("工作", "g z", 121), ("公司", "g s", 120), ("周末", "z m", 121), ("晚上", "w s", 122),
    ("早上", "z s", 121), ("中午", "z w", 121), ("下午", "x w", 121), ("昨天", "z t", 121),
    ("快递", "k d", 122), ("外卖", "w m", 123), ("奶茶", "n c", 122), ("咖啡", "k f", 122),
    ("电影", "d y", 121), ("睡觉", "s j", 123), ("起床", "q c", 121), ("天气", "t q", 121),
    ("银行", "y h", 121), ("音乐", "y y", 121), ("重要", "z y", 121), ("成长", "c z", 120),
    # 3-key everyday staples
    ("为什么", "w s m", 130), ("没关系", "m g x", 130), ("不客气", "b k q", 130),
    ("怎么办", "z m b", 130), ("什么事", "s m s", 128), ("差不多", "c b d", 128),
    ("对不起", "d b q", 130), ("没问题", "m w t", 130), ("不知道", "b z d", 130),
    ("有没有", "y m y", 128), ("要不要", "y b y", 128), ("行不行", "x b x", 126),
    ("好不好", "h b h", 126), ("在哪里", "z n l", 128), ("怎么样", "z m y", 128),
    ("太好了", "t h l", 128), ("等一下", "d y x", 128), ("打电话", "d d h", 126),
    ("发微信", "f w x", 126), ("看一下", "k y x", 126), ("帮我拿", "b w n", 122),
    ("支付宝", "z f b", 126), ("朋友圈", "p y q", 126), ("小程序", "x c x", 124),
    ("可以吗", "k y m", 128), ("在干嘛", "z g m", 128), ("一会儿", "y h e", 124),
    # 4-key everyday chat & idiom staples
    ("不好意思", "b h y s", 134), ("生日快乐", "s r k l", 134), ("新年快乐", "x n k l", 134),
    ("怎么回事", "z m h s", 132), ("没什么事", "m s m s", 132), ("好久不见", "h j b j", 132),
    ("一路顺风", "y l s f", 130), ("恭喜发财", "g x f c", 130), ("身体健康", "s t j k", 130),
    ("工作顺利", "g z s l", 130), ("万事如意", "w s r y", 130), ("早点休息", "z d x x", 130),
    ("马上就到", "m s j d", 130), ("稍等一下", "s d y x", 130), ("太不容易", "t b r y", 126),
    ("一模一样", "y m y y", 126), ("莫名其妙", "m m q m", 126), ("不可思议", "b k s y", 126),
    ("顺其自然", "s q z r", 126), ("实事求是", "s s q s", 126), ("随时联系", "s s l x", 128),
    ("保持联系", "b c l x", 128), ("注意安全", "z y a q", 128), ("注意身体", "z y s t", 128),
    ("谢谢老板", "x x l b", 128), ("收到谢谢", "s d x x", 128), ("心想事成", "x x s c", 128),
    ("周末愉快", "z m y k", 128), ("开心快乐", "k x k l", 126), ("平安喜乐", "p a x l", 126),
]


def build_exact_abbrevs(ids, best_count, best_pinyin, full=False):
    """Build sorted T9C5 pure-initial abbreviation table (2..4 keys) using exact dictionary pinyin."""
    by_key_word = {}
    for word, initials, prio in CURATED_ABBREVS:
        wkey = word_key(word, ids)
        dkey = encode_t9_digits(initials, min_len=2)
        if wkey is None or dkey is None or not (2 <= len(word) <= 4):
            continue
        by_key_word[(dkey, word)] = (prio, (wkey << 16) | (len(word) << 8) | (prio & 0xFF))

    for word, count in best_count.items():
        n = len(word)
        if not (2 <= n <= 4):
            continue
        tier = quantize_tier(count)
        if full:
            min_tier = 6 if n == 2 else (5 if n == 3 else 4)
        else:
            min_tier = 8 if n == 2 else (7 if n == 3 else 6)
        if tier < min_tier:
            continue
        pinyin = best_pinyin.get(word, "")
        syllables = pinyin.split()
        if len(syllables) != n:
            continue
        initials = "".join(s[0] for s in syllables if s)
        if len(initials) != n:
            continue
        dkey = encode_t9_digits(initials, min_len=2)
        wkey = word_key(word, ids)
        if dkey is None or wkey is None:
            continue
        prio = min(119, tier * 8 + (4 if n == 4 else 0))
        prev = by_key_word.get((dkey, word))
        if prev is None or prio > prev[0]:
            by_key_word[(dkey, word)] = (prio, (wkey << 16) | (n << 8) | (prio & 0xFF))

    items = [(dkey, prio, payload) for (dkey, _), (prio, payload) in by_key_word.items()]
    items.sort(key=lambda it: (it[0], -it[1], it[2]))
    capped = []
    prev_key = None
    run = 0
    max_per_key = 12 if full else 6
    for dkey, _, payload in items:
        if dkey == prev_key:
            run += 1
            if run > max_per_key:
                continue
        else:
            prev_key = dkey
            run = 1
        capped.append((dkey, payload))
    return capped


def encode_p26_initials(initials_str):
    """Pack 2..4 lowercase ASCII initials ('a'..'z' -> 0..25, 5 bits each) into UInt64: (len << 60) | packed."""
    vals = []
    for ch in initials_str.lower():
        if "a" <= ch <= "z":
            vals.append(ord(ch) - 97)
        elif ch in (" ", "'"):
            continue
        else:
            return None
    n = len(vals)
    if n < 2 or n > 4:
        return None
    packed = 0
    for v in vals:
        packed = (packed << 5) | v
    return (n << 60) | packed


def build_p26_native_abbrevs(ids, best_count, best_pinyin, full=False):
    """Build sorted T9C6 26-key collision-free initial-keyed word index (2..4 chars, 16 bytes/entry).
    Supports both pure-initial and arbitrary full+initial mixed matching using true per-char readings."""
    by_key_word = {}
    for word, initials, prio in CURATED_ABBREVS:
        wkey = word_key(word, ids)
        pkey = encode_p26_initials(initials)
        if wkey is None or pkey is None or not (2 <= len(word) <= 4):
            continue
        by_key_word[(pkey, word)] = (prio, (wkey << 16) | (len(word) << 8) | (prio & 0xFF))

    for word, count in best_count.items():
        n = len(word)
        if not (2 <= n <= 4):
            continue
        tier = quantize_tier(count)
        if full:
            min_tier = 3 if n == 2 else (3 if n == 3 else 3)
        else:
            min_tier = 4 if n == 2 else (3 if n == 3 else 3)
        if tier < min_tier:
            continue
        pinyin = best_pinyin.get(word, "")
        syllables = pinyin.split()
        if len(syllables) != n:
            continue
        initials = "".join(s[0] for s in syllables if s)
        if len(initials) != n:
            continue
        pkey = encode_p26_initials(initials)
        wkey = word_key(word, ids)
        if pkey is None or wkey is None:
            continue
        prio = min(119, tier * 8 + (4 if n == 4 else 0))
        prev = by_key_word.get((pkey, word))
        if prev is None or prio > prev[0]:
            by_key_word[(pkey, word)] = (prio, (wkey << 16) | (n << 8) | (prio & 0xFF))

    items = [(pkey, prio, payload) for (pkey, _), (prio, payload) in by_key_word.items()]
    items.sort(key=lambda it: (it[0], -it[1], it[2]))
    capped = []
    prev_key = None
    run = 0
    for pkey, _, payload in items:
        n = (pkey >> 60) & 0xF
        if full:
            max_per_key = 96 if n == 2 else (24 if n == 3 else 18)
        else:
            max_per_key = 64 if n == 2 else (20 if n == 3 else 16)
        if pkey == prev_key:
            run += 1
            if run > max_per_key:
                continue
        else:
            prev_key = pkey
            run = 1
        capped.append((pkey, payload))
    return capped


def write_t9c6(phrases, offsets, records, text_bytes, lattice, word_bigrams, abbrevs, p26_abbrevs, output_path=OUTPUT):
    output_path.parent.mkdir(parents=True, exist_ok=True)
    text_end = 32 + 8 * len(phrases) + 4097 * 4 + 4 * len(records) + len(text_bytes)
    pad = (-text_end) % 8
    with output_path.open("wb") as out:
        # 32-byte header (8-byte aligned): magic, phrases, records, text_len, lattice, word_bigrams, abbrevs, p26_abbrevs.
        out.write(struct.pack(
            "<4sIIIIIII",
            b"T9C6",
            len(phrases),
            len(records),
            len(text_bytes),
            len(lattice),
            len(word_bigrams),
            len(abbrevs),
            len(p26_abbrevs),
        ))
        out.write(struct.pack(f"<{len(phrases)}Q", *phrases))
        out.write(struct.pack("<4097I", *offsets))
        out.write(struct.pack(f"<{len(records)}I", *records))
        out.write(text_bytes)
        if pad:
            out.write(b"\x00" * pad)
        for digit_key, payload in lattice:
            out.write(struct.pack("<QQ", digit_key, payload))
        if word_bigrams:
            out.write(struct.pack(f"<{len(word_bigrams)}Q", *word_bigrams))
        for digit_key, payload in abbrevs:
            out.write(struct.pack("<QQ", digit_key, payload))
        for p26_key, payload in p26_abbrevs:
            out.write(struct.pack("<QQ", p26_key, payload))


def upgrade_existing(existing_path, full=False, output_path=OUTPUT):
    """Preserve Cassotis character LM tables from an existing Mandarin.t9 and rebuild T9C6 phrases + lattice + word bigrams + abbrevs + p26_abbrevs."""
    raw = existing_path.read_bytes()
    magic = raw[:4]
    if magic in (b"T9C1", b"T9C2"):
        _, phrase_count, record_count, text_len = struct.unpack_from("<4sIII", raw, 0)
        header_size = 16
    elif magic in (b"T9C3", b"T9C4"):
        _, phrase_count, record_count, text_len, _, _ = struct.unpack_from("<4sIIIII", raw, 0)
        header_size = 24
    elif magic in (b"T9C5", b"T9C6"):
        _, phrase_count, record_count, text_len, _, _, _, _ = struct.unpack_from("<4sIIIIIII", raw, 0)
        header_size = 32
    else:
        raise ValueError(f"Unsupported T9 file magic: {magic!r}")
    offsets_start = header_size + 8 * phrase_count
    records_start = offsets_start + 4097 * 4
    text_start = records_start + record_count * 4
    text_end = text_start + text_len
    if text_end > len(raw):
        raise ValueError("Corrupted T9 binary layout")

    offsets = struct.unpack_from("<4097I", raw, offsets_start)
    records = struct.unpack_from(f"<{record_count}I", raw, records_start)
    text_bytes = raw[text_start:text_end]

    ids = {}
    for line in text_bytes.decode("utf-8").splitlines():
        fields = line.split(" ")
        if len(fields) == 4:
            ids[fields[1]] = int(fields[0])

    phrases, lattice, best_count, best_pinyin = build_weighted_phrases_and_lattice(ids, full=full)
    word_bigrams = build_word_bigrams(ids, best_count, full=full)
    abbrevs = build_exact_abbrevs(ids, best_count, best_pinyin, full=full)
    p26_abbrevs = build_p26_native_abbrevs(ids, best_count, best_pinyin, full=full)
    write_t9c6(phrases, offsets, records, text_bytes, lattice, word_bigrams, abbrevs, p26_abbrevs, output_path=output_path)
    tag = "T9C6-FULL" if full else "T9C6"
    print(f"Upgraded to {tag}: {len(ids)} characters, {len(phrases)} weighted phrases, {len(lattice)} word-lattice edges, {len(word_bigrams)} word-bigrams, {len(abbrevs)} t9-abbrevs, {len(p26_abbrevs)} p26-abbrevs, {record_count} transitions, {output_path.stat().st_size} bytes -> {output_path}")


def compile_model(source):
    for name, digest in SOURCES.items():
        if sha256((source / name).read_bytes()).hexdigest() != digest:
            raise ValueError(f"Unexpected input file: {name}")
    lm = {word: value / 1000 for word, value in rows(source / "dict_char_lm_sc.txt") if len(word) <= 3}
    chat = {word: count for word, count in rows(source / "dict_conversation_frequency_sc.txt")
            if 2 <= len(word) <= 3}

    # 12-bit character IDs. 0 denotes no history, 1/2 are sentence boundaries.
    readings = defaultdict(dict)
    for char, pinyin, count in dictionary(RIME / "cn_dicts/8105.dict.yaml"):
        if char in lm and count:
            readings[char][pinyin] = count
    chars = sorted(readings, key=lambda char: (-lm[char], char))[:4093]
    ids = {char: i for i, char in enumerate([START, END] + chars, 1)}
    alphabet = []
    for char in chars:
        peak = max(readings[char].values())
        for pinyin, count in readings[char].items():
            prior = lm[char] + 0.45 * log(count / peak)
            alphabet.append(f"{ids[char]} {char} {pinyin} {round(SCALE * prior)}\n")

    phrases, lattice, best_count, best_pinyin = build_weighted_phrases_and_lattice(ids)
    word_bigrams = build_word_bigrams(ids, best_count)
    abbrevs = build_exact_abbrevs(ids, best_count, best_pinyin)
    p26_abbrevs = build_p26_native_abbrevs(ids, best_count, best_pinyin)

    # Store the gain over a shorter history. Unseen pairs have a -0.875
    # penalty, unseen triples add nothing. Quantize to eighths of a log unit.
    buckets = [[] for _ in range(4096)]
    for word in lm.keys() | chat.keys():
        if len(word) < 2 or not all(c in ids for c in word):
            continue
        prev, char = word[-2:]
        if len(word) == 2:
            first = 0
            if prev == START:
                delta = 0.50 * (lm[word] - 9 - lm[char])
            elif char == END:
                delta = 1.1 * (lm[word] + 3)
            else:
                delta = 0.87 * (lm.get(word, lm[char] - 1) - lm[char])
                delta += min(1.6, max(0, chat.get(word, 0) - 200) * 0.008)
        else:
            first = ids[word[0]]
            shorter = lm.get(word[1:], lm[char] - 1)
            delta = 0.77 * (lm.get(word, shorter) - shorter)
            delta += min(2.5, max(0, chat.get(word, 0) - 200) * 0.016)
            if abs(delta) < 0.25:
                continue
        weight = max(-128, min(127, round(SCALE * delta)))
        buckets[ids[prev]].append((first << 20) | (ids[char] << 8) | (weight & 255))

    offsets, records = [0], []
    for bucket in buckets:
        records.extend(sorted(bucket))
        offsets.append(len(records))
    text = "".join(alphabet).encode()
    write_t9c6(phrases, offsets, records, text, lattice, word_bigrams, abbrevs, p26_abbrevs)
    print(f"{len(chars)} characters, {len(phrases)} weighted phrases, {len(lattice)} word-lattice edges, {len(word_bigrams)} word-bigrams, {len(abbrevs)} t9-abbrevs, {len(p26_abbrevs)} p26-abbrevs, {len(records)} transitions, {OUTPUT.stat().st_size} bytes")


if __name__ == "__main__":
    args = sys.argv[1:]
    full_flag = "--full" in args
    args = [a for a in args if a != "--full"]
    output_path = OUTPUT
    if "--output" in args:
        idx = args.index("--output")
        output_path = Path(args[idx + 1])
        args = args[:idx] + args[idx + 2:]
    if len(args) >= 2 and args[0] == "--upgrade-from":
        upgrade_existing(Path(args[1]), full=full_flag, output_path=output_path)
    else:
        compile_model(Path(args[0]))
