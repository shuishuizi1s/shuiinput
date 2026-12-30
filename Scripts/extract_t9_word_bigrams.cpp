// Extracts high-confidence Chinese word-to-word (2..4 char -> 2..4 char) bigrams
// from Rime Octagram (.gram) double-array tries for Mandarin.t9 (T9C4).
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
        utf8_out.push_back(char(0xE0 | (u >> 12)));
        utf8_out.push_back(char(0x80 | ((u >> 6) & 0x3F)));
        utf8_out.push_back(char(0x80 | (u & 0x3F)));
        ++char_count;
    }
    return char_count > 0;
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

struct Hit {
    std::string word;
    uint32_t val;
    int chars;
};

static void dfs_suffix(const uint32_t* arr, size_t da_size, size_t pos,
                       std::string& buf, int max_bytes, int min_chars,
                       const std::unordered_map<std::string, int>& vocab,
                       std::vector<Hit>& hits) {
    uint32_t unit = arr[pos];
    size_t base = pos ^ offset_of(unit);
    if (has_leaf(unit) && buf.size() >= (size_t)(min_chars * 2)) {
        std::string decoded;
        int chars = 0;
        if (gram_decode_cjk(buf, decoded, chars) && chars >= min_chars && chars <= 4) {
            auto it = vocab.find(decoded);
            if (it != vocab.end()) {
                hits.push_back({decoded, value_of(arr[base]), chars});
            }
        }
    }
    if ((int)buf.size() >= max_bytes) return;
    for (int b = 1; b < 256; ++b) {
        size_t next = base ^ (size_t)b;
        if (next < da_size && label_of(arr[next]) == (uint32_t)b) {
            buf.push_back(char(b));
            dfs_suffix(arr, da_size, next, buf, max_bytes, min_chars, vocab, hits);
            buf.pop_back();
        }
    }
}

static int utf8_char_count(const std::string& s) {
    int count = 0;
    for (unsigned char c : s) {
        if ((c & 0xC0) != 0x80) ++count;
    }
    return count;
}

int main(int argc, char** argv) {
    if (argc < 4) {
        std::cerr << "Usage: extract_t9_word_bigrams <bgw.gram> <wanxiang.gram|-> <vocab.tsv>\n";
        return 1;
    }
    GramFile bgw, wx;
    bool has_bgw = std::strcmp(argv[1], "-") != 0 && bgw.open_file(argv[1]);
    bool has_wx = std::strcmp(argv[2], "-") != 0 && wx.open_file(argv[2]);
    if (!has_bgw && !has_wx) {
        std::cerr << "Failed to open any gram file.\n";
        return 1;
    }

    // vocab.tsv: word \t tier
    std::unordered_map<std::string, int> vocab;
    std::vector<std::pair<std::string, int>> words;
    vocab.reserve(60000);
    {
        std::ifstream vf(argv[3]);
        std::string line;
        while (std::getline(vf, line)) {
            auto tab = line.find('\t');
            if (tab == std::string::npos) continue;
            std::string w = line.substr(0, tab);
            int tier = std::atoi(line.c_str() + tab + 1);
            if (vocab.emplace(w, tier).second) {
                words.emplace_back(w, tier);
            }
        }
    }

    // Sort prefixes by tier DESC so high-frequency words are queried first.
    std::sort(words.begin(), words.end(), [](const auto& a, const auto& b) {
        if (a.second != b.second) return a.second > b.second;
        return a.first < b.first;
    });

    size_t emitted = 0;
    for (const auto& [prefix, ptier] : words) {
        if (ptier < 3) continue;
        int pchars = utf8_char_count(prefix);
        // Skip 1-char -> 1-char (already covered by dense char-level bigram/trigram table).
        int min_next_chars = (pchars == 1) ? 2 : 1;
        std::unordered_map<std::string, double> best_score;

        if (has_bgw) {
            size_t pos = 0;
            if (bgw.lookup_prefix(prefix, pos)) {
                std::vector<Hit> hits;
                std::string buf;
                dfs_suffix(bgw.arr, bgw.da_size, pos, buf, 8, min_next_chars, vocab, hits);
                for (const auto& h : hits) {
                    if (h.word == prefix) continue;
                    // Rime::Grammar/1.0 stores positive log-prob scaled integers (higher = stronger).
                    double s = double(h.val);
                    auto it = best_score.find(h.word);
                    if (it == best_score.end() || s > it->second) {
                        best_score[h.word] = s;
                    }
                }
            }
        }
        if (has_wx) {
            size_t pos = 0;
            if (wx.lookup_prefix(prefix, pos)) {
                std::vector<Hit> hits;
                std::string buf;
                dfs_suffix(wx.arr, wx.da_size, pos, buf, 8, min_next_chars, vocab, hits);
                for (const auto& h : hits) {
                    if (h.word == prefix) continue;
                    // Wanxiang .gram assigns a constant sentinel (223327) to generic 5-char fallbacks;
                    // downweight it so genuine 5-char collocations (e.g. 信用卡->账单 177748, 高速->服务区 184141) win.
                    int total_chars = pchars + h.chars;
                    double raw_val = (total_chars >= 5 && h.val == 223327U) ? 140000.0 : double(h.val);
                    double len_adj = (total_chars > 4) ? (total_chars - 4) * 10000.0 : 0.0;
                    if (h.chars == 1) len_adj += 22000.0;
                    double s = raw_val - len_adj;
                    auto it = best_score.find(h.word);
                    if (it == best_score.end()) {
                        best_score[h.word] = s * 0.85;
                    } else {
                        // Both bgw and wanxiang agree -> boost confidence.
                        it->second = std::max(it->second, s * 0.90) + 12000.0;
                    }
                }
            }
        }
        if (best_score.empty()) continue;

        // Separate 1-char vs multi-char suffixes so functional 1-char transitions never crowd out
        // real 2..4 char semantic collocations inside a prefix's quota.
        std::vector<std::pair<std::string, double>> ranked_multi;
        std::vector<std::pair<std::string, double>> ranked_single;
        ranked_multi.reserve(best_score.size());
        for (const auto& [next_w, raw_sc] : best_score) {
            auto vit = vocab.find(next_w);
            int ntier = (vit != vocab.end()) ? vit->second : 6;
            int nchars = utf8_char_count(next_w);
            // Skip ultra-low-tier 2-char fragments (e.g. 室很, 上做, 后我) that crowd out real words.
            if (nchars == 2 && ntier < 5) continue;
            double unigram_penalty = (nchars == 1) ? (ntier * 4500.0) : (ntier * 800.0);
            double prefix_boost = (pchars >= 2) ? (ptier * 1200.0) : 0.0;
            double pmi_sc = raw_sc - unigram_penalty + prefix_boost;
            if (pmi_sc > 0.0) {
                if (nchars == 1) {
                    ranked_single.emplace_back(next_w, pmi_sc);
                } else {
                    ranked_multi.emplace_back(next_w, pmi_sc);
                }
            }
        }
        auto cmp = [](const auto& a, const auto& b) { return a.second > b.second; };
        std::sort(ranked_multi.begin(), ranked_multi.end(), cmp);
        std::sort(ranked_single.begin(), ranked_single.end(), cmp);

        // Generous per-prefix quota for high-frequency words (e.g. 会议, 达成, 行业, 优化, 信用卡).
        size_t max_multi = (pchars == 1) ? 48 : (ptier >= 10 ? 96 : (ptier >= 8 ? 48 : (ptier >= 6 ? 24 : 12)));
        size_t max_single = (ptier >= 9) ? 16 : 8;
        for (size_t i = 0; i < std::min(max_multi, ranked_multi.size()); ++i) {
            const auto& [next_w, sc] = ranked_multi[i];
            std::cout << prefix << '\t' << next_w << '\t' << (long long)std::llround(sc) << '\n';
            ++emitted;
        }
        for (size_t i = 0; i < std::min(max_single, ranked_single.size()); ++i) {
            const auto& [next_w, sc] = ranked_single[i];
            std::cout << prefix << '\t' << next_w << '\t' << (long long)std::llround(sc) << '\n';
            ++emitted;
        }
    }
    std::cerr << "Extracted " << emitted << " word-to-word bigrams from " << words.size() << " vocab words.\n";
    return 0;
}
