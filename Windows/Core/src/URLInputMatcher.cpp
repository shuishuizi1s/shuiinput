#include "shuishui/URLInputMatcher.h"

#include <algorithm>
#include <cctype>
#include <unordered_set>

namespace shuishui {

namespace {

struct SiteEntry {
    const char* domain;
    int weight;
    bool supports_www;
};

constexpr SiteEntry kFamousSites[] = {
    {"google.com", 1000, true},
    {"baidu.com", 995, true},
    {"gmail.com", 992, true},
    {"apple.com", 990, true},
    {"github.com", 985, true},
    {"bilibili.com", 980, true},
    {"zhihu.com", 975, true},
    {"youtube.com", 970, true},
    {"qq.com", 965, true},
    {"taobao.com", 960, true},
    {"jd.com", 955, true},
    {"weibo.com", 950, true},
    {"xiaohongshu.com", 945, true},
    {"douyin.com", 940, true},
    {"chatgpt.com", 935, true},
    {"openai.com", 930, true},
    {"claude.ai", 925, true},
    {"deepseek.com", 920, true},
    {"icloud.com", 915, true},
    {"163.com", 910, true},
    {"bing.com", 900, true},
    {"x.com", 895, true},
    {"wikipedia.org", 885, true},
    {"microsoft.com", 875, true},
    {"reddit.com", 870, true},
    {"notion.so", 820, true},
    {"figma.com", 815, true},
    {"cloudflare.com", 810, true},
    {"vercel.com", 805, true},
    {"stackoverflow.com", 800, true},
    {"outlook.com", 768, true},
    {"office.com", 765, true},
    {"feishu.cn", 710, true},
    {"dingtalk.com", 712, true},
    {"douban.com", 706, true},
    {"gitee.com", 616, true},
    {"v2ex.com", 630, true},
    {"ithome.com", 626, true},
    {"juejin.cn", 622, true},
    {"12306.cn", 652, true},
    {"pan.baidu.com", 745, false},
    {"mail.google.com", 785, false},
    {"mail.qq.com", 734, false},
    {"mail.163.com", 686, false},
};

constexpr const char* kEmailDomains[] = {
    "qq.com", "163.com", "gmail.com", "outlook.com", "icloud.com",
    "126.com", "hotmail.com", "foxmail.com", "live.com", "sina.com",
};

constexpr const char* kCommonTlds[] = {
    "com", "cn", "com.cn", "net", "org", "io", "ai", "dev", "app", "me",
};

std::string ToLowerAscii(const std::string& s) {
    std::string out = s;
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

bool StartsWith(const std::string& s, const std::string& prefix) {
    return s.size() >= prefix.size() && s.compare(0, prefix.size(), prefix) == 0;
}

}  // namespace

bool URLInputMatcher::IsTriggerPunctuation(char c) {
    return c == '.' || c == '@' || c == ':' || c == '/';
}

bool URLInputMatcher::ShouldEnterURLMode(const std::string& current_raw, char next_char) {
    if (current_raw.empty()) return false;
    return IsTriggerPunctuation(next_char);
}

bool URLInputMatcher::IsURLBuffer(const std::string& raw) {
    for (char c : raw) {
        if (IsTriggerPunctuation(c)) return true;
    }
    return false;
}

std::vector<Candidate> URLInputMatcher::Match(const std::string& raw, size_t limit) {
    std::vector<Candidate> results;
    if (raw.empty() || limit == 0) return results;

    std::string lower = ToLowerAscii(raw);
    std::unordered_set<std::string> seen;

    auto push = [&](const std::string& text) {
        if (results.size() >= limit) return;
        if (seen.insert(text).second) {
            Candidate c;
            c.index = -600 - static_cast<int32_t>(results.size());
            c.text = text;
            results.push_back(std::move(c));
        }
    };

    // 1. 始终保留原始输入作为保底或首选（当已完整时）
    auto at_pos = lower.find('@');
    if (at_pos != std::string::npos) {
        std::string user = raw.substr(0, at_pos);
        std::string host_prefix = lower.substr(at_pos + 1);
        if (!host_prefix.empty() && host_prefix.find('.') != std::string::npos) {
            push(raw);
        }
        for (const char* dom : kEmailDomains) {
            std::string domain(dom);
            if (host_prefix.empty() || StartsWith(domain, host_prefix)) {
                push(user + "@" + domain);
            }
        }
        push(raw);
        return results;
    }

    // 2. 处理 scheme 前缀（http:// / https://）与 www. 前缀
    std::string scheme_prefix;
    std::string host = lower;
    if (StartsWith(host, "https://")) {
        scheme_prefix = "https://";
        host = host.substr(8);
    } else if (StartsWith(host, "http://")) {
        scheme_prefix = "http://";
        host = host.substr(7);
    } else if (host == "http:" || host == "https:" || host == "http:/" || host == "https:/") {
        std::string base = StartsWith(host, "https") ? "https://" : "http://";
        push(base);
        push(base + "www.");
        push(raw);
        return results;
    }

    bool has_www = StartsWith(host, "www.");
    std::string bare_host = has_www ? host.substr(4) : host;

    // 如果已经像完整域名或含路径，优先放原文
    if (bare_host.find('/') != std::string::npos) {
        push(raw);
    }

    // 3. 匹配精选站点
    for (const auto& site : kFamousSites) {
        std::string dom(site.domain);
        if (bare_host.empty()) {
            if (has_www && !site.supports_www) continue;
            push(scheme_prefix + (has_www ? "www." : "") + dom);
        } else if (StartsWith(dom, bare_host)) {
            if (has_www && !site.supports_www) continue;
            push(scheme_prefix + (has_www ? "www." : "") + dom);
        }
        if (results.size() >= limit) break;
    }

    // 4. 点号结尾（如 "example."）补全常见 TLD
    if (!bare_host.empty() && bare_host.back() == '.') {
        std::string stem = bare_host.substr(0, bare_host.size() - 1);
        if (!stem.empty() && stem != "www") {
            for (const char* tld : kCommonTlds) {
                push(scheme_prefix + (has_www ? "www." : "") + stem + "." + tld);
                if (results.size() >= limit) break;
            }
        }
    } else if (auto dot = bare_host.rfind('.'); dot != std::string::npos && dot + 1 < bare_host.size()) {
        std::string stem = bare_host.substr(0, dot);
        std::string tld_prefix = bare_host.substr(dot + 1);
        for (const char* tld : kCommonTlds) {
            std::string t(tld);
            if (StartsWith(t, tld_prefix)) {
                push(scheme_prefix + (has_www ? "www." : "") + stem + "." + t);
                if (results.size() >= limit) break;
            }
        }
    }

    push(raw);
    return results;
}

}  // namespace shuishui
