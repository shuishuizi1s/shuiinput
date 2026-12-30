import Foundation

public extension Candidate {
    fileprivate static let mixedEnglishBaseIndex = -500
    var isMixedEnglish: Bool {
        (Self.mixedEnglishBaseIndex - 9 ... Self.mixedEnglishBaseIndex).contains(index)
    }
}

/// Offline Chinese-English mixed-input candidate matcher for Full Pinyin (26-key) and T9 (9-key).
/// Reuses the memory-mapped `English.symspell` corpus plus a compact curated lexicon of modern
/// daily/tech terms and proper casing (e.g. `iOS`, `OK`, `AI`, `WiFi`, `WeChat`).
public enum MixedEnglishMatcher {
    private struct CuratedEntry {
        let lower: String
        let display: String
        let weight: Int
        let t9Key: UInt64
    }

    /// High-frequency mixed-input terms (many absent from classic English corpora or requiring proper casing).
    private static let curatedEntries: [CuratedEntry] = {
        let items: [(String, Int)] = [
            ("OK", 900_000_000), ("AI", 850_000_000), ("iOS", 820_000_000), ("iPhone", 800_000_000),
            ("iPad", 760_000_000), ("Mac", 750_000_000), ("macOS", 740_000_000), ("App", 730_000_000),
            ("WiFi", 720_000_000), ("WeChat", 700_000_000), ("API", 690_000_000), ("PDF", 680_000_000),
            ("PPT", 670_000_000), ("GPT", 660_000_000), ("ChatGPT", 650_000_000), ("GitHub", 640_000_000),
            ("URL", 630_000_000), ("VPN", 620_000_000), ("VIP", 610_000_000), ("ID", 600_000_000),
            ("IP", 590_000_000), ("UI", 580_000_000), ("UX", 570_000_000), ("CPU", 560_000_000),
            ("GPU", 550_000_000), ("SDK", 540_000_000), ("USB", 530_000_000), ("GPS", 520_000_000),
            ("NFC", 510_000_000), ("PDF", 500_000_000), ("Gmail", 490_000_000), ("Google", 480_000_000),
            ("Apple", 470_000_000), ("Android", 460_000_000), ("Windows", 450_000_000), ("Linux", 440_000_000),
            ("Xcode", 430_000_000), ("Swift", 420_000_000), ("SwiftUI", 410_000_000), ("Python", 400_000_000),
            ("Java", 390_000_000), ("Rust", 380_000_000), ("React", 370_000_000), ("Vue", 360_000_000),
            ("Node", 350_000_000), ("Docker", 340_000_000), ("Git", 330_000_000), ("SSH", 320_000_000),
            ("SQL", 310_000_000), ("JSON", 300_000_000), ("HTML", 290_000_000), ("CSS", 280_000_000),
            ("HTTP", 270_000_000), ("HTTPS", 260_000_000), ("DNS", 250_000_000), ("VSCode", 240_000_000),
            ("TypeScript", 230_000_000), ("JavaScript", 220_000_000), ("Claude", 210_000_000), ("Gemini", 205_000_000),
            ("Alipay", 200_000_000), ("Bilibili", 195_000_000), ("TikTok", 190_000_000), ("YouTube", 185_000_000),
            ("Twitter", 180_000_000), ("Instagram", 175_000_000), ("WhatsApp", 170_000_000), ("Telegram", 165_000_000),
            ("Notion", 160_000_000), ("Figma", 155_000_000), ("Slack", 150_000_000), ("Zoom", 145_000_000),
            ("Excel", 140_000_000), ("Word", 135_000_000), ("CEO", 130_000_000), ("CTO", 125_000_000),
            ("PM", 120_000_000), ("HR", 115_000_000), ("PR", 110_000_000), ("KPI", 105_000_000),
            ("OKR", 100_000_000), ("FAQ", 95_000_000), ("DIY", 90_000_000), ("NBA", 85_000_000),
            ("ATM", 80_000_000), ("HDMI", 75_000_000), ("SSD", 70_000_000), ("RAM", 65_000_000),
            ("OLED", 60_000_000), ("HDR", 55_000_000), ("FPS", 50_000_000), ("RGB", 48_000_000),
            ("PNG", 46_000_000), ("JPG", 44_000_000), ("GIF", 42_000_000), ("ZIP", 40_000_000),
            ("PC", 38_000_000), ("TV", 36_000_000), ("DM", 34_000_000), ("ASAP", 32_000_000),
            ("BTW", 30_000_000), ("FYI", 28_000_000), ("LOL", 26_000_000), ("OMG", 24_000_000),
            ("GG", 22_000_000), ("bug", 180_000_000), ("TODO", 20_000_000), ("README", 18_000_000),
        ]
        var seen = Set<String>()
        var result: [CuratedEntry] = []
        for (display, weight) in items {
            let lower = display.lowercased()
            guard seen.insert(lower).inserted,
                  let key = SymSpell.encodeT9Key(lower.utf8) else { continue }
            result.append(CuratedEntry(lower: lower, display: display, weight: weight, t9Key: key))
        }
        return result
    }()

    private static let curatedByLower: [String: CuratedEntry] = Dictionary(
        uniqueKeysWithValues: curatedEntries.map { ($0.lower, $0) }
    )

    private static let curatedByT9: [UInt64: [CuratedEntry]] = {
        var map: [UInt64: [CuratedEntry]] = [:]
        for entry in curatedEntries {
            map[entry.t9Key, default: []].append(entry)
        }
        return map
    }()

    private final class T9IndexBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: [(key: UInt64, id: Int32)]?

        func getOrBuild() -> [(key: UInt64, id: Int32)] {
            lock.lock()
            if let cached {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let built = SymSpell.english?.buildT9Index(minCount: 500_000) ?? []

            lock.lock()
            defer { lock.unlock() }
            if let existing = cached {
                return existing
            }
            cached = built
            return built
        }

        func release() {
            lock.lock()
            cached = nil
            lock.unlock()
        }
    }

    private static let t9IndexBox = T9IndexBox()
    private static var t9Index: [(key: UInt64, id: Int32)] { t9IndexBox.getOrBuild() }

    /// Warms up the T9 English index off the main thread when entering T9 mode with mixed input enabled.
    public static func prepareT9Index() {
        _ = t9Index
    }

    /// Releases the heap-allocated T9 English index under memory pressure.
    public static func releaseMemory() {
        t9IndexBox.release()
    }

    /// Warms up the memory-mapped English dictionary off the main thread for 26-key mixed input / English typing.
    public static func preparePinyinIndex() {
        _ = SymSpell.english
        _ = curatedByLower
    }

    /// Looks up English candidates for a 26-key full-pinyin raw ASCII string.
    public static func pinyinMatches(for raw: String, limit: Int = 3) -> [(text: String, isExact: Bool)] {
        guard limit > 0, (2...24).contains(raw.utf8.count),
              raw.utf8.allSatisfy({ (97...122).contains($0) }) else { return [] }

        var scored: [(text: String, lower: String, isExact: Bool, score: Int)] = []
        var seen = Set<String>()

        // 1. Curated exact match (proper-cased, e.g. iOS, OK, AI, WiFi, WeChat)
        if let entry = curatedByLower[raw] {
            seen.insert(entry.display)
            scored.append((entry.display, entry.lower, true, entry.weight + 1_000_000_000))
            if entry.display != entry.lower, seen.insert(entry.lower).inserted {
                scored.append((entry.lower, entry.lower, true, entry.weight))
            }
        }

        // 2. SymSpell dictionary lookup
        if let dict = SymSpell.english {
            if raw.utf8.count == 2 {
                if let freq = dict.exactFrequency(of: raw), freq >= 10_000_000,
                   seen.insert(raw).inserted {
                    scored.append((raw, raw, true, freq))
                }
            } else {
                let matches = dict.prefixMatches(for: raw, limit: limit + 3)
                for match in matches {
                    let isExact = (match.term == raw)
                    // Require meaningful frequency for prefix completions so rare words don't clutter candidates.
                    if !isExact && match.count < 5_000_000 { continue }
                    let display = curatedByLower[match.term]?.display ?? match.term
                    guard seen.insert(display).inserted else { continue }
                    scored.append((display, match.term, isExact, match.count + (isExact ? 500_000_000 : 0)))
                }
            }
        }

        // 3. Curated prefix completions (for length >= 3, e.g. "iph" -> "iPhone", "wec" -> "WeChat")
        if raw.utf8.count >= 3 {
            for entry in curatedEntries where entry.lower != raw && entry.lower.hasPrefix(raw) {
                guard seen.insert(entry.display).inserted else { continue }
                scored.append((entry.display, entry.lower, false, entry.weight))
            }
        }

        scored.sort {
            if $0.isExact != $1.isExact { return $0.isExact }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.text < $1.text
        }
        return scored.prefix(limit).map { ($0.text, $0.isExact) }
    }

    /// Looks up exact English candidates for a T9 digit string (`2-9`).
    public static func t9Matches(for digits: String, limit: Int = 2) -> [String] {
        guard limit > 0, (2...16).contains(digits.utf8.count),
              let targetKey = SymSpell.encodeT9Key(digits.utf8) else { return [] }

        var scored: [(text: String, score: Int)] = []
        var seen = Set<String>()

        if let curated = curatedByT9[targetKey] {
            for entry in curated where seen.insert(entry.display).inserted {
                scored.append((entry.display, entry.weight + 1_000_000_000))
            }
        }

        if let dict = SymSpell.english {
            let index = t9Index
            var low = 0, high = index.count
            while low < high {
                let mid = (low + high) / 2
                if index[mid].key < targetKey { low = mid + 1 } else { high = mid }
            }
            var i = low
            while i < index.count && index[i].key == targetKey {
                let (word, count) = dict.wordAndCount(for: index[i].id)
                // Require higher frequency for 2-letter T9 words to avoid obscure 2-letter noise.
                if digits.utf8.count > 2 || count >= 30_000_000 {
                    let display = curatedByLower[word]?.display ?? word
                    if seen.insert(display).inserted {
                        scored.append((display, count))
                    }
                }
                i += 1
            }
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.text < $1.text
        }
        return scored.prefix(limit).map(\.text)
    }
    private static let mandarinSyllables: Set<String> = Set(T9PinyinSession.allMandarinSyllables)

    static func isValidMandarinSyllable(_ raw: String) -> Bool {
        mandarinSyllables.contains(raw)
    }
}

public extension CompositionState {
    /// Merges local English candidates into a 26-key full-pinyin composition when mixed input is enabled.
    /// Avoids displacing the #2 Chinese candidate when the input is a valid Mandarin syllable or only
    /// produces English prefix completions.
    func mergingMixedEnglishForPinyin(enabled: Bool) -> CompositionState {
        guard enabled, committedText == nil, isComposing else { return self }
        // Skip partial selections (when preedit already contains committed Chinese characters).
        guard !preedit.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return self }
        let raw = preedit
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
            .lowercased()
        let conflictsWithMandarin = MixedEnglishMatcher.isValidMandarinSyllable(raw)
        let maxCount = conflictsWithMandarin ? 1 : 2
        let matches = MixedEnglishMatcher.pinyinMatches(for: raw, limit: maxCount)
        guard !matches.isEmpty else { return self }

        let existing = Set(candidates.map(\.text))
        let fresh = matches.filter { !existing.contains($0.text) }
        guard !fresh.isEmpty else { return self }

        let hasExactMatch = fresh.first?.isExact == true
        let englishCandidates = fresh.enumerated().map { offset, match in
            Candidate(index: Candidate.mixedEnglishBaseIndex - offset, text: match.text)
        }

        var merged = candidates
        let preferredSlot: Int
        if !conflictsWithMandarin && hasExactMatch {
            preferredSlot = 1
        } else if hasExactMatch {
            preferredSlot = 2
        } else {
            preferredSlot = 3
        }
        merged.insert(contentsOf: englishCandidates, at: min(preferredSlot, merged.count))
        return CompositionState(
            preedit: preedit,
            committedText: committedText,
            candidates: merged,
            hasMoreCandidates: hasMoreCandidates
        )
    }

    /// Merges local English candidates into a T9 composition when mixed input is enabled.
    /// Keeps the #2 slot for Chinese when Rime's top candidate already covers all typed digits.
    func mergingMixedEnglishForT9(digits: String, hasLockedSegments: Bool, enabled: Bool) -> CompositionState {
        guard enabled, committedText == nil, isComposing,
              !hasLockedSegments, !digits.contains("'") else { return self }
        let matches = MixedEnglishMatcher.t9Matches(for: digits, limit: 1)
        guard !matches.isEmpty else { return self }

        let existing = Set(candidates.map(\.text))
        let fresh = matches.filter { !existing.contains($0) }
        guard !fresh.isEmpty else { return self }

        let englishCandidates = fresh.enumerated().map { offset, word in
            Candidate(index: Candidate.mixedEnglishBaseIndex - offset, text: word)
        }

        let primaryCoversAllDigits: Bool = {
            guard let reading = candidates.first?.comment, !reading.isEmpty else { return false }
            let readingDigits = reading.split(separator: " ")
                .map { T9PinyinSession.digits(for: String($0)) }
                .joined()
            return readingDigits == digits
        }()

        var merged = candidates
        let preferredSlot = primaryCoversAllDigits ? 2 : 1
        merged.insert(contentsOf: englishCandidates, at: min(preferredSlot, merged.count))
        return CompositionState(
            preedit: preedit,
            committedText: committedText,
            candidates: merged,
            hasMoreCandidates: hasMoreCandidates
        )
    }
}
