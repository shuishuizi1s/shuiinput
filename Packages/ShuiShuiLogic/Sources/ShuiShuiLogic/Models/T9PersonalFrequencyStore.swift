import Foundation

public extension Candidate {
    fileprivate static let t9LearnedBaseIndex = -9020
    var isT9Learned: Bool {
        (Self.t9LearnedBaseIndex - 2 ... Self.t9LearnedBaseIndex).contains(index)
    }
}

/// Lightweight dynamic frequency & user-lexicon store for T9 selections (covering native Rime
/// candidates, synthesized T9 sentences/abbreviations, single-char habits, and auto-synthesized
/// multi-step user phrases). Uses a dedicated file inside the App Group container (with seamless
/// migration from legacy UserDefaults) so capacity scales to 4,000 entries without UserDefaults bloat.
public final class T9PersonalFrequencyStore {
    private enum Key {
        static let legacyEntries = "ss.local.t9PersonalFreq.v1"
        static let fileName = "t9_personal_freq_v2.json"
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let digits: String
        public let text: String
        public let reading: String?
        public var count: Int
        public var lastSeq: Int
        public var score: Double
        public var lastUpdated: TimeInterval

        public init(
            digits: String,
            text: String,
            reading: String?,
            count: Int,
            lastSeq: Int,
            score: Double? = nil,
            lastUpdated: TimeInterval = Date().timeIntervalSince1970
        ) {
            self.digits = digits
            self.text = text
            self.reading = reading
            self.count = count
            self.lastSeq = lastSeq
            self.score = score ?? Double(count)
            self.lastUpdated = lastUpdated
        }

        private enum CodingKeys: String, CodingKey {
            case digits, text, reading, count, lastSeq, score, lastUpdated
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            digits = try c.decode(String.self, forKey: .digits)
            text = try c.decode(String.self, forKey: .text)
            reading = try c.decodeIfPresent(String.self, forKey: .reading)
            count = try c.decode(Int.self, forKey: .count)
            lastSeq = try c.decode(Int.self, forKey: .lastSeq)
            score = try c.decodeIfPresent(Double.self, forKey: .score) ?? Double(count)
            lastUpdated = try c.decodeIfPresent(TimeInterval.self, forKey: .lastUpdated) ?? 0
        }

        /// Recency-decayed score with a 30-day half-life so recent habits overtake stale ones.
        public func effectiveScore(now: TimeInterval = Date().timeIntervalSince1970) -> Double {
            guard lastUpdated > 0, now > lastUpdated else { return score }
            let ageDays = (now - lastUpdated) / 86_400.0
            let decay = pow(0.5, ageDays / 30.0)
            return score * decay
        }
    }

    private struct StoredData: Codable {
        var seq: Int
        var entries: [Entry]
    }

    public static let maxEntries = 4_000
    public static let maxLearnedTextLength = 5

    /// Validates that a personal lexicon entry is a genuine short word/phrase (1–5 chars) whose
    /// digit sequence is consistent with its text length and reading (preventing stale async
    /// decode mismatches or long one-off garbage sentences from polluting the user lexicon).
    public static func isValidEntry(digits rawDigits: String, text rawText: String, reading: String?) -> Bool {
        let digits = String(rawDigits.filter { ("2"..."9").contains($0) })
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...24).contains(digits.count),
              (1...maxLearnedTextLength).contains(trimmed.count),
              digits.count >= trimmed.count,
              trimmed.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return false
        }
        if let reading, !reading.isEmpty,
           trimmed.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
            let syllables = reading.split(whereSeparator: { $0.isWhitespace }).map {
                Array(T9PinyinSession.digits(for: String($0)))
            }.filter { !$0.isEmpty }
            if syllables.count == 1 && trimmed.count > 1 {
                // Compact unspaced pinyin (e.g. "qingshan"): verify its T9 digit projection matches.
                guard String(syllables[0]) == digits else { return false }
            } else if !syllables.isEmpty {
                guard syllables.count == trimmed.count,
                      matchesSyllablePrefixes(syllables, digits: Array(digits), sylIndex: 0, digitIndex: 0) else {
                    return false
                }
            }
        }
        return true
    }

    private static func matchesSyllablePrefixes(
        _ syllables: [[Character]],
        digits: [Character],
        sylIndex: Int,
        digitIndex: Int
    ) -> Bool {
        if sylIndex == syllables.count {
            return digitIndex == digits.count
        }
        let remainingSyls = syllables.count - sylIndex
        let remainingDigits = digits.count - digitIndex
        guard remainingDigits >= remainingSyls else { return false }

        let syl = syllables[sylIndex]
        let maxConsume = min(syl.count, remainingDigits - (remainingSyls - 1))
        for len in 1...maxConsume {
            if digits[digitIndex + len - 1] != syl[len - 1] {
                break
            }
            if matchesSyllablePrefixes(syllables, digits: digits, sylIndex: sylIndex + 1, digitIndex: digitIndex + len) {
                return true
            }
        }
        return false
    }

    private let defaults: UserDefaults
    private let fileURL: URL?
    private let saveQueue = DispatchQueue(label: "com.shuishui.t9PersonalFreq.save", qos: .utility)
    private let ioStateLock = NSLock()
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var pendingSaveGeneration: UInt64 = 0
    private var hasPendingSave = false
    private let saveDebounceInterval: TimeInterval
    private var cachedLegacyHash: Int?
    private var cachedFileModDate: Date?
    private var store = StoredData(seq: 0, entries: [])
    private var byDigits: [String: [Entry]] = [:]
    private var byPinyin: [String: [Entry]] = [:]
    private var learnedWordsByDigits: [String: [Entry]] = [:]
    private var wordScores: [String: Double] = [:]
    private var charScores: [Character: Double] = [:]

    /// Normalizes a pinyin reading (e.g. `"ni hao"`, `"lü'guan"`) into a compact lowercase ASCII key (`"nihao"`, `"lvguan"`).
    public static func normalizedPinyinKey(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw.lowercased() {
            if ch == "ü" {
                out.append("v")
            } else if ("a"..."z").contains(ch) {
                out.append(ch)
            }
        }
        return out
    }

    public init(
        defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults(),
        storageURL: URL? = nil,
        saveDebounceInterval: TimeInterval = 0.4
    ) {
        self.defaults = defaults
        self.saveDebounceInterval = max(0, saveDebounceInterval)
        if let storageURL {
            self.fileURL = storageURL
        } else if defaults === ShuiShuiAppGroup.sharedDefaults() {
            self.fileURL = ShuiShuiAppGroup.containerURL().appendingPathComponent(Key.fileName)
        } else {
            self.fileURL = nil
        }
    }

    deinit {
        flushPendingSave()
    }

    /// Monotonic revision number for cache invalidation in `T9SentenceDecoder`.
    public var version: Int {
        reloadIfNeeded()
        return store.seq
    }

    /// Lightweight immutable snapshot for one decode pass (reloads from disk at most once,
    /// then serves O(1) in-memory lookups off the main thread with zero `stat()` syscalls).
    public struct DecodeSnapshot: Sendable {
        public let version: Int
        public let wordScores: [String: Double]
        public let charScores: [Character: Double]
        public let learnedWordsByDigits: [String: [Entry]]
        public let learnedEntriesByPinyin: [String: [Entry]]

        public var hasWordScores: Bool { !wordScores.isEmpty }
        public var hasLearnedWordEdges: Bool { !learnedWordsByDigits.isEmpty }
        public var hasLearnedPinyinEntries: Bool { !learnedEntriesByPinyin.isEmpty }

        public func wordBonus(for text: String) -> Int {
            guard !wordScores.isEmpty, (2...5).contains(text.count),
                  let score = wordScores[text], score > 0 else { return 0 }
            return min(36, 10 + Int(score * 6.0))
        }

        public func charBonus(for char: Character) -> Int {
            guard !charScores.isEmpty, let score = charScores[char], score > 0 else { return 0 }
            return min(14, 2 + Int(score * 2.5))
        }

        public func learnedWordEdges(forDigits digits: String) -> [Entry] {
            guard !learnedWordsByDigits.isEmpty, (3...19).contains(digits.count) else { return [] }
            return learnedWordsByDigits[digits] ?? []
        }

        /// Returns learned entries matching the exact normalized full-pinyin key (e.g. `"nihao"`),
        /// shared seamlessly across T9, 26-key full pinyin, and double pinyin.
        public func learnedEntries(forPinyin rawPinyin: String) -> [Entry] {
            guard !learnedEntriesByPinyin.isEmpty else { return [] }
            let key = T9PersonalFrequencyStore.normalizedPinyinKey(rawPinyin)
            guard !key.isEmpty else { return [] }
            return learnedEntriesByPinyin[key] ?? []
        }
    }

    public func makeDecodeSnapshot() -> DecodeSnapshot {
        reloadIfNeeded()
        return DecodeSnapshot(
            version: store.seq,
            wordScores: wordScores,
            charScores: charScores,
            learnedWordsByDigits: learnedWordsByDigits,
            learnedEntriesByPinyin: byPinyin
        )
    }

    /// Records a committed T9 selection (1–5 chars, ideographic or mixed Chinese/ASCII) along with
    /// its digit sequence and reading. Set `wasCorrection = true` when the user actively selected a
    /// non-primary candidate or synthesized a multi-step phrase so it adapts faster.
    public func recordSelection(
        digits rawDigits: String,
        text: String,
        reading: String?,
        wasCorrection: Bool = false,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let digits = String(rawDigits.filter { ("2"..."9").contains($0) })
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidEntry(digits: digits, text: trimmed, reading: reading) else {
            return
        }
        reloadIfNeeded()
        store.seq += 1
        let seq = store.seq
        let delta: Double = wasCorrection ? 2.5 : 1.0

        if let idx = store.entries.firstIndex(where: { $0.digits == digits && $0.text == trimmed }) {
            let decayed = store.entries[idx].effectiveScore(now: now)
            store.entries[idx].count = min(store.entries[idx].count + 1, 10_000)
            store.entries[idx].score = min(decayed + delta, 10_000.0)
            store.entries[idx].lastSeq = seq
            store.entries[idx].lastUpdated = now
        } else {
            store.entries.append(Entry(
                digits: digits,
                text: trimmed,
                reading: reading,
                count: 1,
                lastSeq: seq,
                score: delta,
                lastUpdated: now
            ))
        }

        if store.entries.count > Self.maxEntries {
            store.entries.sort {
                let s0 = $0.effectiveScore(now: now)
                let s1 = $1.effectiveScore(now: now)
                if abs(s0 - s1) > 0.05 { return s0 > s1 }
                return $0.lastSeq > $1.lastSeq
            }
            store.entries = Array(store.entries.prefix(Self.maxEntries))
        }
        rebuildIndexes(now: now)
        scheduleSave()
    }

    /// Reverts a recently recorded selection (e.g. when the user immediately backspaces the
    /// committed word) so accidental mistaps never pollute personal lexicon rankings.
    public func undoSelection(
        digits rawDigits: String,
        text: String,
        reading: String?,
        wasCorrection: Bool = false,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let digits = String(rawDigits.filter { ("2"..."9").contains($0) })
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, !trimmed.isEmpty else { return }
        reloadIfNeeded()
        guard let idx = store.entries.firstIndex(where: { $0.digits == digits && $0.text == trimmed }) else {
            return
        }
        let delta: Double = wasCorrection ? 2.5 : 1.0
        store.seq += 1
        let nextCount = store.entries[idx].count - 1
        let nextScore = store.entries[idx].score - delta
        if nextCount <= 0 || nextScore <= 0.01 {
            store.entries.remove(at: idx)
        } else {
            store.entries[idx].count = nextCount
            store.entries[idx].score = nextScore
            store.entries[idx].lastUpdated = now
        }
        rebuildIndexes(now: now)
        scheduleSave()
    }

    /// Returns learned entries matching the exact digit sequence, sorted by decayed score then recency.
    public func learnedEntries(forDigits rawDigits: String) -> [Entry] {
        let digits = String(rawDigits.filter { ("2"..."9").contains($0) })
        guard !digits.isEmpty else { return [] }
        reloadIfNeeded()
        return byDigits[digits] ?? []
    }

    /// Returns learned entries matching the exact normalized full-pinyin key (e.g. `"nihao"`),
    /// enabling shared personal learning across T9, 26-key full pinyin, and double pinyin.
    public func learnedEntries(forPinyin rawPinyin: String) -> [Entry] {
        let key = Self.normalizedPinyinKey(rawPinyin)
        guard !key.isEmpty else { return [] }
        reloadIfNeeded()
        return byPinyin[key] ?? []
    }

    /// Returns learned 2–5 char ideographic words matching `digits` so `T9SentenceDecoder` can
    /// dynamically inject user-specific names/slang/phrases into `wordGraph` as first-class lattice edges.
    public func learnedWordEdges(forDigits digits: String) -> [Entry] {
        guard (3...19).contains(digits.count) else { return [] }
        reloadIfNeeded()
        return learnedWordsByDigits[digits] ?? []
    }

    /// Whether the store has any 2–5 char learned words eligible for dynamic lattice injection.
    public var hasLearnedWordEdges: Bool {
        reloadIfNeeded()
        return !learnedWordsByDigits.isEmpty
    }

    /// Returns a bounded LM score bonus (in eighths of a log unit) for a 2–5 char phrase the user
    /// has previously committed in T9, allowing personal vocabulary to win inside new sentences.
    public func wordBonus(for text: String) -> Int {
        guard (2...5).contains(text.count) else { return 0 }
        reloadIfNeeded()
        guard let score = wordScores[text], score > 0 else { return 0 }
        return min(36, 10 + Int(score * 6.0))
    }

    /// Returns a bounded LM score bonus for a frequently chosen single character (e.g. 嗯/嘛/哈/哒).
    public func charBonus(for char: Character) -> Int {
        reloadIfNeeded()
        guard let score = charScores[char], score > 0 else { return 0 }
        return min(14, 2 + Int(score * 2.5))
    }

    /// Merges learned T9 preferences into the candidate list, preserving real Rime indices whenever
    /// the learned text is already present, or promoting/inserting a learned candidate when it
    /// matches the user's current digit sequence and locked segments.
    public func applyingLearnedPreferences(
        to candidates: [Candidate],
        digits rawDigits: String,
        lockedPrefixes: [String] = []
    ) -> [Candidate] {
        let entries = learnedEntries(forDigits: rawDigits)
        guard !entries.isEmpty else { return candidates }

        let matching = entries.filter { entry in
            guard !lockedPrefixes.isEmpty else { return true }
            guard let reading = entry.reading else { return false }
            let parts = reading.split(separator: " ").map(String.init)
            guard parts.count >= lockedPrefixes.count else { return false }
            return zip(lockedPrefixes, parts).allSatisfy(==)
        }
        guard !matching.isEmpty else { return candidates }

        let now = Date().timeIntervalSince1970
        var result = candidates
        var insertedVirtual = 0
        for (rank, entry) in matching.prefix(2).enumerated() {
            let effScore = entry.effectiveScore(now: now)
            let strongPromote = rank == 0 && (entry.count >= 2 || effScore >= 2.0)
            if let existingIdx = result.firstIndex(where: { $0.text == entry.text }) {
                // Promote an existing candidate (preserving its real Rime index!) when the user
                // has selected it repeatedly or explicitly corrected to it.
                if strongPromote && existingIdx > 0 {
                    let item = result.remove(at: existingIdx)
                    result.insert(item, at: 0)
                }
            } else if entry.count >= 2 || effScore >= 2.0 {
                let synth = Candidate(
                    index: Candidate.t9LearnedBaseIndex - insertedVirtual,
                    text: entry.text,
                    comment: entry.reading
                )
                let targetIdx = strongPromote ? 0 : min(1 + insertedVirtual, result.count)
                result.insert(synth, at: targetIdx)
                insertedVirtual += 1
            }
        }
        return result
    }

    public func clearAll() {
        ioStateLock.lock()
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        pendingSaveGeneration &+= 1
        hasPendingSave = false
        cachedLegacyHash = nil
        cachedFileModDate = nil
        ioStateLock.unlock()

        defaults.removeObject(forKey: Key.legacyEntries)
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        store = StoredData(seq: 0, entries: [])
        byDigits = [:]
        byPinyin = [:]
        learnedWordsByDigits = [:]
        wordScores = [:]
        charScores = [:]
    }

    /// Synchronously flushes any debounced pending write to disk (safe to call on keyboard hide / memory warning).
    public func flushPendingSave() {
        ioStateLock.lock()
        let work = pendingSaveWorkItem
        pendingSaveWorkItem = nil
        let needsSave = hasPendingSave
        let generation = pendingSaveGeneration
        ioStateLock.unlock()

        work?.cancel()
        guard needsSave else { return }
        let snapshot = store
        saveQueue.sync {
            self.writeSnapshotToDisk(snapshot, generation: generation)
        }
    }

    private func reloadIfNeeded() {
        ioStateLock.lock()
        let pending = hasPendingSave
        let lastModDate = cachedFileModDate
        let lastLegacyHash = cachedLegacyHash
        ioStateLock.unlock()
        if pending {
            // In-memory state is strictly newer than what is currently on disk.
            return
        }

        if let fileURL {
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let modDate = attrs?[.modificationDate] as? Date
            if let modDate, modDate == lastModDate {
                return
            }
            if let raw = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode(StoredData.self, from: raw) {
                ioStateLock.lock()
                cachedFileModDate = modDate
                ioStateLock.unlock()
                let sanitized = sanitizeLoadedStore(decoded)
                store = sanitized.store
                rebuildIndexes()
                if sanitized.didRemoveInvalid {
                    scheduleSave()
                }
                return
            }
            // One-time migration from legacy UserDefaults if file doesn't exist yet.
            if lastModDate == nil,
               let legacy = defaults.data(forKey: Key.legacyEntries),
               let decoded = try? JSONDecoder().decode(StoredData.self, from: legacy) {
                store = sanitizeLoadedStore(decoded).store
                rebuildIndexes()
                scheduleSave()
                return
            }
            if lastModDate != nil {
                ioStateLock.lock()
                cachedFileModDate = nil
                cachedLegacyHash = nil
                ioStateLock.unlock()
                store = StoredData(seq: 0, entries: [])
                byDigits = [:]
                learnedWordsByDigits = [:]
                wordScores = [:]
                charScores = [:]
            }
            return
        }

        let raw = defaults.data(forKey: Key.legacyEntries)
        let currentHash = raw?.hashValue
        if currentHash == lastLegacyHash { return }
        ioStateLock.lock()
        cachedLegacyHash = currentHash
        ioStateLock.unlock()
        guard let raw, let decoded = try? JSONDecoder().decode(StoredData.self, from: raw) else {
            store = StoredData(seq: 0, entries: [])
            byDigits = [:]
            learnedWordsByDigits = [:]
            wordScores = [:]
            charScores = [:]
            return
        }
        let sanitized = sanitizeLoadedStore(decoded)
        store = sanitized.store
        rebuildIndexes()
        if sanitized.didRemoveInvalid {
            scheduleSave()
        }
    }

    /// Automatically purges any legacy corrupted or overlong entries (e.g. from stale async decode
    /// races or >5-char one-off sentences) so existing user lexicons self-heal on load.
    private func sanitizeLoadedStore(_ decoded: StoredData) -> (store: StoredData, didRemoveInvalid: Bool) {
        let validEntries = decoded.entries.filter {
            Self.isValidEntry(digits: $0.digits, text: $0.text, reading: $0.reading)
        }
        guard validEntries.count != decoded.entries.count else {
            return (decoded, false)
        }
        return (StoredData(seq: decoded.seq + 1, entries: validEntries), true)
    }

    private func rebuildIndexes(now: TimeInterval = Date().timeIntervalSince1970) {
        var digitMap: [String: [Entry]] = [:]
        var pinyinMap: [String: [Entry]] = [:]
        var wordEdgeMap: [String: [Entry]] = [:]
        var words: [String: Double] = [:]
        var chars: [Character: Double] = [:]
        for entry in store.entries {
            let eff = entry.effectiveScore(now: now)
            digitMap[entry.digits, default: []].append(entry)
            if let reading = entry.reading, !reading.isEmpty {
                let pyKey = Self.normalizedPinyinKey(reading)
                if !pyKey.isEmpty {
                    pinyinMap[pyKey, default: []].append(entry)
                }
            }
            let isPureIdeographic = entry.text.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
            if isPureIdeographic {
                if entry.text.count == 1, let ch = entry.text.first {
                    chars[ch] = max(chars[ch] ?? 0, eff)
                } else if (2...5).contains(entry.text.count) {
                    words[entry.text] = max(words[entry.text] ?? 0, eff)
                    if (3...19).contains(entry.digits.count) {
                        wordEdgeMap[entry.digits, default: []].append(entry)
                    }
                }
            }
        }
        let sortEntries: (Entry, Entry) -> Bool = { lhs, rhs in
            let s0 = lhs.effectiveScore(now: now)
            let s1 = rhs.effectiveScore(now: now)
            if abs(s0 - s1) > 0.05 { return s0 > s1 }
            return lhs.lastSeq > rhs.lastSeq
        }
        for key in digitMap.keys {
            digitMap[key]?.sort(by: sortEntries)
        }
        for key in pinyinMap.keys {
            pinyinMap[key]?.sort(by: sortEntries)
        }
        for key in wordEdgeMap.keys {
            wordEdgeMap[key]?.sort(by: sortEntries)
            if let list = wordEdgeMap[key], list.count > 4 {
                wordEdgeMap[key] = Array(list.prefix(4))
            }
        }
        byDigits = digitMap
        byPinyin = pinyinMap
        learnedWordsByDigits = wordEdgeMap
        wordScores = words
        charScores = chars
    }

    private func scheduleSave() {
        let snapshot = store
        ioStateLock.lock()
        pendingSaveWorkItem?.cancel()
        pendingSaveGeneration &+= 1
        let generation = pendingSaveGeneration
        hasPendingSave = true
        if saveDebounceInterval <= 0 {
            pendingSaveWorkItem = nil
            ioStateLock.unlock()
            saveQueue.sync {
                self.writeSnapshotToDisk(snapshot, generation: generation)
            }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.writeSnapshotToDisk(snapshot, generation: generation)
        }
        pendingSaveWorkItem = work
        ioStateLock.unlock()
        saveQueue.asyncAfter(deadline: .now() + saveDebounceInterval, execute: work)
    }

    private func writeSnapshotToDisk(_ snapshot: StoredData, generation: UInt64) {
        ioStateLock.lock()
        let isLatestBeforeEncode = (generation == pendingSaveGeneration)
        ioStateLock.unlock()
        guard isLatestBeforeEncode else { return }

        guard let encoded = try? JSONEncoder().encode(snapshot) else {
            ioStateLock.lock()
            if generation == pendingSaveGeneration {
                hasPendingSave = false
                pendingSaveWorkItem = nil
            }
            ioStateLock.unlock()
            return
        }

        var writtenModDate: Date?
        var wroteToFile = false
        if let fileURL {
            do {
                try encoded.write(to: fileURL, options: .atomic)
                let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
                writtenModDate = attrs?[.modificationDate] as? Date
                wroteToFile = true
            } catch {
                // Fall back to UserDefaults if container write fails.
            }
        }
        if !wroteToFile {
            defaults.set(encoded, forKey: Key.legacyEntries)
        }

        ioStateLock.lock()
        if generation == pendingSaveGeneration {
            if wroteToFile {
                cachedFileModDate = writtenModDate
            } else {
                cachedLegacyHash = encoded.hashValue
            }
            hasPendingSave = false
            pendingSaveWorkItem = nil
        }
        ioStateLock.unlock()
    }
}
