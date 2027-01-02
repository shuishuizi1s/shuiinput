// Builds a compact, zero-copy mmap'd `Shui::GramLite/1` binary (~16 MB) from
// `Resources/RimeData/wanxiang-lts-zh-hans.gram` (366 MB Rime::Grammar/1.0 Double-Array Trie),
// filtering strictly to real word-level collocations using `Mandarin.t9`'s dictionary phrases
// so high-value semantic collocations (e.g. 价格实惠, 行业会议, 拿快递, 安静省电) are preserved
// instead of being crowded out by cross-word function fragments.
//
// Format (`Shui::GramLite/1`, little-endian):
//   [0..16)   : ASCII magic "Shui::GramLite/1"
//   [16..20)  : uint32 entryCount
//   [20..24)  : uint32 reserved (0)
//   [24..24 + 65537*4) : uint32 bucketOffsets[65537]
//   [...end)  : uint64 entries[entryCount], sorted ascending by tag48 within each bucket:
//               (tag48 << 16) | quantVal16, where quantVal16 = min(65535, rawVal >> 2)
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <iostream>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <unordered_set>
#include <vector>

static inline uint32_t has_leaf(uint32_t u) { return (u >> 8) & 1U; }
static inline uint32_t value_of(uint32_t u) { return u & 0x7FFFFFFFU; }
static inline uint32_t label_of(uint32_t u) { return u & 0x800000FFU; }
static inline uint32_t offset_of(uint32_t u) { return (u >> 10) << ((u & (1U << 9)) >> 6); }

static inline uint64_t splitmix64(uint64_t x) {
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

static inline uint64_t hash_scalars(const std::vector<uint32_t>& scalars) {
    uint64_t h = 0x243F6A8885A308D3ULL;
    for (uint32_t u : scalars) {
        h = splitmix64(h ^ static_cast<uint64_t>(u));
    }
    return h;
}

static bool decode_gram_scalars(const std::string& enc, std::vector<uint32_t>& out, bool& has_dollar) {
    out.clear();
    has_dollar = false;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(enc.data());
    const unsigned char* end = p + enc.size();
    while (p < end) {
        uint32_t u = 0;
        unsigned char c = *p++;
        if (c < 0x80) {
            if (c == '$' && p == end) {
                has_dollar = true;
                out.push_back(0x24U);
                return !out.empty();
            }
            return false;
        } else if ((c & 0xF0) == 0xE0) {
            int n = c & 0x0F;
            if (n == 1 && p < end) {
                unsigned char b = *p++;
                if (b >= 0x80 && b < 0xE0) {
                    u = uint32_t(b - 0x40) << 8;
                } else {
                    return false;
                }
            } else {
                return false;
            }
        } else {
            if (p >= end) return false;
            unsigned char lo = *p++;
            u = (uint32_t(c - 0x40) << 8) | lo;
        }
        if (u < 0x4E00 || u > 0x9FFF) return false;
        out.push_back(u);
    }
    return !out.empty();
}

struct T9Lexicon {
    std::unordered_map<uint32_t, uint16_t> unicode_to_id;
    std::unordered_set<uint64_t> phrases; // packed 12-bit char IDs (2..4 chars)
};

static inline uint64_t pack_ids(const uint16_t* ids, size_t start, size_t len) {
    uint64_t k = 0;
    for (size_t i = 0; i < len; ++i) {
        k = (k << 12) | uint64_t(ids[start + i]);
    }
    return k;
}

static T9Lexicon load_t9_lexicon(const std::string& t9_path) {
    T9Lexicon lex;
    std::ifstream ifs(t9_path, std::ios::binary);
    if (!ifs) return lex;
    std::vector<char> buf((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
    if (buf.size() < 32) return lex;
    auto rd32 = [&](size_t off) -> uint32_t {
        uint32_t v = 0;
        std::memcpy(&v, buf.data() + off, 4);
        return v;
    };
    auto rd64 = [&](size_t off) -> uint64_t {
        uint64_t v = 0;
        std::memcpy(&v, buf.data() + off, 8);
        return v;
    };
    size_t header_bytes = 16;
    bool weighted = true;
    if (std::memcmp(buf.data(), "T9C5", 4) == 0 || std::memcmp(buf.data(), "T9C6", 4) == 0) {
        header_bytes = 32;
    } else if (std::memcmp(buf.data(), "T9C3", 4) == 0 || std::memcmp(buf.data(), "T9C4", 4) == 0) {
        header_bytes = 24;
    } else if (std::memcmp(buf.data(), "T9C1", 4) == 0) {
        weighted = false;
    }
    uint32_t phrase_count = rd32(4);
    uint32_t record_count = rd32(8);
    uint32_t text_len = rd32(12);
    size_t text_start = header_bytes + size_t(phrase_count) * 8 + 4097 * 4 + size_t(record_count) * 4;
    if (text_start + text_len > buf.size()) return lex;

    lex.phrases.reserve(phrase_count * 2);
    for (uint32_t i = 0; i < phrase_count; ++i) {
        uint64_t raw = rd64(header_bytes + size_t(i) * 8);
        uint64_t key = weighted ? (raw >> 4) : raw;
        uint8_t tier = weighted ? uint8_t(raw & 0xF) : 6;
        if (tier >= 3) {
            lex.phrases.insert(key);
        }
    }

    const unsigned char* p = reinterpret_cast<const unsigned char*>(buf.data() + text_start);
    const unsigned char* end = p + text_len;
    while (p < end) {
        uint32_t cid = 0;
        while (p < end && *p >= '0' && *p <= '9') {
            cid = cid * 10 + (*p - '0');
            ++p;
        }
        if (p >= end || *p != ' ') {
            while (p < end && *p != '\n') ++p;
            if (p < end) ++p;
            continue;
        }
        ++p;
        if (p + 2 < end && (*p & 0xF0) == 0xE0) {
            uint32_t u = ((*p & 0x0F) << 12) | ((p[1] & 0x3F) << 6) | (p[2] & 0x3F);
            if (u >= 0x4E00 && u <= 0x9FFF && cid >= 3 && cid < 4096) {
                lex.unicode_to_id[u] = uint16_t(cid);
            }
        }
        while (p < end && *p != '\n') ++p;
        if (p < end) ++p;
    }
    return lex;
}

static inline bool is_word_collocation(const T9Lexicon& lex, const uint16_t* ids, size_t len) {
    if (len <= 2) return true;
    auto has = [&](size_t s, size_t l) -> bool {
        return lex.phrases.find(pack_ids(ids, s, l)) != lex.phrases.end();
    };
    if (len == 3) {
        // 3-char word, or 1+2, or 2+1
        return has(0, 3) || has(1, 2) || has(0, 2);
    }
    if (len == 4) {
        // 4-char word, or 2+2, or 1+3, or 3+1
        return has(0, 4) || (has(0, 2) && has(2, 2)) || has(1, 3) || has(0, 3);
    }
    if (len == 5) {
        // 2+3, 3+2, 1+4, 4+1
        return (has(0, 2) && has(2, 3)) || (has(0, 3) && has(3, 2)) || has(1, 4) || has(0, 4);
    }
    return false;
}

struct GramEntry {
    uint64_t hash;
    uint32_t val;
};

int main(int argc, char** argv) {
    if (argc < 4) {
        std::cerr << "Usage: " << argv[0] << " <input.gram> <Mandarin.t9> <output.gram> [scale_pct=100]\n";
        return 1;
    }
    std::string gram_path = argv[1];
    std::string t9_path = argv[2];
    std::string out_path = argv[3];
    int scale_pct = (argc >= 5) ? std::max(10, std::atoi(argv[4])) : 100;

    auto lex = load_t9_lexicon(t9_path);
    std::cerr << "[GramLite] Loaded " << lex.unicode_to_id.size() << " chars, "
              << lex.phrases.size() << " phrases from " << t9_path << "\n";

    int fd = open(gram_path.c_str(), O_RDONLY);
    if (fd < 0) {
        std::cerr << "Failed to open " << gram_path << "\n";
        return 1;
    }
    struct stat st{};
    if (fstat(fd, &st) != 0 || st.st_size < 44) {
        close(fd);
        return 1;
    }
    size_t size = size_t(st.st_size);
    const char* mapped = static_cast<const char*>(mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0));
    if (mapped == MAP_FAILED) {
        close(fd);
        return 1;
    }
    uint32_t da_size = 0;
    std::memcpy(&da_size, mapped + 36, 4);
    const uint32_t* da = reinterpret_cast<const uint32_t*>(mapped + 44);
    std::cerr << "[GramLite] Scanning " << da_size << " DA units with word-level collocation filter...\n";

    std::vector<GramEntry> pools[6];
    for (int i = 1; i <= 5; ++i) pools[i].reserve(1200000);

    struct Frame {
        uint32_t pos;
        uint32_t next_b;
    };
    std::vector<Frame> stack;
    stack.reserve(64);
    stack.push_back({0, 1});
    std::string prefix;
    prefix.reserve(32);
    std::vector<uint32_t> scalars;
    scalars.reserve(8);
    uint16_t ids[6];

    while (!stack.empty()) {
        Frame& fr = stack.back();
        uint32_t pos = fr.pos;
        uint32_t unit = da[pos];
        uint32_t off = offset_of(unit);
        if (fr.next_b == 1) {
            if (has_leaf(unit) && !prefix.empty()) {
                uint32_t leaf = pos ^ off;
                if (leaf < da_size) {
                    uint32_t val = value_of(da[leaf]);
                    bool has_dollar = false;
                    if (decode_gram_scalars(prefix, scalars, has_dollar)) {
                        size_t cjk_len = has_dollar ? (scalars.size() - 1) : scalars.size();
                        if (cjk_len >= 1 && cjk_len <= 5) {
                            bool all_ok = true;
                            for (size_t i = 0; i < cjk_len; ++i) {
                                auto it = lex.unicode_to_id.find(scalars[i]);
                                if (it == lex.unicode_to_id.end()) {
                                    all_ok = false;
                                    break;
                                }
                                ids[i] = it->second;
                            }
                            if (all_ok && is_word_collocation(lex, ids, cjk_len)) {
                                pools[cjk_len].push_back({hash_scalars(scalars), val});
                            }
                        }
                    }
                }
            }
        }
        bool pushed = false;
        if (prefix.size() < 11) {
            uint32_t base = pos ^ off;
            while (fr.next_b <= 255) {
                uint32_t b = fr.next_b++;
                uint32_t nxt = base ^ b;
                if (nxt < da_size && label_of(da[nxt]) == b) {
                    prefix.push_back(static_cast<char>(b));
                    stack.push_back({nxt, 1});
                    pushed = true;
                    break;
                }
            }
        }
        if (!pushed) {
            stack.pop_back();
            if (!prefix.empty()) prefix.pop_back();
        }
    }

    munmap(const_cast<char*>(mapped), size);
    close(fd);

    // Stratified quotas (~2.05M pure word-level collocations at scale_pct=100 = ~16 MB):
    size_t quotas[6] = {
        0,
        20000,
        size_t(160000ULL * scale_pct / 100),
        size_t(750000ULL * scale_pct / 100),
        size_t(1000000ULL * scale_pct / 100),
        size_t(320000ULL * scale_pct / 100),
    };

    std::vector<GramEntry> selected;
    selected.reserve(2100000);
    for (int len = 1; len <= 5; ++len) {
        auto& pool = pools[len];
        size_t total = pool.size();
        size_t keep = std::min(total, quotas[len]);
        if (keep < total) {
            std::nth_element(pool.begin(), pool.begin() + keep, pool.end(),
                             [](const GramEntry& a, const GramEntry& b) { return a.val > b.val; });
            pool.resize(keep);
        }
        std::cerr << "[GramLite] len=" << len << ": word-filtered=" << total << " -> kept=" << pool.size() << "\n";
        selected.insert(selected.end(), pool.begin(), pool.end());
        pool.clear();
        pool.shrink_to_fit();
    }

    std::sort(selected.begin(), selected.end(), [](const GramEntry& a, const GramEntry& b) {
        if (a.hash != b.hash) return a.hash < b.hash;
        return a.val > b.val;
    });
    size_t write_idx = 0;
    for (size_t i = 0; i < selected.size(); ++i) {
        if (write_idx > 0 && selected[write_idx - 1].hash == selected[i].hash) continue;
        selected[write_idx++] = selected[i];
    }
    selected.resize(write_idx);

    std::vector<uint32_t> buckets(65537, 0);
    for (const auto& e : selected) {
        uint32_t b = static_cast<uint32_t>(e.hash >> 48);
        buckets[b + 1]++;
    }
    for (size_t b = 1; b <= 65536; ++b) {
        buckets[b] += buckets[b - 1];
    }

    std::vector<uint64_t> packed;
    packed.reserve(selected.size());
    for (const auto& e : selected) {
        uint64_t tag48 = e.hash & 0x0000FFFFFFFFFFFFULL;
        uint64_t qval = std::min<uint64_t>(65535ULL, static_cast<uint64_t>(e.val >> 2));
        packed.push_back((tag48 << 16) | qval);
    }

    std::ofstream ofs(out_path, std::ios::binary);
    if (!ofs) {
        std::cerr << "Failed to open output " << out_path << "\n";
        return 1;
    }
    const char magic[16] = {'S','h','u','i',':',':','G','r','a','m','L','i','t','e','/','1'};
    uint32_t count = static_cast<uint32_t>(packed.size());
    uint32_t reserved = 0;
    ofs.write(magic, 16);
    ofs.write(reinterpret_cast<const char*>(&count), 4);
    ofs.write(reinterpret_cast<const char*>(&reserved), 4);
    ofs.write(reinterpret_cast<const char*>(buckets.data()), buckets.size() * 4);
    ofs.write(reinterpret_cast<const char*>(packed.data()), packed.size() * 8);
    ofs.close();

    double mb = (24.0 + buckets.size() * 4.0 + packed.size() * 8.0) / (1024.0 * 1024.0);
    std::cerr << "[GramLite] Wrote " << count << " word-level entries (" << mb << " MB) -> " << out_path << "\n";
    return 0;
}
