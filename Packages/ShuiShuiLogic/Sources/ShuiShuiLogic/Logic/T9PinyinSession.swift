import Foundation

/// A user-locked T9 syllable segment (e.g. digits "64" locked to pinyin "mi").
public struct T9LockedSegment: Equatable, Sendable {
    public let digits: String
    public let pinyin: String

    public init(digits: String, pinyin: String) {
        self.digits = digits
        self.pinyin = pinyin
    }
}

/// An item shown in the left-column vertical pinyin sidebar while composing in T9 mode.
public struct T9SyllableCandidate: Equatable, Hashable, Sendable {
    public let pinyin: String
    public let digits: String
    public let isSelected: Bool

    public init(pinyin: String, digits: String, isSelected: Bool = false) {
        self.pinyin = pinyin
        self.digits = digits
        self.isSelected = isSelected
    }
}

/// Pure-Swift T9 pinyin segmentation, syllable locking, auto-advancing, and smooth backspace engine.
public final class T9PinyinSession {
    public private(set) var lockedSegments: [T9LockedSegment] = []
    public private(set) var unlockedInput: String = ""
    private var lockedTrailingSeparators: [Bool] = []

    public init() {}

    public var isEmpty: Bool {
        lockedSegments.isEmpty && unlockedInput.isEmpty
    }

    public func reset() {
        lockedSegments.removeAll()
        lockedTrailingSeparators.removeAll()
        unlockedInput = ""
    }

    public func appendDigit(_ digit: Character) {
        guard ("2"..."9").contains(digit) else { return }
        unlockedInput.append(digit)
    }

    public func appendSegmentSeparator() {
        guard !unlockedInput.isEmpty, unlockedInput.last != "'" else { return }
        unlockedInput.append("'")
    }

    /// Returns the exact ASCII query string to feed into Rime's `shuishui_t9` schema
    /// (which supports mixed locked lowercase pinyin and unlocked T9 digits, e.g. `mi'426`).
    public func rimeQueryString() -> String {
        var parts = lockedSegments.map(\.pinyin)
        let trimmedUnlocked = unlockedInput.drop(while: { $0 == "'" })
        if !trimmedUnlocked.isEmpty {
            parts.append(String(trimmedUnlocked))
        }
        return parts.joined(separator: "'")
    }

    /// Returns human-readable segmented pinyin for the top bar (never raw digits).
    public func displayPreedit(candidateReading: String? = nil) -> String {
        var tokens: [String] = lockedSegments.map(\.pinyin)
        let chunks = unlockedInput.split(separator: "'")
        if !chunks.isEmpty {
            let reading = candidateReading.flatMap { matchingReading($0, for: chunks) }
            let displays = reading ?? chunks.map {
                Self.bestPinyinSegmentation(for: String($0)).joined(separator: " ")
            }
            tokens.append(displays.joined(separator: "'"))
        }
        return tokens.joined(separator: " ")
    }

    // Rime may offer a completion or a shorter prefix. Only use a reading that
    // covers the exact keys and respects both locked syllables and manual splits.
    func matchingReading(_ hint: String, for chunks: [Substring]) -> [String]? {
        var syllables = hint.split(separator: " ").makeIterator()
        for segment in lockedSegments {
            guard let syllable = syllables.next(), syllable == segment.pinyin else { return nil }
        }
        var displays: [String] = []
        for var chunk in chunks {
            var words: [Substring] = []
            while !chunk.isEmpty {
                guard let syllable = syllables.next(),
                      syllable.allSatisfy({ Self.letterToDigit[$0] != nil }) else { return nil }
                let digits = Self.digits(for: String(syllable))
                guard chunk.hasPrefix(digits) else { return nil }
                chunk = chunk.dropFirst(digits.count)
                words.append(syllable)
            }
            displays.append(words.joined(separator: " "))
        }
        return syllables.next() == nil ? displays : nil
    }

    /// Returns vertical left-column candidate pinyin options for the current active segment.
    public func sidebarCandidates() -> [T9SyllableCandidate] {
        let trimmed = String(unlockedInput.drop(while: { $0 == "'" }))

        // Case 1: There are unlocked digits -> show candidate syllables for the leading unlocked chunk.
        if !trimmed.isEmpty {
            let chunk = String(trimmed.prefix(while: { $0 != "'" }))
            guard !chunk.isEmpty else { return [] }
            return Self.candidatesForPrefix(of: chunk)
        }

        // Case 2: All digits are locked -> show the last locked segment's alternatives with current selection highlighted.
        guard let last = lockedSegments.last else { return [] }
        let options = Self.candidatesForExact(digits: last.digits)
        if options.isEmpty {
            return [T9SyllableCandidate(pinyin: last.pinyin, digits: last.digits, isSelected: true)]
        }
        return options.map { syl in
            T9SyllableCandidate(pinyin: syl, digits: last.digits, isSelected: syl == last.pinyin)
        }
    }

    /// Handles tapping a syllable in the left-column pinyin sidebar:
    /// - If unlocked digits remain: locks the chosen prefix and auto-advances to the remaining digits.
    /// - If all digits were already locked: tapping the highlighted syllable unlocks it; tapping another replaces it.
    public func selectSidebarCandidate(_ candidate: T9SyllableCandidate) {
        let trimmed = String(unlockedInput.drop(while: { $0 == "'" }))

        if trimmed.isEmpty {
            guard let last = lockedSegments.last else { return }
            if candidate.isSelected {
                // Toggle off lock -> restore digits so user can re-pick or backspace
                lockedSegments.removeLast()
                _ = lockedTrailingSeparators.popLast()
                unlockedInput = last.digits
            } else {
                lockedSegments[lockedSegments.count - 1] = T9LockedSegment(
                    digits: last.digits,
                    pinyin: candidate.pinyin
                )
            }
            return
        }

        let consumeCount = min(candidate.digits.count, trimmed.count)
        guard consumeCount > 0 else { return }
        let consumedDigits = String(trimmed.prefix(consumeCount))
        let afterConsumed = trimmed.dropFirst(consumeCount)
        let hadSeparator = afterConsumed.first == "'"
        let remainder = afterConsumed.drop(while: { $0 == "'" })
        lockedSegments.append(T9LockedSegment(digits: consumedDigits, pinyin: candidate.pinyin))
        lockedTrailingSeparators.append(hadSeparator && !remainder.isEmpty)
        unlockedInput = String(remainder)
    }

    /// Backspace always unlocks the most recently locked syllable first (restoring its digits
    /// in front of any remaining unlocked digits), and deletes trailing unlocked digits only
    /// when no locked syllables remain.
    /// Returns `true` if the session still has active input.
    @discardableResult
    public func backspace() -> Bool {
        if let last = lockedSegments.popLast() {
            let hadSeparator = lockedTrailingSeparators.popLast() ?? false
            if hadSeparator && !unlockedInput.isEmpty && unlockedInput.first != "'" {
                unlockedInput = last.digits + "'" + unlockedInput
            } else {
                unlockedInput = last.digits + unlockedInput
            }
            return !isEmpty
        }
        if !unlockedInput.isEmpty {
            unlockedInput.removeLast()
            return !isEmpty
        }
        return false
    }

    /// Re-synchronizes session after Rime commits a partial candidate and leaves a remaining preedit.
    public func syncAfterRimePartialCommit(remainingRimePreedit: String) {
        let cleaned = remainingRimePreedit
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        if cleaned.isEmpty {
            reset()
            return
        }

        // Parse remaining Rime preedit (mix of lowercase pinyin segments and digit segments)
        lockedSegments.removeAll()
        lockedTrailingSeparators.removeAll()
        var pendingUnlocked: [String] = []
        let parts = cleaned.split(separator: "'", omittingEmptySubsequences: true)
        for part in parts {
            let s = String(part)
            if s.allSatisfy({ ("a"..."z").contains($0) }) {
                if pendingUnlocked.isEmpty {
                    lockedSegments.append(T9LockedSegment(digits: Self.digits(for: s), pinyin: s))
                    lockedTrailingSeparators.append(false)
                } else {
                    pendingUnlocked.append(Self.digits(for: s))
                }
            } else {
                let digitOnly = String(s.filter { ("2"..."9").contains($0) })
                if !digitOnly.isEmpty {
                    pendingUnlocked.append(digitOnly)
                }
            }
        }
        unlockedInput = pendingUnlocked.joined(separator: "'")
    }

    // MARK: - Static Mandarin Pinyin & T9 Mapping Tables

    public static func digits(for pinyin: String) -> String {
        var out = ""
        out.reserveCapacity(pinyin.count)
        for ch in pinyin.lowercased() {
            if let d = letterToDigit[ch] {
                out.append(d)
            }
        }
        return out
    }

    private static let letterToDigit: [Character: Character] = [
        "a": "2", "b": "2", "c": "2",
        "d": "3", "e": "3", "f": "3",
        "g": "4", "h": "4", "i": "4",
        "j": "5", "k": "5", "l": "5",
        "m": "6", "n": "6", "o": "6",
        "p": "7", "q": "7", "r": "7", "s": "7",
        "t": "8", "u": "8", "v": "8",
        "w": "9", "x": "9", "y": "9", "z": "9",
    ]

    /// Preferred single-letter fallbacks per digit (ordered by Mandarin initial frequency).
    private static let digitSingleLetters: [Character: [String]] = [
        "2": ["c", "b", "a"],
        "3": ["d", "f", "e"],
        "4": ["g", "h", "i"],
        "5": ["j", "l", "k"],
        "6": ["n", "m", "o"],
        "7": ["s", "q", "r", "p"],
        "8": ["t", "u", "v"],
        "9": ["z", "y", "w", "x"],
    ]

    /// Complete standard Mandarin pinyin syllables (410+ valid syllables).
    static let allMandarinSyllables: [String] = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lve",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
    ]

    /// High-frequency Mandarin syllables ranked first so common syllables (ni, hao, wo, shi, de...) win ties.
    private static let frequencyRank: [String: Int] = {
        let ordered: [String] = [
            "de", "shi", "yi", "bu", "le", "wo", "ni", "zhe", "you", "ta",
            "zai", "ren", "he", "ge", "jiu", "shuo", "hao", "dao", "yao", "hui",
            "ke", "neng", "wei", "zhong", "guo", "men", "zi", "zhi", "qi", "qu",
            "lai", "xiang", "kan", "mei", "duo", "da", "xiao", "shang", "xia", "tian",
            "nian", "shi", "ji", "fa", "she", "xing", "cheng", "gong", "zuo", "dian",
            "hua", "xin", "ming", "ben", "ru", "shu", "shui", "xian", "xi", "an",
            "gao", "han", "gan", "mi", "ma", "na", "ba", "ma", "ne", "a",
            "ai", "er", "wu", "yu", "li", "di", "ti", "tu", "du", "lu",
            "zhu", "chu", "shu", "su", "zu", "cu", "fu", "mu", "nu", "gu",
            "hu", "ku", "pu", "ru", "bo", "mo", "fo", "po", "ge", "me",
            "ze", "ce", "se", "re", "te", "le", "bi", "pi", "ji", "si",
            "ci", "ri", "chi", "bai", "dai", "gai", "hai", "kai", "lai", "mai",
            "nai", "pai", "sai", "tai", "wai", "zai", "chai", "shai", "zhai",
            "ban", "can", "dan", "fan", "gan", "han", "kan", "lan", "man", "nan",
            "pan", "ran", "san", "tan", "wan", "yan", "zan", "chan", "shan", "zhan",
            "bang", "cang", "dang", "fang", "gang", "hang", "kang", "lang", "mang", "nang",
            "pang", "rang", "sang", "tang", "wang", "yang", "zang", "chang", "shang", "zhang",
            "bao", "cao", "dao", "gao", "hao", "kao", "lao", "mao", "nao", "pao",
            "rao", "sao", "tao", "yao", "zao", "chao", "shao", "zhao",
            "bei", "fei", "gei", "hei", "lei", "mei", "nei", "pei", "wei", "zei",
            "ben", "fen", "gen", "hen", "ken", "men", "nen", "pen", "ren", "sen", "wen", "zen", "chen", "shen", "zhen",
            "beng", "ceng", "deng", "feng", "geng", "heng", "keng", "leng", "meng", "neng", "peng", "reng", "seng", "teng", "weng", "zeng", "cheng", "sheng", "zheng",
            "bian", "dian", "jian", "lian", "mian", "nian", "pian", "qian", "tian", "xian",
            "biao", "diao", "jiao", "liao", "miao", "niao", "piao", "qiao", "tiao", "xiao",
            "bie", "die", "jie", "lie", "mie", "nie", "pie", "qie", "tie", "xie",
            "bin", "jin", "lin", "min", "nin", "pin", "qin", "xin", "yin",
            "bing", "ding", "jing", "ling", "ming", "ning", "ping", "qing", "ting", "xing", "ying",
            "dong", "gong", "hong", "kong", "long", "nong", "rong", "song", "tong", "yong", "zong", "chong", "zhong",
            "dou", "gou", "hou", "kou", "lou", "mou", "pou", "rou", "sou", "tou", "you", "zou", "chou", "shou", "zhou",
            "dui", "gui", "hui", "kui", "rui", "sui", "tui", "zui", "chui", "shui", "zhui",
            "dun", "gun", "hun", "kun", "lun", "run", "sun", "tun", "xun", "yun", "zun", "chun", "shun", "zhun",
            "duo", "guo", "huo", "kuo", "luo", "nuo", "ruo", "suo", "tuo", "zuo", "chuo", "shuo", "zhuo",
            "jia", "lia", "qia", "xia", "ya", "gua", "hua", "kua", "shua", "zhua",
            "jiang", "liang", "niang", "qiang", "xiang", "guang", "huang", "kuang", "shuang", "zhuang",
            "jiu", "liu", "miu", "niu", "qiu", "xiu", "diu",
            "ju", "qu", "xu", "lv", "nv",
            "juan", "quan", "xuan", "yuan", "duan", "guan", "huan", "kuan", "luan", "nuan", "ruan", "suan", "tuan", "zuan", "chuan", "shuan", "zhuan",
            "jue", "que", "xue", "yue", "lue", "nue",
            "jun", "qun",
            "ou", "ao", "ang", "eng", "en", "ei", "o", "e", "yo",
        ]
        var map: [String: Int] = [:]
        for (idx, syl) in ordered.enumerated() where map[syl] == nil {
            map[syl] = ordered.count - idx
        }
        return map
    }()

    private static let digitToSyllables: [String: [String]] = {
        var map: [String: [String]] = [:]
        for syl in allMandarinSyllables {
            let d = digits(for: syl)
            map[d, default: []].append(syl)
        }
        for (k, list) in map {
            map[k] = list.sorted { a, b in
                let ra = frequencyRank[a] ?? 0
                let rb = frequencyRank[b] ?? 0
                if ra != rb { return ra > rb }
                return a < b
            }
        }
        return map
    }()

    private static func syllableWeight(_ syl: String) -> Int {
        let base = frequencyRank[syl] ?? 1
        // Quadratic in length so fewer, longer valid syllables (e.g. "hao") strictly beat fragmented splits ("g a o").
        return syl.count * syl.count * 400 + base
    }

    /// DP segmentation of a pure digit chunk (`2-9`) into the best Mandarin pinyin sequence.
    static func bestPinyinSegmentation(for digitsChunk: String) -> [String] {
        let chars = Array(digitsChunk)
        let n = chars.count
        guard n > 0 else { return [] }

        // dpScore[i] = best score for prefix chars[0..<i], dpTokens[i] = best token sequence
        var dpScore = Array(repeating: Int.min / 4, count: n + 1)
        var dpTokens = Array(repeating: [String](), count: n + 1)
        dpScore[0] = 0

        for i in 0..<n {
            guard dpScore[i] > Int.min / 8 else { continue }
            let maxLen = min(6, n - i)
            var matchedFull = false

            for len in 1...maxLen {
                let sub = String(chars[i..<(i + len)])
                if let bestSyl = digitToSyllables[sub]?.first {
                    matchedFull = true
                    // Prefer longer complete syllables & higher frequency
                    let score = dpScore[i] + syllableWeight(bestSyl)
                    if score > dpScore[i + len] {
                        dpScore[i + len] = score
                        dpTokens[i + len] = dpTokens[i] + [bestSyl]
                    }
                }
            }

            // Always allow single-letter initial fallback (e.g. partial typing "zh" or "h") with lower score
            let ch = chars[i]
            if let fallback = digitSingleLetters[ch]?.first {
                let fallbackScore = dpScore[i] + (matchedFull ? 50 : 120)
                if fallbackScore > dpScore[i + 1] {
                    dpScore[i + 1] = fallbackScore
                    dpTokens[i + 1] = dpTokens[i] + [fallback]
                }
            }
        }

        return dpTokens[n]
    }

    private static func candidatesForExact(digits: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        if let exact = digitToSyllables[digits] {
            for s in exact where seen.insert(s).inserted {
                result.append(s)
            }
        }
        if digits.count == 1, let ch = digits.first, let singles = digitSingleLetters[ch] {
            for s in singles where seen.insert(s).inserted {
                result.append(s)
            }
        }
        return result
    }

    /// Returns candidate syllables for prefixes of `chunk` ordered by:
    /// 1. Longest valid full Mandarin syllables first (favoring prefixes that leave a valid segmentation),
    /// 2. Shorter valid full syllables,
    /// 3. Single-letter initials for the first digit (so users can always pick an initial abbreviation).
    private static func candidatesForPrefix(of chunk: String) -> [T9SyllableCandidate] {
        let chars = Array(chunk)
        let maxLen = min(6, chars.count)
        var result: [T9SyllableCandidate] = []
        var seen = Set<String>()

        // Full Mandarin syllables from longest prefix down to 1
        for len in stride(from: maxLen, through: 1, by: -1) {
            let prefix = String(chars[0..<len])
            if let syllables = digitToSyllables[prefix] {
                for syl in syllables where seen.insert(syl).inserted {
                    result.append(T9SyllableCandidate(pinyin: syl, digits: prefix, isSelected: false))
                }
            }
        }

        // Single-letter initials for the first digit (if not already present as a 1-letter vowel syllable)
        if let firstChar = chars.first, let singles = digitSingleLetters[firstChar] {
            let firstStr = String(firstChar)
            for letter in singles where seen.insert(letter).inserted {
                result.append(T9SyllableCandidate(pinyin: letter, digits: firstStr, isSelected: false))
            }
        }

        return result
    }
}
