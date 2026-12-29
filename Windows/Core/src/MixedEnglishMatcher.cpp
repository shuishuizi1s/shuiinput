#include "shuishui/MixedEnglishMatcher.h"

#include <algorithm>
#include <cctype>
#include <unordered_set>

namespace shuishui {

namespace {

struct CuratedWord {
    const char* lower;
    const char* display;
    int weight;
};

constexpr CuratedWord kCuratedWords[] = {
    {"ok", "OK", 900},
    {"ai", "AI", 850},
    {"ios", "iOS", 820},
    {"iphone", "iPhone", 800},
    {"ipad", "iPad", 760},
    {"mac", "Mac", 750},
    {"macos", "macOS", 740},
    {"app", "App", 730},
    {"wifi", "WiFi", 720},
    {"wechat", "WeChat", 700},
    {"api", "API", 690},
    {"pdf", "PDF", 680},
    {"ppt", "PPT", 670},
    {"gpt", "GPT", 660},
    {"chatgpt", "ChatGPT", 650},
    {"github", "GitHub", 640},
    {"url", "URL", 630},
    {"vpn", "VPN", 620},
    {"vip", "VIP", 610},
    {"id", "ID", 600},
    {"ip", "IP", 590},
    {"ui", "UI", 580},
    {"ux", "UX", 570},
    {"cpu", "CPU", 560},
    {"gpu", "GPU", 550},
    {"sdk", "SDK", 540},
    {"usb", "USB", 530},
    {"windows", "Windows", 520},
    {"linux", "Linux", 510},
    {"android", "Android", 500},
    {"google", "Google", 490},
    {"apple", "Apple", 480},
    {"python", "Python", 470},
    {"rust", "Rust", 460},
    {"swift", "Swift", 450},
    {"docker", "Docker", 440},
    {"git", "Git", 430},
    {"json", "JSON", 420},
    {"http", "HTTP", 410},
    {"https", "HTTPS", 400},
    {"vscode", "VSCode", 390},
    {"claude", "Claude", 380},
    {"gemini", "Gemini", 375},
    {"excel", "Excel", 370},
    {"word", "Word", 365},
    {"bug", "bug", 360},
    {"todo", "TODO", 350},
    {"readme", "README", 340},
};

bool IsPureLowerAscii(const std::string& s) {
    if (s.size() < 2 || s.size() > 24) return false;
    for (unsigned char c : s) {
        if (c < 'a' || c > 'z') return false;
    }
    return true;
}

bool ContainsNonAscii(const std::string& s) {
    for (unsigned char c : s) {
        if (c >= 0x80) return true;
    }
    return false;
}

}  // namespace

std::vector<MixedEnglishMatcher::MatchItem> MixedEnglishMatcher::MatchPinyin(
    const std::string& raw_ascii,
    size_t limit) {
    std::vector<MatchItem> out;
    if (limit == 0 || !IsPureLowerAscii(raw_ascii)) return out;

    struct Scored {
        std::string text;
        bool is_exact;
        int score;
    };
    std::vector<Scored> scored;
    std::unordered_set<std::string> seen;

    for (const auto& entry : kCuratedWords) {
        std::string low(entry.lower);
        if (low == raw_ascii) {
            if (seen.insert(entry.display).second) {
                scored.push_back({entry.display, true, entry.weight + 10000});
            }
            if (std::string(entry.display) != low && seen.insert(low).second) {
                scored.push_back({low, true, entry.weight});
            }
        } else if (raw_ascii.size() >= 3 && low.size() > raw_ascii.size() &&
                   low.compare(0, raw_ascii.size(), raw_ascii) == 0) {
            if (seen.insert(entry.display).second) {
                scored.push_back({entry.display, false, entry.weight});
            }
        }
    }

    std::sort(scored.begin(), scored.end(), [](const Scored& a, const Scored& b) {
        if (a.is_exact != b.is_exact) return a.is_exact;
        if (a.score != b.score) return a.score > b.score;
        return a.text < b.text;
    });

    for (size_t i = 0; i < scored.size() && out.size() < limit; ++i) {
        out.push_back({scored[i].text, scored[i].is_exact});
    }
    return out;
}

CompositionState MixedEnglishMatcher::MergeIntoComposition(const CompositionState& base, bool enabled) {
    if (!enabled || base.committed_text.has_value() || !base.is_composing) {
        return base;
    }
    if (ContainsNonAscii(base.preedit)) {
        return base;
    }

    std::string raw;
    raw.reserve(base.preedit.size());
    for (char c : base.preedit) {
        if (c != ' ' && c != '\'') {
            raw.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
        }
    }

    auto matches = MatchPinyin(raw, 2);
    if (matches.empty()) return base;

    CompositionState merged = base;
    std::unordered_set<std::string> existing;
    for (const auto& c : merged.candidates) {
        existing.insert(c.text);
    }

    size_t insert_pos = std::min<size_t>(1, merged.candidates.size());
    int32_t next_idx = -500;
    for (const auto& m : matches) {
        if (!existing.insert(m.text).second) continue;
        Candidate c;
        c.index = next_idx--;
        c.text = m.text;
        merged.candidates.insert(merged.candidates.begin() + static_cast<std::ptrdiff_t>(insert_pos), std::move(c));
        ++insert_pos;
    }
    return merged;
}

}  // namespace shuishui
