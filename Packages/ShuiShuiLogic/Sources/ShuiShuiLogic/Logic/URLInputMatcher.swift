import Foundation

public extension Candidate {
    fileprivate static let urlBaseIndex = -600
    var isURLCandidate: Bool {
        (Self.urlBaseIndex - 99 ... Self.urlBaseIndex).contains(index)
    }
}

/// Offline URL and email address completion engine for Full Pinyin (macOS & iOS).
/// When typing punctuation (`.`, `:`, `/`) or `@` mid-composition, full pinyin switches into
/// URL/email mode without committing to the document, offering curated famous websites,
/// email domains, and TLD completions.
public enum URLInputMatcher {
    private struct SiteEntry {
        let domain: String
        let weight: Int
        /// Whether prefixing `www.` is natural for this domain (true for apex domains like `google.com`,
        /// false for subdomains like `mail.google.com` or `pan.baidu.com`).
        let supportsWWW: Bool
    }

    /// Curated high-frequency global & Chinese websites, ordered by weight.
    private static let famousSites: [SiteEntry] = {
        let raw: [(String, Int, Bool)] = [
            // Tier 1: Top global & Chinese everyday sites
            ("google.com", 1000, true),
            ("baidu.com", 995, true),
            ("gmail.com", 992, true),
            ("apple.com", 990, true),
            ("github.com", 985, true),
            ("bilibili.com", 980, true),
            ("zhihu.com", 975, true),
            ("youtube.com", 970, true),
            ("qq.com", 965, true),
            ("taobao.com", 960, true),
            ("jd.com", 955, true),
            ("weibo.com", 950, true),
            ("xiaohongshu.com", 945, true),
            ("douyin.com", 940, true),
            ("chatgpt.com", 935, true),
            ("openai.com", 930, true),
            ("claude.ai", 925, true),
            ("deepseek.com", 920, true),
            ("icloud.com", 915, true),
            ("163.com", 910, true),
            ("tmall.com", 905, true),
            ("bing.com", 900, true),
            ("x.com", 895, true),
            ("twitter.com", 890, true),
            ("wikipedia.org", 885, true),
            ("amazon.com", 880, true),
            ("microsoft.com", 875, true),
            ("reddit.com", 870, true),
            ("instagram.com", 865, true),
            ("facebook.com", 860, true),
            ("tiktok.com", 855, true),
            ("netflix.com", 850, true),
            ("spotify.com", 845, true),
            ("linkedin.com", 840, true),
            ("discord.com", 835, true),
            ("telegram.org", 830, true),
            ("whatsapp.com", 825, true),
            ("notion.so", 820, true),
            ("figma.com", 815, true),
            ("cloudflare.com", 810, true),
            ("vercel.com", 805, true),
            ("stackoverflow.com", 800, true),

            // Google / Apple / Microsoft / OpenAI / AI subdomains & regional
            ("google.cn", 795, true),
            ("google.com.hk", 790, true),
            ("apple.com.cn", 788, true),
            ("mail.google.com", 785, false),
            ("drive.google.com", 782, false),
            ("docs.google.com", 780, false),
            ("maps.google.com", 778, false),
            ("translate.google.com", 776, false),
            ("gemini.google.com", 775, false),
            ("cloud.google.com", 772, false),
            ("developer.apple.com", 770, false),
            ("outlook.com", 768, true),
            ("office.com", 765, true),
            ("live.com", 762, true),
            ("anthropic.com", 760, true),
            ("perplexity.ai", 758, true),
            ("huggingface.co", 756, true),
            ("cursor.com", 754, true),
            ("midjourney.com", 752, true),
            ("grok.com", 750, true),
            ("chat.deepseek.com", 748, false),

            // Chinese portals, tech, e-commerce, video, productivity, AI
            ("pan.baidu.com", 745, false),
            ("fanyi.baidu.com", 742, false),
            ("baike.baidu.com", 740, false),
            ("map.baidu.com", 738, false),
            ("tieba.baidu.com", 736, false),
            ("mail.qq.com", 734, false),
            ("wx.qq.com", 732, false),
            ("weixin.qq.com", 730, false),
            ("docs.qq.com", 728, false),
            ("v.qq.com", 726, false),
            ("y.qq.com", 724, false),
            ("alipay.com", 722, true),
            ("aliyun.com", 720, true),
            ("alibaba.com", 718, true),
            ("1688.com", 716, true),
            ("pinduoduo.com", 714, true),
            ("dingtalk.com", 712, true),
            ("feishu.cn", 710, true),
            ("yuque.com", 708, true),
            ("douban.com", 706, true),
            ("kuaishou.com", 704, true),
            ("youku.com", 702, true),
            ("iqiyi.com", 700, true),
            ("mgtv.com", 698, true),
            ("doubao.com", 696, true),
            ("kimi.moonshot.cn", 694, false),
            ("yiyan.baidu.com", 692, false),
            ("tongyi.aliyun.com", 690, false),
            ("zhipuai.cn", 688, true),
            ("mail.163.com", 686, false),
            ("126.com", 684, true),
            ("music.163.com", 682, false),
            ("youdao.com", 680, true),
            ("sina.com.cn", 678, true),
            ("sohu.com", 676, true),
            ("ifeng.com", 674, true),
            ("toutiao.com", 672, true),
            ("thepaper.cn", 670, true),
            ("xinhuanet.com", 668, true),
            ("people.com.cn", 666, true),
            ("cctv.com", 664, true),
            ("gov.cn", 662, true),
            ("meituan.com", 660, true),
            ("dianping.com", 658, true),
            ("ele.me", 656, true),
            ("ctrip.com", 654, true),
            ("12306.cn", 652, true),
            ("amap.com", 650, true),
            ("mi.com", 648, true),
            ("huawei.com", 646, true),
            ("oppo.com", 644, true),
            ("vivo.com", 642, true),
            ("dji.com", 640, true),
            ("lenovo.com.cn", 638, true),
            ("bytedance.com", 636, true),
            ("tencent.com", 634, true),
            ("netease.com", 632, true),
            ("v2ex.com", 630, true),
            ("sspai.com", 628, true),
            ("ithome.com", 626, true),
            ("36kr.com", 624, true),
            ("juejin.cn", 622, true),
            ("csdn.net", 620, true),
            ("cnblogs.com", 618, true),
            ("gitee.com", 616, true),
            ("oschina.net", 614, true),
            ("segmentfault.com", 612, true),
            ("hupu.com", 610, true),
            ("nga.cn", 608, true),
            ("4399.com", 606, true),
            ("hao123.com", 604, true),
            ("58.com", 602, true),
            ("bosszhipin.com", 600, true),
            ("icbc.com.cn", 598, true),
            ("cmbchina.com", 596, true),
            ("ccb.com", 594, true),
            ("boc.cn", 592, true),
            ("abchina.com", 590, true),

            // Global dev, cloud, design, media, gaming
            ("gitlab.com", 585, true),
            ("npmjs.com", 582, true),
            ("pypi.org", 580, true),
            ("docker.com", 578, true),
            ("netlify.com", 576, true),
            ("aws.amazon.com", 574, false),
            ("azure.microsoft.com", 572, false),
            ("canva.com", 570, true),
            ("slack.com", 568, true),
            ("zoom.us", 566, true),
            ("dropbox.com", 564, true),
            ("linear.app", 562, true),
            ("stripe.com", 560, true),
            ("paypal.com", 558, true),
            ("shopify.com", 556, true),
            ("ebay.com", 554, true),
            ("twitch.tv", 552, true),
            ("pinterest.com", 550, true),
            ("medium.com", 548, true),
            ("substack.com", 546, true),
            ("quora.com", 544, true),
            ("arxiv.org", 542, true),
            ("en.wikipedia.org", 540, false),
            ("zh.wikipedia.org", 538, false),
            ("yahoo.com", 536, true),
            ("bbc.com", 534, true),
            ("cnn.com", 532, true),
            ("nytimes.com", 530, true),
            ("reuters.com", 528, true),
            ("bloomberg.com", 526, true),
            ("theverge.com", 524, true),
            ("techcrunch.com", 522, true),
            ("news.ycombinator.com", 520, false),
            ("store.steampowered.com", 518, false),
            ("epicgames.com", 516, true),
            ("nintendo.com", 514, true),
            ("playstation.com", 512, true),
            ("xbox.com", 510, true),
        ]
        var seen = Set<String>()
        var entries: [SiteEntry] = []
        for (domain, weight, supportsWWW) in raw where seen.insert(domain).inserted {
            entries.append(SiteEntry(domain: domain, weight: weight, supportsWWW: supportsWWW))
        }
        return entries.sorted { $0.weight > $1.weight }
    }()

    private static let famousDomainSet: Set<String> = Set(famousSites.map(\.domain))

    /// Known host stems that should enter context-aware URL mode when followed by `.`
    /// even if the stem itself was already committed to the document (e.g. `www`, `baidu`, `google`, `apple`, `gmail`).
    private static let knownHostStems: Set<String> = {
        var stems: Set<String> = [
            "www", "mail", "docs", "drive", "maps", "translate", "gemini", "developer",
            "pan", "fanyi", "baike", "map", "tieba", "music", "chat", "cloud", "store",
            "news", "blog", "shop", "api", "dev", "app", "en", "zh", "m",
        ]
        for site in famousSites {
            if let first = site.domain.split(separator: ".").first, first.count >= 2 || first == "x" {
                stems.insert(String(first))
            }
        }
        for domain in emailDomains {
            if let first = domain.split(separator: ".").first, first.count >= 2 {
                stems.insert(String(first))
            }
        }
        return stems
    }()

    private static let knownSchemeStems: Set<String> = [
        "http", "https", "ftp", "ws", "wss", "localhost",
    ]

    private static let knownNumericStems: Set<String> = [
        "163", "126", "1688", "12306", "4399", "58", "139", "189",
    ]

    private static let emailDomains: [String] = [
        "qq.com", "gmail.com", "163.com", "icloud.com", "outlook.com",
        "126.com", "foxmail.com", "hotmail.com", "sina.com", "aliyun.com",
        "yahoo.com", "me.com", "live.com", "proton.me", "protonmail.com",
        "yeah.net", "sohu.com", "139.com", "189.cn", "edu.cn",
    ]

    private static let commonTLDs: [String] = [
        "com", "cn", "com.cn", "net", "org", "io", "ai", "app", "dev",
        "co", "me", "cc", "tv", "so", "us", "top", "vip", "xyz",
        "gov.cn", "edu.cn", "hk", "com.hk", "jp", "uk", "de",
    ]

    private static let knownTLDSet: Set<String> = Set(commonTLDs)

    private static let famousHostPorts: [String] = [
        "localhost:3000", "localhost:8080", "localhost:5173",
        "localhost:8000", "localhost:4000", "localhost:8888",
        "127.0.0.1:8080", "127.0.0.1:3000",
    ]

    private static let topWWWSites: [String] = [
        "www.baidu.com", "www.google.com", "www.apple.com",
        "www.bilibili.com", "www.zhihu.com", "www.github.com",
        "www.taobao.com", "www.jd.com",
    ]

    private static let topHTTPSSites: [String] = [
        "https://www.google.com", "https://www.baidu.com", "https://www.apple.com",
        "https://github.com", "https://www.bilibili.com", "https://www.zhihu.com",
    ]

    /// Characters that trigger entering URL/email mode when typed mid-composition in Full Pinyin.
    /// Normalizes common full-width Chinese equivalents (`。` -> `.`, `：` -> `:`).
    public static func normalizedTrigger(for input: String) -> String? {
        switch input {
        case ".", "。": return "."
        case "@": return "@"
        case ":", "：": return ":"
        case "/": return "/"
        default: return nil
        }
    }

    /// Characters allowed to continue an active URL/email buffer without committing.
    /// Normalizes common full-width Chinese equivalents (`。` -> `.`, `：` -> `:`, `？` -> `?`).
    public static func normalizedContinuation(for input: String) -> String? {
        let normalized: String
        switch input {
        case "。": normalized = "."
        case "：": normalized = ":"
        case "？": normalized = "?"
        default: normalized = input
        }
        guard normalized.utf8.count == 1, let byte = normalized.utf8.first else { return nil }
        switch byte {
        case 48...57,   // 0-9
             65...90,   // A-Z
             97...122,  // a-z
             46,        // .
             64,        // @
             58,        // :
             47,        // /
             45,        // -
             95,        // _
             63,        // ?
             61,        // =
             38,        // &
             35,        // #
             37,        // %
             43,        // +
             126:       // ~
            return normalized
        default:
            return nil
        }
    }

    /// Extracts a clean ASCII prefix from a Full Pinyin preedit if eligible to enter URL/email mode.
    /// Returns `nil` if the preedit is empty or already contains committed Chinese characters.
    public static func cleanASCIIPrefix(fromPinyinPreedit preedit: String) -> String? {
        guard !preedit.isEmpty else { return nil }
        guard !preedit.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else {
            return nil
        }
        let cleaned = preedit
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
        guard !cleaned.isEmpty, cleaned.utf8.count <= 64 else { return nil }
        guard cleaned.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else {
            return nil
        }
        return cleaned
    }

    /// Returns `true` when backspacing inside URL mode has removed all URL punctuation,
    /// leaving pure lowercase ASCII letters that can seamlessly return to normal Rime Pinyin.
    public static func shouldReturnToPinyin(buffer: String) -> Bool {
        guard !buffer.isEmpty else { return false }
        return buffer.utf8.allSatisfy { (97...122).contains($0) }
    }

    /// Extracts a contiguous trailing ASCII URL/email token from text immediately before the cursor.
    private static func trailingURLToken(in beforeCursor: String) -> String {
        guard !beforeCursor.isEmpty else { return "" }
        var scalars: [UnicodeScalar] = []
        for scalar in beforeCursor.unicodeScalars.reversed() {
            let v = scalar.value
            let isURLByte = (48...57).contains(v)
                || (65...90).contains(v)
                || (97...122).contains(v)
                || v == 46 || v == 64 || v == 58 || v == 47 || v == 45 || v == 95
            if !isURLByte { break }
            scalars.append(scalar)
            if scalars.count >= 64 { break }
        }
        guard !scalars.isEmpty else { return "" }
        return String(String.UnicodeScalarView(scalars.reversed()))
    }

    /// Detects whether already-committed text before the cursor forms a URL/email context
    /// when the user types a URL trigger punctuation (`.`, `@`, `:`, `/`) with no active composition.
    /// Returns the committed prefix token to combine with the trigger, or `nil`.
    public static func committedContextForTrigger(_ trigger: String, beforeCursor: String) -> String? {
        let token = trailingURLToken(in: beforeCursor)
        guard !token.isEmpty else { return nil }
        let lower = token.lowercased()

        switch trigger {
        case "@":
            guard !lower.contains("@"),
                  let last = lower.utf8.last,
                  (48...57).contains(last) || (97...122).contains(last) else { return nil }
            return token
        case ":":
            if knownSchemeStems.contains(lower) { return token }
            // IPv4-like host before port (e.g. `127.0.0.1` + `:`)
            if lower.contains("."), lower.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
               !lower.hasSuffix(".") {
                return token
            }
            return nil
        case "/":
            if lower == "http:" || lower == "https:" || lower == "http:/" || lower == "https:/"
                || lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return token
            }
            if isCompleteDomain(lower) { return token }
            return nil
        case ".":
            guard !lower.hasSuffix(".") else { return nil }
            if knownHostStems.contains(lower) { return token }
            if lower.contains("@") || lower.contains("://") {
                guard let last = lower.utf8.last,
                      (48...57).contains(last) || (97...122).contains(last) else { return nil }
                return token
            }
            // Already has a dot like `www.google` or `mail.qq` (require at least one letter to avoid `1.2.`).
            if lower.contains("."),
               lower.utf8.contains(where: { (97...122).contains($0) }),
               let last = lower.utf8.last,
               (48...57).contains(last) || (97...122).contains(last) {
                return token
            }
            return nil
        default:
            return nil
        }
    }

    /// Detects whether already-committed text before the cursor ends with a URL/email delimiter
    /// (e.g. `www.`, `baidu.`, `gmail.`, `alice@`, `https://`, `localhost:`) so typing a letter
    /// or digit should immediately enter context-aware URL/email mode.
    public static func committedContextForLetter(beforeCursor: String) -> String? {
        let token = trailingURLToken(in: beforeCursor)
        guard !token.isEmpty else { return nil }
        let lower = token.lowercased()

        if lower.hasSuffix("@") {
            // Require a non-empty local part before `@` (e.g. `alice@`) so bare `@` mentions (`@张三`) stay Chinese.
            let local = lower.dropLast()
            guard !local.isEmpty,
                  let last = local.utf8.last,
                  (48...57).contains(last) || (97...122).contains(last) else { return nil }
            return token
        }
        if lower.hasSuffix("://") || lower == "http:/" || lower == "https:/" || lower == "localhost:" {
            return token
        }
        if lower.hasSuffix(".") {
            let stem = String(lower.dropLast())
            guard !stem.isEmpty, !stem.hasSuffix(".") else { return nil }
            let hasLetter = stem.utf8.contains { (97...122).contains($0) }
            if hasLetter || knownNumericStems.contains(stem) || stem.contains(".") {
                return token
            }
            return nil
        }
        return nil
    }

    /// When the text immediately before the cursor is a bare `@` (no email local-part before it),
    /// returns matching email domain candidates (e.g. `gmail.com`, `qq.com`) to merge into normal
    /// Pinyin candidates without interfering with `@张三` mentions.
    public static func bareAtEmailCandidates(for raw: String, beforeCursor: String, limit: Int = 2) -> [Candidate] {
        guard limit > 0, !raw.isEmpty, beforeCursor.hasSuffix("@") else { return [] }
        let beforeAt = beforeCursor.dropLast()
        if let prev = beforeAt.unicodeScalars.last {
            let v = prev.value
            if (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) || v == 46 || v == 95 {
                return []
            }
        }
        let lower = raw.lowercased()
        guard lower.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 46 }) else {
            return []
        }
        var matched: [String] = []
        for domain in emailDomains where domain.hasPrefix(lower) {
            matched.append(domain)
            if matched.count >= limit { break }
        }
        return matched.enumerated().map { offset, text in
            Candidate(index: Candidate.urlBaseIndex - 80 - offset, text: text)
        }
    }

    /// Builds a `CompositionState` for an active URL/email buffer, optionally relative to
    /// an already-committed `contextPrefix` before the cursor. Candidates are returned as
    /// suffixes to insert cleanly after `contextPrefix`.
    public static func compositionState(
        contextPrefix: String = "",
        for raw: String,
        limit: Int = 8
    ) -> CompositionState {
        guard !raw.isEmpty else { return .empty }
        guard !contextPrefix.isEmpty else {
            return CompositionState(
                preedit: raw,
                committedText: nil,
                candidates: candidates(for: raw, limit: limit),
                hasMoreCandidates: false
            )
        }
        let full = contextPrefix + raw
        let prefixLower = contextPrefix.lowercased()
        let prefixCount = contextPrefix.count
        let fullCandidates = candidates(for: full, limit: limit + 4)

        var suffixes: [String] = []
        var seen = Set<String>()
        for candidate in fullCandidates {
            if candidate.text.lowercased().hasPrefix(prefixLower) {
                let suffix = String(candidate.text.dropFirst(prefixCount))
                if !suffix.isEmpty, seen.insert(suffix).inserted {
                    suffixes.append(suffix)
                }
            }
        }
        if seen.insert(raw).inserted {
            suffixes.append(raw)
        }
        var finalTexts = Array(suffixes.prefix(limit))
        if !finalTexts.contains(raw), !finalTexts.isEmpty {
            finalTexts[finalTexts.count - 1] = raw
        }
        let items = finalTexts.enumerated().map { offset, text in
            Candidate(index: Candidate.urlBaseIndex - offset, text: text)
        }
        return CompositionState(
            preedit: raw,
            committedText: nil,
            candidates: items,
            hasMoreCandidates: false
        )
    }

    /// Generates ranked URL/email completion candidates for the current buffer.
    public static func candidates(for raw: String, limit: Int = 8) -> [Candidate] {
        guard !raw.isEmpty, limit > 0 else { return [] }
        let lower = raw.lowercased()
        var results: [String] = []
        var seen = Set<String>()

        func appendUnique(_ text: String) {
            guard !text.isEmpty, seen.insert(text).inserted else { return }
            results.append(text)
        }

        if let atIndex = raw.firstIndex(of: "@") {
            let localPart = String(raw[..<atIndex])
            let domainPrefix = String(raw[raw.index(after: atIndex)...]).lowercased()
            if localPart.isEmpty {
                appendUnique(raw)
            } else {
                let exactComplete = isCompleteDomain(domainPrefix)
                if exactComplete {
                    appendUnique(raw)
                }
                for domain in emailDomains where domainPrefix.isEmpty || domain.hasPrefix(domainPrefix) {
                    appendUnique("\(localPart)@\(domain)")
                }
                if let dotIdx = domainPrefix.lastIndex(of: ".") {
                    let hostPart = String(domainPrefix[...dotIdx])
                    let tldPrefix = String(domainPrefix[domainPrefix.index(after: dotIdx)...])
                    if hostPart.count > 1 {
                        for tld in commonTLDs where tldPrefix.isEmpty || tld.hasPrefix(tldPrefix) {
                            appendUnique("\(localPart)@\(hostPart)\(tld)")
                        }
                    }
                }
                appendUnique(raw)
            }
        } else if lower == "http:" || lower == "http:/" {
            appendUnique("http://")
            appendUnique("https://")
            appendUnique("http://localhost:3000")
            appendUnique("http://localhost:8080")
            appendUnique("http://www.baidu.com")
            appendUnique("http://www.google.com")
            appendUnique(raw)
        } else if lower == "https:" || lower == "https:/" {
            appendUnique("https://")
            for site in topHTTPSSites { appendUnique(site) }
            appendUnique(raw)
        } else if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            let schemeLen = lower.hasPrefix("https://") ? 8 : 7
            let scheme = String(raw.prefix(schemeLen))
            let restRaw = String(raw.dropFirst(schemeLen))
            let restLower = restRaw.lowercased()

            if restLower.isEmpty {
                appendUnique(raw)
                if lower.hasPrefix("https://") {
                    for site in topHTTPSSites { appendUnique(site) }
                } else {
                    for site in topWWWSites.prefix(5) { appendUnique("\(scheme)\(site)") }
                }
            } else if restLower.contains("/") {
                appendUnique(raw)
            } else if restLower.hasPrefix("www.") {
                let hostLower = String(restLower.dropFirst(4))
                let hostRaw = String(restRaw.dropFirst(4))
                let exactComplete = isCompleteDomain(hostLower)
                if exactComplete { appendUnique(raw) }
                if hostLower.isEmpty {
                    for site in topWWWSites { appendUnique("\(scheme)\(site)") }
                } else {
                    for site in famousSites where site.supportsWWW && site.domain.hasPrefix(hostLower) {
                        appendUnique("\(scheme)www.\(site.domain)")
                    }
                    appendTLDCompletions(prefix: "\(scheme)www.", hostRaw: hostRaw, hostLower: hostLower, append: appendUnique)
                }
                appendUnique(raw)
            } else {
                let exactComplete = isCompleteDomain(restLower)
                if exactComplete { appendUnique(raw) }
                for site in famousSites where site.domain.hasPrefix(restLower) {
                    appendUnique("\(scheme)\(site.domain)")
                }
                appendTLDCompletions(prefix: scheme, hostRaw: restRaw, hostLower: restLower, append: appendUnique)
                appendUnique(raw)
            }
        } else if lower.hasPrefix("www.") {
            let restRaw = String(raw.dropFirst(4))
            let restLower = restRaw.lowercased()
            if restLower.isEmpty {
                for site in topWWWSites { appendUnique(site) }
                appendUnique(raw)
            } else if restLower.contains("/") {
                appendUnique(raw)
            } else {
                let exactComplete = isCompleteDomain(restLower)
                if exactComplete { appendUnique(raw) }
                for site in famousSites where site.supportsWWW && site.domain.hasPrefix(restLower) {
                    appendUnique("www.\(site.domain)")
                }
                appendTLDCompletions(prefix: "www.", hostRaw: restRaw, hostLower: restLower, append: appendUnique)
                appendUnique(raw)
            }
        } else if lower.contains(":") && !lower.contains("/") {
            for hostPort in famousHostPorts where hostPort.hasPrefix(lower) {
                appendUnique(hostPort)
            }
            appendUnique(raw)
        } else if lower.contains("/") {
            appendUnique(raw)
        } else if lower.contains(".") {
            let exactComplete = isCompleteDomain(lower)
            if exactComplete {
                appendUnique(raw)
            }

            var matchedFamous: [SiteEntry] = []
            for site in famousSites where site.domain.hasPrefix(lower) {
                matchedFamous.append(site)
                appendUnique(site.domain)
            }
            // Offer `www.` variant for top matched apex domain (e.g. `baidu.` -> `baidu.com`, `www.baidu.com`).
            if let top = matchedFamous.first, top.supportsWWW {
                appendUnique("www.\(top.domain)")
            }

            appendTLDCompletions(prefix: "", hostRaw: raw, hostLower: lower, append: appendUnique)
            appendUnique(raw)
        } else {
            appendUnique(raw)
        }

        // Ensure raw text is always reachable within the returned limit.
        var finalTexts = Array(results.prefix(limit))
        if !finalTexts.contains(raw), !finalTexts.isEmpty {
            finalTexts[finalTexts.count - 1] = raw
        }

        return finalTexts.enumerated().map { offset, text in
            Candidate(index: Candidate.urlBaseIndex - offset, text: text)
        }
    }

    private static func appendTLDCompletions(
        prefix: String,
        hostRaw: String,
        hostLower: String,
        append: (String) -> Void
    ) {
        guard let dotIdx = hostLower.lastIndex(of: ".") else { return }
        let stemLen = hostLower.distance(from: hostLower.startIndex, to: dotIdx)
        guard stemLen > 0 else { return }
        let stemRaw = String(hostRaw.prefix(stemLen + 1)) // includes trailing '.'
        let tldPrefix = String(hostLower[hostLower.index(after: dotIdx)...])
        for tld in commonTLDs where tldPrefix.isEmpty || tld.hasPrefix(tldPrefix) {
            append("\(prefix)\(stemRaw)\(tld)")
        }
    }

    /// Returns email domain suffix candidates when the committed text immediately before the cursor
    /// ends with `<local-part>@` (or bare `@` after digits/letters), useful in English mode, T9, or
    /// after tapping `@` from the symbol drawer.
    public static func emailSuffixCandidates(afterAtBeforeCursor beforeCursor: String, limit: Int = 8) -> [Candidate] {
        guard limit > 0, beforeCursor.hasSuffix("@") else { return [] }
        let stem = String(beforeCursor.dropLast())
        // Require a valid email local-part character right before `@` so `@someone` mentions don't spam,
        // while `123456@` or `alice@` immediately gets domain completions.
        guard let prev = stem.unicodeScalars.last,
              (48...57).contains(prev.value)
                || (65...90).contains(prev.value)
                || (97...122).contains(prev.value)
                || prev.value == 46 || prev.value == 45 || prev.value == 95 else {
            return []
        }
        return emailDomains.prefix(limit).enumerated().map { offset, domain in
            Candidate(index: Candidate.urlBaseIndex - offset, text: domain)
        }
    }

    private static func isCompleteDomain(_ lowerHost: String) -> Bool {
        guard !lowerHost.isEmpty, !lowerHost.hasSuffix(".") else { return false }
        if famousDomainSet.contains(lowerHost) { return true }
        guard let dotIdx = lowerHost.lastIndex(of: ".") else { return false }
        let stemLen = lowerHost.distance(from: lowerHost.startIndex, to: dotIdx)
        guard stemLen > 0 else { return false }
        let tld = String(lowerHost[lowerHost.index(after: dotIdx)...])
        return knownTLDSet.contains(tld)
    }
}

public extension CompositionState {
    /// Merges matching email domain candidates (e.g. `gmail.com`, `qq.com`) into a Full Pinyin
    /// composition when the committed text immediately before the cursor is a bare `@`.
    func mergingBareAtEmailCandidates(beforeCursor: String) -> CompositionState {
        guard committedText == nil, isComposing, beforeCursor.hasSuffix("@") else { return self }
        guard !preedit.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return self }
        let raw = preedit
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
            .lowercased()
        let matches = URLInputMatcher.bareAtEmailCandidates(for: raw, beforeCursor: beforeCursor, limit: 2)
        guard !matches.isEmpty else { return self }
        let existing = Set(candidates.map(\.text))
        let fresh = matches.filter { !existing.contains($0.text) }
        guard !fresh.isEmpty else { return self }
        var merged = candidates
        merged.insert(contentsOf: fresh, at: min(1, merged.count))
        return CompositionState(
            preedit: preedit,
            committedText: committedText,
            candidates: merged,
            hasMoreCandidates: hasMoreCandidates
        )
    }
}
