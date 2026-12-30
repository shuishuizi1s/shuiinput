import Foundation

public extension Candidate {
    fileprivate static let contactLexiconBaseIndex = -8500

    var isContactLexicon: Bool {
        (Self.contactLexiconBaseIndex - 9 ... Self.contactLexiconBaseIndex).contains(index)
    }
}

/// Raw name fields extracted from a contact record (e.g. `CNContact`) for pure-Swift normalization.
public struct ContactRawRecord: Equatable, Sendable {
    public let familyName: String
    public let givenName: String
    public let middleName: String
    public let nickname: String
    public let phoneticFamilyName: String
    public let phoneticGivenName: String

    public init(
        familyName: String = "",
        givenName: String = "",
        middleName: String = "",
        nickname: String = "",
        phoneticFamilyName: String = "",
        phoneticGivenName: String = ""
    ) {
        self.familyName = familyName
        self.givenName = givenName
        self.middleName = middleName
        self.nickname = nickname
        self.phoneticFamilyName = phoneticFamilyName
        self.phoneticGivenName = phoneticGivenName
    }
}

/// A normalized Chinese contact name entry with precomputed Pinyin and T9 lookup keys.
public struct ContactLexiconEntry: Equatable, Hashable, Codable, Sendable {
    public let name: String
    /// Space-separated lowercase pinyin syllables, e.g. `"zhang wei"`.
    public let reading: String
    public let fullPinyin: String
    public let initials: String
    public let t9FullDigits: String
    public let t9InitialDigits: String

    public init(name: String, syllables: [String]) {
        let normalizedSyllables = syllables.map { $0.lowercased() }.filter { !$0.isEmpty }
        self.name = name
        self.reading = normalizedSyllables.joined(separator: " ")
        let full = normalizedSyllables.joined()
        self.fullPinyin = full
        let abbr = String(normalizedSyllables.compactMap(\.first))
        self.initials = abbr
        self.t9FullDigits = ContactNameNormalizer.t9Digits(for: full)
        self.t9InitialDigits = ContactNameNormalizer.t9Digits(for: abbr)
    }
}

/// Pure-Swift contact name cleaner and Mandarin Pinyin converter with polyphone surname correction.
public enum ContactNameNormalizer {
    private static let compoundSurnames: [String: [String]] = [
        "单于": ["chan", "yu"],
        "尉迟": ["yu", "chi"],
        "万俟": ["mo", "qi"],
        "长孙": ["zhang", "sun"],
        "令狐": ["ling", "hu"],
        "欧阳": ["ou", "yang"],
        "上官": ["shang", "guan"],
        "司徒": ["si", "tu"],
        "诸葛": ["zhu", "ge"],
        "皇甫": ["huang", "fu"],
        "司马": ["si", "ma"],
        "慕容": ["mu", "rong"],
        "宇文": ["yu", "wen"],
        "拓跋": ["tuo", "ba"],
        "澹台": ["tan", "tai"],
        "夏侯": ["xia", "hou"],
        "闾丘": ["lv", "qiu"],
    ]

    private static let polyphoneSurnames: [Character: String] = [
        "单": "shan",
        "区": "ou",
        "仇": "qiu",
        "解": "xie",
        "查": "zha",
        "曾": "zeng",
        "任": "ren",
        "华": "hua",
        "缪": "miao",
        "朴": "piao",
        "乐": "yue",
        "盖": "ge",
        "翟": "zhai",
        "冼": "xian",
        "秘": "bi",
        "繁": "po",
        "折": "she",
        "褚": "chu",
        "覃": "qin",
        "宁": "ning",
        "都": "du",
        "种": "chong",
        "乜": "nie",
        "过": "guo",
        "纪": "ji",
        "员": "yun",
        "阚": "kan",
        "柏": "bai",
        "盛": "sheng",
        "费": "fei",
        "葛": "ge",
        "贾": "jia",
        "尉": "yu",
        "万": "wan",
        "燕": "yan",
        "叶": "ye",
        "沈": "shen",
        "於": "yu",
        "隗": "kui",
        "曲": "qu",
        "那": "na",
        "阿": "a",
        "陆": "lu",
        "吕": "lv",
    ]

    /// Extracts deduplicated, sorted Chinese contact entries from raw contact records.
    public static func buildEntries(from records: [ContactRawRecord], limit: Int = ContactLexiconStore.maxEntries) -> [ContactLexiconEntry] {
        var seen = Set<String>()
        var result: [ContactLexiconEntry] = []
        result.reserveCapacity(min(records.count, limit))

        for record in records {
            let family = record.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let middle = record.middleName.trimmingCharacters(in: .whitespacesAndNewlines)
            let given = record.givenName.trimmingCharacters(in: .whitespacesAndNewlines)

            let combined: String
            if containsIdeograph(family) || containsIdeograph(given) || containsIdeograph(middle) {
                combined = family + middle + given
            } else {
                combined = [family, middle, given].filter { !$0.isEmpty }.joined(separator: " ")
            }

            if let cleaned = cleanChineseName(combined),
               seen.insert(cleaned).inserted,
               let entry = makeEntry(
                   name: cleaned,
                   phoneticFamily: record.phoneticFamilyName,
                   phoneticGiven: record.phoneticGivenName
               ) {
                result.append(entry)
                if result.count >= limit { break }
            }

            let nickname = record.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nickname.isEmpty,
               let cleanedNick = cleanChineseName(nickname),
               seen.insert(cleanedNick).inserted,
               let entry = makeEntry(name: cleanedNick, phoneticFamily: "", phoneticGiven: "") {
                result.append(entry)
                if result.count >= limit { break }
            }
        }

        result.sort {
            if $0.fullPinyin != $1.fullPinyin {
                return $0.fullPinyin < $1.fullPinyin
            }
            return $0.name < $1.name
        }
        return result
    }

    /// Strips parenthetical notes, punctuation, digits, and non-CJK annotations, returning a
    /// clean 2–6 character Chinese name or `nil` if the input is not a valid Chinese name.
    public static func cleanChineseName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withoutBrackets = stripBracketedNotes(trimmed)
        let separators = CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: "-_/|,，.。:：·•~～@#")
        )
        let tokens = withoutBrackets.components(separatedBy: separators).filter { !$0.isEmpty }
        guard let firstCJKToken = tokens.first(where: { containsIdeograph($0) }) else {
            return nil
        }

        let ideographs = String(firstCJKToken.unicodeScalars.filter { $0.properties.isIdeographic })
        guard (2...6).contains(ideographs.count) else { return nil }
        return ideographs
    }

    /// Converts a clean Chinese name into a `ContactLexiconEntry`, honoring explicit phonetic
    /// fields when they cleanly match the character count and otherwise applying surname rules.
    public static func makeEntry(
        name: String,
        phoneticFamily: String = "",
        phoneticGiven: String = ""
    ) -> ContactLexiconEntry? {
        let chars = Array(name)
        guard (2...6).contains(chars.count),
              chars.allSatisfy({ $0.unicodeScalars.allSatisfy(\.properties.isIdeographic) }) else {
            return nil
        }

        let phoneticTokens = parsePhoneticSyllables(phoneticFamily) + parsePhoneticSyllables(phoneticGiven)
        if phoneticTokens.count == chars.count {
            return ContactLexiconEntry(name: name, syllables: phoneticTokens)
        }

        var syllables: [String] = []
        syllables.reserveCapacity(chars.count)
        var index = 0

        if chars.count >= 2 {
            let prefix2 = String(chars[0...1])
            if let compound = compoundSurnames[prefix2] {
                syllables.append(contentsOf: compound)
                index = 2
            } else if let surnamePinyin = polyphoneSurnames[chars[0]] {
                syllables.append(surnamePinyin)
                index = 1
            }
        }

        while index < chars.count {
            guard let syl = pinyinSyllable(for: chars[index]) else { return nil }
            syllables.append(syl)
            index += 1
        }

        guard syllables.count == chars.count else { return nil }
        return ContactLexiconEntry(name: name, syllables: syllables)
    }

    /// Converts an ASCII pinyin string to T9 keypad digits (`2`–`9`).
    public static func t9Digits(for pinyin: String) -> String {
        var digits = ""
        digits.reserveCapacity(pinyin.utf8.count)
        for byte in pinyin.lowercased().utf8 {
            switch byte {
            case 97...99: digits.append("2")   // a b c
            case 100...102: digits.append("3") // d e f
            case 103...105: digits.append("4") // g h i
            case 106...108: digits.append("5") // j k l
            case 109...111: digits.append("6") // m n o
            case 112...115: digits.append("7") // p q r s
            case 116...118: digits.append("8") // t u v
            case 119...122: digits.append("9") // w x y z
            default: break
            }
        }
        return digits
    }

    private static func pinyinSyllable(for character: Character) -> String? {
        let source = String(character)
        guard let latin = source.applyingTransform(.mandarinToLatin, reverse: false) else {
            return nil
        }
        let withV = normalizeUmlautForPinyin(latin.lowercased())
        let stripped = withV.applyingTransform(.stripDiacritics, reverse: false) ?? withV
        let ascii = stripped.unicodeScalars.filter { $0.value >= 97 && $0.value <= 122 }
        let result = String(String.UnicodeScalarView(ascii))
        return result.isEmpty ? nil : result
    }

    /// Converts `lǖ/lǘ/lǚ/lǜ/lü` and `nǖ/nǘ/nǚ/nǜ/nü` to `lv`/`nv` before stripping diacritics,
    /// matching standard Chinese Pinyin input conventions.
    private static func normalizeUmlautForPinyin(_ latin: String) -> String {
        var out = ""
        out.reserveCapacity(latin.count)
        let chars = Array(latin)
        for (i, ch) in chars.enumerated() {
            let isUmlaut = ch == "ü" || ch == "ǖ" || ch == "ǘ" || ch == "ǚ" || ch == "ǜ"
            if isUmlaut, i > 0, (chars[i - 1] == "l" || chars[i - 1] == "n") {
                out.append("v")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func parsePhoneticSyllables(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let withV = normalizeUmlautForPinyin(trimmed.lowercased())
        let stripped = withV.applyingTransform(.stripDiacritics, reverse: false) ?? withV
        let parts = stripped.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        var syllables: [String] = []
        for part in parts {
            let ascii = String(part.unicodeScalars.filter { $0.value >= 97 && $0.value <= 122 })
            if !ascii.isEmpty {
                syllables.append(ascii)
            }
        }
        return syllables
    }

    private static func stripBracketedNotes(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var depth = 0
        for ch in text {
            switch ch {
            case "(", "（", "[", "【", "{", "「":
                depth += 1
            case ")", "）", "]", "】", "}", "」":
                if depth > 0 { depth -= 1 }
            default:
                if depth == 0 {
                    result.append(ch)
                }
            }
        }
        return result
    }

    private static func containsIdeograph(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: \.properties.isIdeographic)
    }
}

/// Offline store for imported contact names, shared between the iOS host app and keyboard
/// extension via App Group UserDefaults without any file locks.
public final class ContactLexiconStore {
    private enum Key {
        static let entries = "ss.local.contactLexicon.v1"
    }

    public static let maxEntries = 2_000

    private let defaults: UserDefaults
    private var cachedRawData: Data?
    private var cachedEntries: [ContactLexiconEntry] = []
    private var byFullPinyin: [String: [ContactLexiconEntry]] = [:]
    private var byInitials: [String: [ContactLexiconEntry]] = [:]
    private var byT9Full: [String: [ContactLexiconEntry]] = [:]
    private var byT9Initials: [String: [ContactLexiconEntry]] = [:]

    public init(defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults()) {
        self.defaults = defaults
    }

    public func allEntries() -> [ContactLexiconEntry] {
        reloadIfNeeded()
        return cachedEntries
    }

    public var count: Int {
        reloadIfNeeded()
        return cachedEntries.count
    }

    public func replaceAll(_ entries: [ContactLexiconEntry]) {
        var seen = Set<String>()
        var deduped: [ContactLexiconEntry] = []
        deduped.reserveCapacity(min(entries.count, Self.maxEntries))
        for entry in entries where seen.insert(entry.name).inserted {
            deduped.append(entry)
            if deduped.count >= Self.maxEntries { break }
        }
        save(deduped)
    }

    public func remove(_ entry: ContactLexiconEntry) {
        reloadIfNeeded()
        let updated = cachedEntries.filter { $0.name != entry.name }
        guard updated.count != cachedEntries.count else { return }
        save(updated)
    }

    public func clearAll() {
        defaults.removeObject(forKey: Key.entries)
        cachedRawData = nil
        cachedEntries = []
        byFullPinyin = [:]
        byInitials = [:]
        byT9Full = [:]
        byT9Initials = [:]
    }

    /// Matches contact names against a 26-key full-pinyin preedit string.
    public func pinyinMatches(
        for rawPreedit: String,
        limit: Int = 3
    ) -> [(entry: ContactLexiconEntry, isExactFull: Bool)] {
        guard limit > 0, !rawPreedit.isEmpty,
              !rawPreedit.unicodeScalars.contains(where: \.properties.isIdeographic) else {
            return []
        }
        let cleaned = rawPreedit
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
            .lowercased()
        guard (2...36).contains(cleaned.utf8.count),
              cleaned.utf8.allSatisfy({ (97...122).contains($0) }) else {
            return []
        }

        reloadIfNeeded()
        guard !cachedEntries.isEmpty else { return [] }

        var results: [(entry: ContactLexiconEntry, isExactFull: Bool)] = []
        var seen = Set<String>()

        if let exact = byFullPinyin[cleaned] {
            for entry in exact where seen.insert(entry.name).inserted {
                results.append((entry, true))
                if results.count >= limit { return results }
            }
        }

        if let abbr = byInitials[cleaned] {
            for entry in abbr where seen.insert(entry.name).inserted {
                results.append((entry, false))
                if results.count >= limit { return results }
            }
        }

        return results
    }

    /// Matches contact names against T9 digits (`2`–`9`), respecting any locked leading syllables.
    public func t9Matches(
        forDigits rawDigits: String,
        lockedPrefixes: [String] = [],
        limit: Int = 3
    ) -> [(entry: ContactLexiconEntry, isExactFull: Bool)] {
        let digits = String(rawDigits.filter { ("2"..."9").contains($0) })
        guard limit > 0, (2...36).contains(digits.count) else { return [] }

        reloadIfNeeded()
        guard !cachedEntries.isEmpty else { return [] }

        func matchesLocked(_ entry: ContactLexiconEntry) -> Bool {
            guard !lockedPrefixes.isEmpty else { return true }
            let parts = entry.reading.split(separator: " ").map(String.init)
            guard parts.count >= lockedPrefixes.count else { return false }
            return zip(lockedPrefixes, parts).allSatisfy(==)
        }

        var results: [(entry: ContactLexiconEntry, isExactFull: Bool)] = []
        var seen = Set<String>()

        if let exact = byT9Full[digits] {
            for entry in exact where matchesLocked(entry) && seen.insert(entry.name).inserted {
                results.append((entry, true))
                if results.count >= limit { return results }
            }
        }

        if lockedPrefixes.isEmpty, let abbr = byT9Initials[digits] {
            for entry in abbr where seen.insert(entry.name).inserted {
                results.append((entry, false))
                if results.count >= limit { return results }
            }
        }

        return results
    }

    private func reloadIfNeeded() {
        let raw = defaults.data(forKey: Key.entries)
        if raw == cachedRawData { return }
        cachedRawData = raw
        guard let raw,
              let decoded = try? JSONDecoder().decode([ContactLexiconEntry].self, from: raw) else {
            cachedEntries = []
            byFullPinyin = [:]
            byInitials = [:]
            byT9Full = [:]
            byT9Initials = [:]
            return
        }
        cachedEntries = decoded
        rebuildIndexes()
    }

    private func save(_ entries: [ContactLexiconEntry]) {
        cachedEntries = entries
        rebuildIndexes()
        if let encoded = try? JSONEncoder().encode(entries) {
            cachedRawData = encoded
            defaults.set(encoded, forKey: Key.entries)
        }
    }

    private func rebuildIndexes() {
        var fullMap: [String: [ContactLexiconEntry]] = [:]
        var abbrMap: [String: [ContactLexiconEntry]] = [:]
        var t9FullMap: [String: [ContactLexiconEntry]] = [:]
        var t9AbbrMap: [String: [ContactLexiconEntry]] = [:]

        for entry in cachedEntries {
            if !entry.fullPinyin.isEmpty {
                fullMap[entry.fullPinyin, default: []].append(entry)
            }
            if entry.initials.count >= 2 {
                abbrMap[entry.initials, default: []].append(entry)
            }
            if !entry.t9FullDigits.isEmpty {
                t9FullMap[entry.t9FullDigits, default: []].append(entry)
            }
            if entry.t9InitialDigits.count >= 2 {
                t9AbbrMap[entry.t9InitialDigits, default: []].append(entry)
            }
        }

        byFullPinyin = fullMap
        byInitials = abbrMap
        byT9Full = t9FullMap
        byT9Initials = t9AbbrMap
    }
}

public extension Array where Element == Candidate {
    /// Merges matching contact names into a candidate list while preserving existing Rime indices
    /// when a contact name already appears in the engine's results.
    func mergingContactMatches(
        _ matches: [(entry: ContactLexiconEntry, isExactFull: Bool)],
        codeLength: Int
    ) -> [Candidate] {
        guard !matches.isEmpty else { return self }

        var result = self
        var virtualOffset = 0
        var exactInsertCursor = 0
        var abbrInsertCursor = codeLength <= 2 ? Swift.min(2, result.count) : Swift.min(1, result.count)

        for match in matches {
            if let existingIdx = result.firstIndex(where: { $0.text == match.entry.name }) {
                if match.isExactFull && existingIdx > exactInsertCursor {
                    let existing = result.remove(at: existingIdx)
                    result.insert(existing, at: exactInsertCursor)
                    exactInsertCursor += 1
                    abbrInsertCursor = Swift.max(abbrInsertCursor, exactInsertCursor)
                }
                continue
            }

            let candidate = Candidate(
                index: Candidate.contactLexiconBaseIndex - virtualOffset,
                text: match.entry.name,
                comment: match.entry.reading
            )
            virtualOffset += 1

            if match.isExactFull {
                let target = Swift.min(exactInsertCursor, result.count)
                result.insert(candidate, at: target)
                exactInsertCursor += 1
                abbrInsertCursor = Swift.max(abbrInsertCursor + 1, exactInsertCursor)
            } else {
                let target = Swift.min(abbrInsertCursor, result.count)
                result.insert(candidate, at: target)
                abbrInsertCursor += 1
            }
        }

        return result
    }
}

public extension CompositionState {
    func mergingContactLexiconForPinyin(store: ContactLexiconStore) -> CompositionState {
        guard committedText == nil, isComposing else { return self }
        let cleanedLength = preedit
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "'", with: "")
            .count
        let matches = store.pinyinMatches(for: preedit)
        guard !matches.isEmpty else { return self }
        let merged = candidates.mergingContactMatches(matches, codeLength: cleanedLength)
        guard merged != candidates else { return self }
        return CompositionState(
            preedit: preedit,
            committedText: committedText,
            candidates: merged,
            hasMoreCandidates: hasMoreCandidates
        )
    }
}
