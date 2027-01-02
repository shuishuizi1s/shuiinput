#!/usr/bin/env python3
"""
Builds a compact, zero-copy mmap'd `Shui::ExtLex/3` binary (`ModernExt.lex`)
serving as the unified uncapped primary lexicon for both 26-key Pinyin and 9-key T9
(~1.4M+ entries, 0 KB heap footprint via mmap + MADV_RANDOM):
  1. Full uncapped 2..6 char vocabulary from `base.dict.yaml` (wt >= 10) + `shuishui_pinyin.dict.yaml`
     (no longer skipping Mandarin.t9 entries or capping T9 digit keys at 18 words).
  2. All 2..6 char colloquial/polyphonic entries from `others.dict.yaml`.
  3. Uncapped denoised 2..6 char domain/modern words from `ext.dict.yaml` and `tencent.dict.yaml`,
     scored by real corpus frequency from `wanxiang-lts-zh-hans.gram`.
  4. 16-bit fine-grained frequency (`freq16`, 0..65535) stored per record and used as the
     primary intra-bucket sort key, replacing coarse 4-bit tiers for homophone ordering.

Binary Layout (`Shui::ExtLex/3`, little-endian):
  [0..16)   : magic "Shui::ExtLex/3\0\0"
  [16..20)  : uint32 p26IndexCount
  [20..24)  : uint32 t9IndexCount
  [24..28)  : uint32 p26BucketOffsetsOffset   (65537 * uint32)
  [28..32)  : uint32 p26EntriesOffset         (p26IndexCount * 8 bytes, 8-byte aligned)
  [32..36)  : uint32 t9BucketOffsetsOffset    (65537 * uint32)
  [36..40)  : uint32 t9EntriesOffset          (t9IndexCount * 8 bytes, 8-byte aligned)
  [40..44)  : uint32 recordsOffset            (records: [uint8 utf8Len][uint16 freq16 LE][utf8 bytes])
  [44..48)  : uint32 flags                    (bit 0: 1 = full primary lexicon covering base.dict.yaml)

Each 8-byte index entry (`uint64`):
  bits [63..32] : tag32 = (hash64 >> 16) & 0xFFFFFFFF  (bucket = hash64 >> 48 -> 48-bit hash)
  bits [31..4]  : recOff (byte offset relative to recordsOffset, up to 256 MB)
  bits [3..0]   : tier (1..15)
"""

import math
import mmap
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RIME_CN = ROOT / "Resources" / "RimeData" / "cn_dicts"
WANXIANG_GRAM = ROOT / "Resources" / "RimeData" / "wanxiang-lts-zh-hans.gram"
MANDARIN_T9 = ROOT / "Packages" / "ShuiShuiLogic" / "Sources" / "ShuiShuiLogic" / "Resources" / "Mandarin.t9"
OUTPUT = ROOT / "Packages" / "ShuiShuiLogic" / "Sources" / "ShuiShuiLogic" / "Resources" / "ModernExt.lex"

LETTER_TO_DIGIT = {
    "a": "2", "b": "2", "c": "2",
    "d": "3", "e": "3", "f": "3",
    "g": "4", "h": "4", "i": "4",
    "j": "5", "k": "5", "l": "5",
    "m": "6", "n": "6", "o": "6",
    "p": "7", "q": "7", "r": "7", "s": "7",
    "t": "8", "u": "8", "v": "8",
    "w": "9", "x": "9", "y": "9", "z": "9",
}

NUM_DATE_CHARS = set("一二三四五六七八九零〇十百千万亿年月号日点分秒第")
CONVERSATIONAL_NOISE_CHARS = set("的了吗呢呀啊吧我你他她它咱啥嘛咧咯")
CONVERSATIONAL_SUBSTRINGS = (
    "什么", "怎么", "为什么", "不是", "没有", "不要", "不能", "可以", "应该",
    "如果", "因为", "所以", "但是", "虽然", "就是", "还是", "或者", "已经",
    "非常", "特别", "真的", "觉得", "知道", "喜欢", "希望", "需要", "一定",
    "一直", "一起", "一下", "一点", "一个", "一些", "这种", "那种", "这个", "那个",
)


def splitmix64(x: int) -> int:
    x = (x + 0x9E3779B97F4A7C15) & 0xFFFFFFFFFFFFFFFF
    x = ((x ^ (x >> 30)) * 0xBF58476D1CE4E5B9) & 0xFFFFFFFFFFFFFFFF
    x = ((x ^ (x >> 27)) * 0x94D049BB133111EB) & 0xFFFFFFFFFFFFFFFF
    return (x ^ (x >> 31)) & 0xFFFFFFFFFFFFFFFF


def hash_ascii_key(s: str) -> int:
    h = 0x243F6A8885A308D3
    for b in s.encode("ascii"):
        h = splitmix64(h ^ b)
    return h


def to_t9_digits(py_compact: str) -> str:
    return "".join(LETTER_TO_DIGIT[c] for c in py_compact)


class WanxiangGramScorer:
    """Zero-copy mmap reader for Rime::Grammar/1.0 Double-Array Trie."""

    def __init__(self, path: Path):
        self._file = None
        self._mm = None
        self._da_size = 0
        if path.exists():
            self._file = path.open("rb")
            self._mm = mmap.mmap(self._file.fileno(), 0, access=mmap.ACCESS_READ)
            if self._mm[:14] == b"Rime::Grammar/":
                self._da_size = struct.unpack_from("<I", self._mm, 36)[0]
            else:
                self.close()

    def close(self):
        if self._mm is not None:
            self._mm.close()
            self._mm = None
        if self._file is not None:
            self._file.close()
            self._file = None

    def lookup(self, word: str):
        mm = self._mm
        if mm is None:
            return None
        da_size = self._da_size
        pos = 0
        unpack = struct.unpack_from
        for ch in word:
            u = ord(ch)
            hi = ((u >> 8) + 0x40) & 0xFF
            lo = u & 0xFF
            bs = (0xE1, hi) if lo == 0 else (hi, lo)
            for b in bs:
                unit = unpack("<I", mm, 44 + pos * 4)[0]
                shift = (unit & 512) >> 6
                nxt = (pos ^ ((unit >> 10) << shift)) ^ b
                if nxt < 0 or nxt >= da_size:
                    return None
                nu = unpack("<I", mm, 44 + nxt * 4)[0]
                if (nu & 0x800000FF) != b:
                    return None
                pos = nxt
        unit = unpack("<I", mm, 44 + pos * 4)[0]
        if not ((unit >> 8) & 1):
            return None
        shift = (unit & 512) >> 6
        leaf = pos ^ ((unit >> 10) << shift)
        if leaf < 0 or leaf >= da_size:
            return None
        return unpack("<I", mm, 44 + leaf * 4)[0] & 0x7FFFFFFF


def is_noise_phrase(word: str, strict_conversational: bool = False) -> bool:
    """Filters out numeric/date strings and conversational sentence fragments."""
    if all(c in NUM_DATE_CHARS for c in word):
        return True
    if sum(1 for c in word if c in NUM_DATE_CHARS) >= len(word) - 1 and len(word) >= 4:
        return True
    if strict_conversational:
        if any(c in CONVERSATIONAL_NOISE_CHARS for c in word):
            return True
        for sub in CONVERSATIONAL_SUBSTRINGS:
            if sub in word:
                return True
    return False


def load_mandarin_t9_info(path: Path):
    buf = path.read_bytes()
    magic = buf[:4]
    hb = 32 if magic in (b"T9C5", b"T9C6") else 24
    p_cnt, r_cnt, t_len = struct.unpack_from("<III", buf, 4)
    t_start = hb + p_cnt * 8 + 4097 * 4 + r_cnt * 4
    text = buf[t_start:t_start + t_len].decode("utf-8")

    char_to_id = {}
    char_best_py = {}
    for line in text.splitlines():
        parts = line.split(" ")
        if len(parts) != 4:
            continue
        cid = int(parts[0])
        ch = parts[1]
        py = parts[2]
        prior = int(parts[3])
        if ch not in char_to_id:
            char_to_id[ch] = cid
        if ch not in char_best_py or prior > char_best_py[ch][0]:
            char_best_py[ch] = (prior, py)

    weighted = magic != b"T9C1"
    existing_phrases = {}
    for i in range(p_cnt):
        raw = struct.unpack_from("<Q", buf, hb + i * 8)[0]
        key = (raw >> 4) if weighted else raw
        tier = (raw & 0xF) if weighted else 6
        existing_phrases[key] = tier

    return char_to_id, {c: py for c, (_, py) in char_best_py.items()}, existing_phrases


def pack_word_key(word: str, char_to_id: dict) -> int:
    k = 0
    for ch in word:
        cid = char_to_id.get(ch)
        if cid is None:
            return 0
        k = (k << 12) | cid
    return k


def load_8105_primary_pinyin(path: Path) -> dict:
    best = {}
    in_body = False
    for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        if not in_body:
            if line == "...":
                in_body = True
            continue
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        ch = parts[0].strip()
        py = parts[1].strip()
        wt = int(parts[2]) if len(parts) >= 3 and parts[2].strip().isdigit() else 1
        if len(ch) == 1 and "\u4e00" <= ch <= "\u9fff" and py.isalpha() and py.isascii():
            if ch not in best or wt > best[ch][0]:
                best[ch] = (wt, py)
    return {ch: py for ch, (_, py) in best.items()}


def quantize_t9_tier(wt: int) -> int:
    if wt <= 0:
        return 1
    return max(1, min(15, round(math.log2(max(wt, 1) / 200.0))))


def base_weight_to_tier(wt: int, is_oov: bool) -> int:
    if not is_oov and wt >= 1500:
        return quantize_t9_tier(wt)
    if wt >= 8000:
        t = int(round(4.5 + math.log10(wt) * 1.65))
        return max(9, min(14, t))
    if wt >= 1500:
        t = int(round(4.5 + math.log10(wt) * 1.55))
        return max(7, min(11, t))
    if wt >= 500:
        return 6
    if wt >= 100:
        return 5
    return 5 if is_oov else 4


def base_weight_to_freq16(wt: int) -> int:
    """Maps raw base.dict.yaml frequency to a smooth 16-bit log score (1000..65535)."""
    if wt <= 0:
        return 1000
    val = int(round(7500.0 * math.log10(wt + 1.0) + 1000.0))
    return max(1000, min(65535, val))


def ext_rank_to_freq16(rank_idx: int, total: int, high: int = 23000, low: int = 7000) -> int:
    """Maps corpus-ranked ext/tencent position to a fine-grained 16-bit frequency."""
    if total <= 1:
        return high
    ratio = min(1.0, max(0.0, rank_idx / float(total - 1)))
    # Steeper head, long tail
    return max(low, min(high, int(round(high - (high - low) * (ratio ** 0.65)))))


def quantile_tier(rank_idx: int, total: int, high_tier: int = 6, low_tier: int = 5) -> int:
    if total <= 0:
        return low_tier
    ratio = rank_idx / total
    if ratio < 0.15:
        return high_tier + 1
    if ratio < 0.50:
        return high_tier
    return low_tier


def build_index(entries, key_fn):
    """Returns (buckets[65537], packed_u64_list) sorted by (bucket, tag32 asc, freq16 desc, tier desc)."""
    buckets_items = [[] for _ in range(65536)]
    for key_str, rec_off, tier, freq16 in entries:
        h = hash_ascii_key(key_fn(key_str))
        b = h >> 48
        tag32 = (h >> 16) & 0xFFFFFFFF
        # Pack sort key: (tag32, -freq16, -tier, rec_off)
        buckets_items[b].append((tag32, -freq16, -tier, rec_off, tier))

    buckets = [0] * 65537
    packed = []
    for b in range(65536):
        items = buckets_items[b]
        if items:
            if len(items) > 1:
                items.sort()
            for tag32, _, _, rec_off, tier in items:
                packed.append((tag32 << 32) | ((rec_off & 0x0FFFFFFF) << 4) | (tier & 0xF))
        buckets[b + 1] = len(packed)
    return buckets, packed


def main():
    char_to_id, main_py, existing_phrases = load_mandarin_t9_info(MANDARIN_T9)
    py_8105 = load_8105_primary_pinyin(RIME_CN / "8105.dict.yaml")
    char_py_fallback = {**py_8105, **main_py}
    gram = WanxiangGramScorer(WANXIANG_GRAM)

    def in_t9_lattice(word: str) -> int:
        """Returns Mandarin.t9 phrase tier if word is in 2..4 char lattice (tier >= 3), else 0."""
        if not (2 <= len(word) <= 4):
            return 0
        wkey = pack_word_key(word, char_to_id)
        if wkey == 0:
            return 0
        t = existing_phrases.get(wkey, 0)
        return t if t >= 3 else 0

    # Final merged dictionary: (py_compact, word) -> (tier, freq16, syls_str)
    merged = {}

    def put_entry(py_compact: str, word: str, tier: int, freq16: int, syls_str: str):
        key = (py_compact, word)
        prev = merged.get(key)
        if prev is None or freq16 > prev[1] or (freq16 == prev[1] and tier > prev[0]):
            merged[key] = (tier, freq16, syls_str)

    # 1. base.dict.yaml: FULL uncapped explicit pinyin + real frequency (2..6 chars),
    # including all Mandarin.t9 words so 26-key & T9 share one uncapped primary lexicon.
    # Also accumulate per-character in-word weighted pinyin frequencies so tencent.dict.yaml
    # uses literary/compound primary readings (e.g. 血 -> xue, 率 -> lv, 模 -> mo) instead of
    # colloquial single-char priors (e.g. 血 -> xie).
    char_word_py_weights = {}  # ch -> {py: total_weight}
    base_oov_cnt = 0
    base_full_cnt = 0
    base_path = RIME_CN / "base.dict.yaml"
    if base_path.exists():
        in_body = False
        for line in base_path.read_text(encoding="utf-8", errors="ignore").splitlines():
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
            py_raw = parts[1].strip()
            wt = int(parts[2]) if len(parts) >= 3 and parts[2].strip().isdigit() else 10
            wlen = len(word)
            if not (2 <= wlen <= 6) or not all("\u4e00" <= c <= "\u9fff" for c in word):
                continue
            syls = py_raw.split()
            if len(syls) != wlen or not all(s.isalpha() and s.isascii() for s in syls):
                continue
            py_compact = "".join(syls)
            if not (3 <= len(py_compact) <= 28):
                continue

            if wt >= 10:
                for ch, syl in zip(word, syls):
                    m = char_word_py_weights.get(ch)
                    if m is None:
                        char_word_py_weights[ch] = {syl: wt}
                    else:
                        m[syl] = m.get(syl, 0) + wt

            has_oov = any(c not in char_to_id for c in word)
            if has_oov:
                if wt >= 5:
                    put_entry(
                        py_compact,
                        word,
                        base_weight_to_tier(wt, True),
                        base_weight_to_freq16(wt),
                        " ".join(syls),
                    )
                    base_oov_cnt += 1
            elif wt >= 10:
                put_entry(
                    py_compact,
                    word,
                    base_weight_to_tier(wt, False),
                    base_weight_to_freq16(wt),
                    " ".join(syls),
                )
                base_full_cnt += 1

    # 1b. shuishui_pinyin.dict.yaml: curated modern words (effective wt >= 12800).
    curated_cnt = 0
    curated_path = ROOT / "Resources" / "RimeData" / "shuishui_pinyin.dict.yaml"
    if curated_path.exists():
        in_body = False
        for line in curated_path.read_text(encoding="utf-8", errors="ignore").splitlines():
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
            py_raw = parts[1].strip()
            wt = int(parts[2]) if len(parts) >= 3 and parts[2].strip().isdigit() else 12800
            wlen = len(word)
            if not (2 <= wlen <= 6) or not all("\u4e00" <= c <= "\u9fff" for c in word):
                continue
            syls = py_raw.split()
            if len(syls) != wlen or not all(s.isalpha() and s.isascii() for s in syls):
                continue
            py_compact = "".join(syls)
            if not (3 <= len(py_compact) <= 28):
                continue
            eff_wt = max(wt, 12800)
            put_entry(
                py_compact,
                word,
                base_weight_to_tier(eff_wt, any(c not in char_to_id for c in word)),
                base_weight_to_freq16(eff_wt),
                " ".join(syls),
            )
            curated_cnt += 1

    # 2. others.dict.yaml (explicit pinyin, colloquial/polyphonic words)
    others_cnt = 0
    others_path = RIME_CN / "others.dict.yaml"
    if others_path.exists():
        in_body = False
        for line in others_path.read_text(encoding="utf-8", errors="ignore").splitlines():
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
            py_raw = parts[1].strip()
            wlen = len(word)
            if not (2 <= wlen <= 6) or not all("\u4e00" <= c <= "\u9fff" for c in word):
                continue
            syls = py_raw.split()
            if len(syls) != wlen or not all(s.isalpha() and s.isascii() for s in syls):
                continue
            py_compact = "".join(syls)
            if not (3 <= len(py_compact) <= 28):
                continue
            if (py_compact, word) not in merged:
                put_entry(py_compact, word, 6, 18500, " ".join(syls))
                others_cnt += 1

    # 3. ext.dict.yaml (explicit pinyin, 2..6 char domain/modern words scored by wanxiang.gram)
    ext_oov = []
    ext_by_len = {2: [], 3: [], 4: [], 5: [], 6: []}
    ext_path = RIME_CN / "ext.dict.yaml"
    if ext_path.exists():
        in_body = False
        for line in ext_path.read_text(encoding="utf-8", errors="ignore").splitlines():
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
            py_raw = parts[1].strip()
            wlen = len(word)
            if not (2 <= wlen <= 6) or not all("\u4e00" <= c <= "\u9fff" for c in word):
                continue
            syls = py_raw.split()
            if len(syls) != wlen or not all(s.isalpha() and s.isascii() for s in syls):
                continue
            py_compact = "".join(syls)
            if not (3 <= len(py_compact) <= 28):
                continue
            if (py_compact, word) in merged:
                continue
            if is_noise_phrase(word, strict_conversational=True):
                continue

            has_oov = any(c not in char_to_id for c in word)
            syls_str = " ".join(syls)
            if wlen == 6:
                ext_by_len[6].append((1 if has_oov else 0, py_compact, word, syls_str))
            else:
                gscore = gram.lookup(word)
                if has_oov:
                    ext_oov.append((gscore or 0, py_compact, word, syls_str))
                elif gscore is not None and wlen in ext_by_len:
                    ext_by_len[wlen].append((gscore, py_compact, word, syls_str))

    ext_oov.sort(key=lambda x: -x[0])
    ext_oov_cnt = 0
    for idx, (gscore, py_c, word, syls_str) in enumerate(ext_oov):
        tier = 6 if gscore > 0 else 5
        f16 = ext_rank_to_freq16(idx, len(ext_oov), high=20000, low=9000) if gscore > 0 else 8500
        put_entry(py_c, word, tier, f16, syls_str)
        ext_oov_cnt += 1

    ext_added = {}
    for wlen in (2, 3, 4, 5, 6):
        bucket = ext_by_len[wlen]
        bucket.sort(key=lambda x: -x[0])
        ext_added[wlen] = len(bucket)
        for idx, (_, py_c, word, syls_str) in enumerate(bucket):
            tier = 5 if wlen == 6 else quantile_tier(idx, len(bucket), high_tier=6, low_tier=5)
            f16 = 11000 if wlen == 6 else ext_rank_to_freq16(idx, len(bucket), high=21500, low=8500)
            put_entry(py_c, word, tier, f16, syls_str)

    # Overlay compound-weighted primary readings onto char_py_fallback before annotating tencent.dict.yaml.
    for ch, py_map in char_word_py_weights.items():
        best_syl = max(py_map.items(), key=lambda kv: kv[1])[0]
        char_py_fallback[ch] = best_syl

    # 4. tencent.dict.yaml (2..6 char modern/domain words, full uncapped denoised + wanxiang.gram)
    tc_oov = []
    tc_by_len = {2: [], 3: [], 4: [], 5: [], 6: []}
    tencent_path = RIME_CN / "tencent.dict.yaml"
    if tencent_path.exists():
        in_body = False
        for line in tencent_path.read_text(encoding="utf-8", errors="ignore").splitlines():
            if not in_body:
                if line == "...":
                    in_body = True
                continue
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            word = parts[0].strip()
            wlen = len(word)
            if not (2 <= wlen <= 6) or not all("\u4e00" <= c <= "\u9fff" for c in word):
                continue
            if is_noise_phrase(word, strict_conversational=True):
                continue

            syls = []
            ok = True
            for c in word:
                s = char_py_fallback.get(c)
                if not s:
                    ok = False
                    break
                syls.append(s)
            if not ok:
                continue
            py_compact = "".join(syls)
            if not (3 <= len(py_compact) <= 28):
                continue
            if (py_compact, word) in merged:
                continue

            syls_str = " ".join(syls)
            has_oov = any(c not in char_to_id for c in word)
            if wlen == 6:
                tc_by_len[6].append((1 if has_oov else 0, py_compact, word, syls_str))
            else:
                gscore = gram.lookup(word)
                if gscore is None:
                    continue
                if has_oov:
                    tc_oov.append((gscore, py_compact, word, syls_str))
                else:
                    tc_by_len[wlen].append((gscore, py_compact, word, syls_str))

    gram.close()

    tc_oov.sort(key=lambda x: -x[0])
    tc_oov_cnt = 0
    for idx, (_, py_c, word, syls_str) in enumerate(tc_oov):
        put_entry(
            py_c,
            word,
            quantile_tier(idx, len(tc_oov), high_tier=6, low_tier=5),
            ext_rank_to_freq16(idx, len(tc_oov), high=20500, low=8500),
            syls_str,
        )
        tc_oov_cnt += 1

    tc_added = {}
    for wlen in (2, 3, 4, 5, 6):
        bucket = tc_by_len[wlen]
        bucket.sort(key=lambda x: -x[0])
        tc_added[wlen] = len(bucket)
        for idx, (_, py_c, word, syls_str) in enumerate(bucket):
            tier = 5 if wlen == 6 else quantile_tier(idx, len(bucket), high_tier=6, low_tier=5)
            f16 = 10500 if wlen == 6 else ext_rank_to_freq16(idx, len(bucket), high=21000, low=8000)
            put_entry(py_c, word, tier, f16, syls_str)

    print(
        f"[ExtLex/3] base(oov={base_oov_cnt}, full={base_full_cnt}), curated={curated_cnt}, "
        f"others={others_cnt}, ext(oov={ext_oov_cnt}, by_len={ext_added}), "
        f"tencent(oov={tc_oov_cnt}, by_len={tc_added}), total={len(merged)}"
    )

    # Pack records: [uint8 utf8Len][uint16 freq16 LE][utf8 bytes]
    rec_buf = bytearray()
    meta_entries = []  # (py_compact, rec_off, tier, freq16)
    for (py_c, word), (tier, freq16, syls) in merged.items():
        rec_bytes = f"{word}\t{syls}".encode("utf-8")
        if len(rec_bytes) > 255:
            continue
        rec_off = len(rec_buf)
        if rec_off >= (1 << 28):
            raise RuntimeError("records buffer exceeded 256 MB 28-bit offset limit")
        rec_buf.append(len(rec_bytes))
        rec_buf.extend(struct.pack("<H", freq16))
        rec_buf.extend(rec_bytes)
        meta_entries.append((py_c, rec_off, tier, freq16))

    p26_buckets, p26_entries = build_index(meta_entries, lambda k: k)
    t9_buckets, t9_entries = build_index(meta_entries, to_t9_digits)

    header_size = 48
    p26_buckets_off = header_size
    p26_entries_off = p26_buckets_off + 65537 * 4
    p26_entries_off = (p26_entries_off + 7) & ~7
    t9_buckets_off = p26_entries_off + len(p26_entries) * 8
    t9_entries_off = t9_buckets_off + 65537 * 4
    t9_entries_off = (t9_entries_off + 7) & ~7
    records_off = t9_entries_off + len(t9_entries) * 8

    out = bytearray(records_off)
    out[0:16] = b"Shui::ExtLex/3\x00\x00"
    flags = 1  # bit 0: full primary lexicon (uncapped base + ext + tencent + others)
    struct.pack_into(
        "<IIIIIIII",
        out,
        16,
        len(p26_entries),
        len(t9_entries),
        p26_buckets_off,
        p26_entries_off,
        t9_buckets_off,
        t9_entries_off,
        records_off,
        flags,
    )
    struct.pack_into("<65537I", out, p26_buckets_off, *p26_buckets)
    struct.pack_into(f"<{len(p26_entries)}Q", out, p26_entries_off, *p26_entries)
    struct.pack_into("<65537I", out, t9_buckets_off, *t9_buckets)
    struct.pack_into(f"<{len(t9_entries)}Q", out, t9_entries_off, *t9_entries)

    out.extend(rec_buf)
    OUTPUT.write_bytes(out)
    mb = len(out) / (1024.0 * 1024.0)
    print(f"[ExtLex] Wrote {len(meta_entries)} entries ({mb:.2f} MB) -> {OUTPUT}")

    # Sanity check domain, legal & modern vocabulary
    sanity_targets = [
        "花呗", "借呗", "妊娠", "祛疤", "大肚腩", "懂球帝",
        "多模态", "大模型", "容器化", "注意力机制", "欠拟合", "智能合约", "零知识证明",
        "量化交易", "迁移学习", "高血压", "血小板", "血清素", "阿尔茨海默", "过敏性鼻炎",
        "腰椎间盘突出", "靶向治疗", "免疫疗法", "核酸检测", "市净率", "量化宽松", "私募股权",
        "熔断机制", "逆回购", "收益率曲线", "光刻机", "碳中和", "固态电池", "同分异构体",
        "情绪价值", "智商税",
        "认罪认罚", "认罪认罚从宽", "量刑建议", "除斥期间", "表见代理", "定金罚则",
        "离婚冷静期", "合规审查", "限制高消费", "过失致人死亡",
    ]
    hit_cnt = 0
    missed = []
    for target in sanity_targets:
        hits = [(k[0], v[0]) for k, v in merged.items() if k[1] == target]
        if hits:
            hit_cnt += 1
        else:
            missed.append(target)
    print(f"  sanity check: {hit_cnt}/{len(sanity_targets)} hit, missed={missed}")


if __name__ == "__main__":
    main()
