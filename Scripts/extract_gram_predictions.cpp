// Extracts real-corpus Chinese next-word transitions from Rime Octagram (.gram)
// double-array tries (Rime::Grammar/1.0) for offline post-selection prediction.
#include <algorithm>
#include <cmath>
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
static inline uint32_t value_of(uint32_t u) { return u & ((1U << 31) - 1U); }
static inline uint32_t label_of(uint32_t u) { return u & ((1U << 31) | 0xFFU); }
static inline uint32_t offset_of(uint32_t u) { return (u >> 10) << ((u & (1U << 9)) >> 6); }

static std::string gram_encode(const std::string& utf8) {
    std::string out;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(utf8.data());
    const unsigned char* end = p + utf8.size();
    while (p < end) {
        uint32_t u = 0;
        if (*p < 0x80) {
            u = *p++;
        } else if ((*p & 0xE0) == 0xC0 && p + 1 < end) {
            u = ((*p & 0x1F) << 6) | (p[1] & 0x3F);
            p += 2;
        } else if ((*p & 0xF0) == 0xE0 && p + 2 < end) {
            u = ((*p & 0x0F) << 12) | ((p[1] & 0x3F) << 6) | (p[2] & 0x3F);
            p += 3;
        } else if ((*p & 0xF8) == 0xF0 && p + 3 < end) {
            u = ((*p & 0x07) << 18) | ((p[1] & 0x3F) << 12) | ((p[2] & 0x3F) << 6) | (p[3] & 0x3F);
            p += 4;
        } else {
            ++p;
            continue;
        }

        if (u < 0x80) {
            out.push_back(u == 0 ? char(0xE0) : char(u));
        } else if (u >= 0x4000 && u < 0xA000) {
            if ((u & 0xFF) == 0) {
                out.push_back(char(0xE1));
                out.push_back(char((u >> 8) + 0x40));
            } else {
                out.push_back(char((u >> 8) + 0x40));
                out.push_back(char(u & 0xFF));
            }
        } else {
            int bits = 32;
            uint32_t tmp = u;
            while (bits > 0 && (tmp & 0xFE000000U) == 0) {
                bits -= 7;
                tmp <<= 7;
            }
            int n = (bits + 6) / 7;
            out.push_back(char(0xE0 | n));
            while (n > 0) {
                --n;
                out.push_back(char(((tmp >> 25) & 0x7F) | 0x80));
                tmp <<= 7;
            }
        }
    }
    return out;
}

static bool gram_decode_cjk(const std::string& enc, std::string& utf8_out, int& char_count) {
    utf8_out.clear();
    char_count = 0;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(enc.data());
    const unsigned char* end = p + enc.size();
    while (p < end) {
        uint32_t u = 0;
        unsigned char c = *p++;
        if (c < 0x80) {
            return false;
        } else if ((c & 0xF0) == 0xE0) {
            int n = c & 0x0F;
            if (n == 1) {
                if (p >= end) return false;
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
        utf8_out.push_back(char(0xE0 | (u >> 12)));
        utf8_out.push_back(char(0x80 | ((u >> 6) & 0x3F)));
        utf8_out.push_back(char(0x80 | (u & 0x3F)));
        ++char_count;
    }
    return char_count > 0;
}

struct Hit {
    std::string word;
    double score;
    int chars;
};

static void dfs_suffix(const uint32_t* arr, size_t da_size, size_t pos,
                       std::string& buf, int max_bytes,
                       const std::unordered_map<std::string, int>& vocab,
                       int min_word_weight,
                       std::vector<Hit>& hits) {
    uint32_t unit = arr[pos];
    size_t base = pos ^ offset_of(unit);
    if (has_leaf(unit) && !buf.empty()) {
        std::string decoded;
        int chars = 0;
        if (gram_decode_cjk(buf, decoded, chars)) {
            auto it = vocab.find(decoded);
            if (it != vocab.end() && (chars == 1 || it->second >= min_word_weight)) {
                hits.push_back({decoded, double(value_of(arr[base])), chars});
            }
        }
    }
    if ((int)buf.size() >= max_bytes) return;
    for (int b = 1; b < 256; ++b) {
        size_t next = base ^ (size_t)b;
        if (next < da_size && label_of(arr[next]) == (uint32_t)b) {
            buf.push_back(char(b));
            dfs_suffix(arr, da_size, next, buf, max_bytes, vocab, min_word_weight, hits);
            buf.pop_back();
        }
    }
}

struct GramFile {
    int fd = -1;
    size_t size = 0;
    const char* data = nullptr;
    uint32_t da_size = 0;
    const uint32_t* arr = nullptr;

    ~GramFile() {
        if (data && data != MAP_FAILED) munmap(const_cast<char*>(data), size);
        if (fd >= 0) close(fd);
    }

    bool open_file(const char* path) {
        if (!path || !path[0]) return false;
        fd = open(path, O_RDONLY);
        if (fd < 0) return false;
        struct stat st;
        if (fstat(fd, &st) != 0 || st.st_size < 44) return false;
        size = size_t(st.st_size);
        data = static_cast<const char*>(mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0));
        if (data == MAP_FAILED) return false;
        if (std::memcmp(data, "Rime::Grammar/", 14) != 0) return false;
        da_size = *reinterpret_cast<const uint32_t*>(data + 36);
        arr = reinterpret_cast<const uint32_t*>(data + 44);
        return size >= 44 + size_t(da_size) * 4;
    }

    bool lookup_prefix(const std::string& prefix, size_t& out_pos) const {
        std::string enc = gram_encode(prefix);
        size_t pos = 0;
        for (unsigned char b : enc) {
            size_t next = (pos ^ offset_of(arr[pos])) ^ b;
            if (next >= da_size || label_of(arr[next]) != b) return false;
            pos = next;
        }
        out_pos = pos;
        return true;
    }
};

static bool starts_with(const std::string& s, const std::string& p) {
    return s.size() > p.size() && s.compare(0, p.size(), p) == 0;
}

int main(int argc, char** argv) {
    if (argc < 5) {
        std::cerr << "Usage: extract_gram_predictions <bgw.gram> <wanxiang.gram|-> <vocab.tsv> <prefixes.txt>\n";
        return 1;
    }
    GramFile bgw, wanxiang;
    if (!bgw.open_file(argv[1])) {
        std::cerr << "Failed to open primary gram: " << argv[1] << "\n";
        return 1;
    }
    bool has_wx = std::strcmp(argv[2], "-") != 0 && wanxiang.open_file(argv[2]);

    std::unordered_map<std::string, int> vocab;
    vocab.reserve(120000);
    {
        std::ifstream vf(argv[3]);
        std::string line;
        while (std::getline(vf, line)) {
            auto tab = line.find('\t');
            if (tab == std::string::npos) continue;
            std::string w = line.substr(0, tab);
            int wt = std::atoi(line.c_str() + tab + 1);
            auto& cur = vocab[w];
            if (wt > cur) cur = wt;
        }
    }

    // Weak single-char particles/conjunctions that crowd out meaningful continuations.
    const std::unordered_set<std::string> weak_single = {
        "的", "了", "和", "与", "及", "之", "而", "但", "并", "或",
        "以", "从", "于", "其", "将", "被", "把", "等", "也", "都",
        "就", "在", "是", "为", "对", "向", "由", "到", "着", "过"
    };

    std::ifstream pf(argv[4]);
    std::string prefix;
    size_t bgw_hits = 0, wx_hits = 0;

    while (std::getline(pf, prefix)) {
        if (prefix.empty()) continue;
        std::vector<Hit> hits;
        size_t pos = 0;
        bool from_bgw = false;

        if (bgw.lookup_prefix(prefix, pos)) {
            std::string buf;
            dfs_suffix(bgw.arr, bgw.da_size, pos, buf, 8, vocab, 80, hits);
            if (!hits.empty()) {
                from_bgw = true;
                ++bgw_hits;
            }
        }
        if (hits.size() < 4 && has_wx && wanxiang.lookup_prefix(prefix, pos)) {
            std::vector<Hit> wx;
            std::string buf;
            // Higher vocab threshold for char-level wanxiang to reject noisy cross-boundary fragments.
            dfs_suffix(wanxiang.arr, wanxiang.da_size, pos, buf, 8, vocab, 1500, wx);
            if (!wx.empty()) {
                ++wx_hits;
                std::unordered_set<std::string> seen;
                for (const auto& h : hits) seen.insert(h.word);
                for (auto& h : wx) {
                    if (seen.count(h.word)) continue;
                    // Normalize wanxiang length bias and incorporate word prior.
                    double norm = h.score - (h.chars - 1) * 42000.0;
                    int wt = vocab[h.word];
                    double prior = std::log(double(std::max(wt, 1))) * 2500.0;
                    hits.push_back({h.word, norm * 0.45 + prior, h.chars});
                }
            }
        }
        if (hits.empty()) continue;

        for (auto& h : hits) {
            if (h.chars == 1 && weak_single.count(h.word)) {
                h.score -= 26000.0;
            } else if (h.chars >= 2 && from_bgw) {
                h.score += 7000.0;
            }
        }
        std::sort(hits.begin(), hits.end(), [](const Hit& a, const Hit& b) {
            return a.score > b.score;
        });

        std::vector<std::string> chosen;
        chosen.reserve(8);
        std::unordered_set<std::string> emitted;
        for (const auto& h : hits) {
            if (h.word == prefix) continue;
            if (!emitted.insert(h.word).second) continue;
            // Avoid cluttering slots with near-duplicate extensions (e.g. "自己" + "自己是").
            bool redundant = false;
            for (const auto& prev : chosen) {
                if (prev.size() >= 6 && starts_with(h.word, prev)) {
                    redundant = true;
                    break;
                }
            }
            if (redundant) continue;
            chosen.push_back(h.word);
            if (chosen.size() >= 8) break;
        }
        if (chosen.empty()) continue;

        std::cout << prefix;
        for (const auto& w : chosen) {
            std::cout << '\t' << w;
        }
        std::cout << '\n';
    }
    std::cerr << "Extracted gram predictions: bgw=" << bgw_hits << " wanxiang_fallback=" << wx_hits << "\n";
    return 0;
}
