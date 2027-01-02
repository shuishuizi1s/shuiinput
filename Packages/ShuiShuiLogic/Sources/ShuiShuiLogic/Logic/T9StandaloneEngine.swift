import Foundation

/// Lazy, memory-pressure-releasable supplemental tables for standalone T9 decoding:
/// 1. `MandarinExtraChars.txt` (~15 KB): 4,343 extra single-character readings from 8105.dict.yaml
///    beyond `Mandarin.t9`'s 12-bit 4,093-char hot alphabet.
/// 2. `EmojiSymbolMap.txt` (~8 KB): OpenCC-equivalent Emoji & symbol suggestions for Chinese words.
internal final class T9StandaloneResources: @unchecked Sendable {
    struct Loaded {
        let extraByPinyin: [String: [Character]]
        let extraByDigits: [String: [(char: Character, pinyin: String)]]
        let emojiMap: [String: [String]]
        let symbolMap: [String: [String]]
    }

    private static let box = T9StandaloneResources()
    private let lock = NSLock()
    private var cached: Loaded?

    static var shared: Loaded {
        box.getOrLoad()
    }

    static func prepare() {
        _ = box.getOrLoad()
    }

    static func releaseMemory() {
        box.release()
    }

    private func getOrLoad() -> Loaded {
        lock.lock()
        if let existing = cached {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let loaded = Self.loadFromBundle()
        lock.lock()
        if let existing = cached {
            lock.unlock()
            return existing
        }
        cached = loaded
        lock.unlock()
        return loaded
    }

    private func release() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    private static func loadFromBundle() -> Loaded {
        var extraByPinyin: [String: [Character]] = [:]
        var extraByDigits: [String: [(char: Character, pinyin: String)]] = [:]

        if let url = Bundle.logicResources.url(forResource: "MandarinExtraChars", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            extraByPinyin.reserveCapacity(400)
            extraByDigits.reserveCapacity(260)
            for line in text.split(separator: "\n") {
                guard let spaceIdx = line.firstIndex(of: " ") else { continue }
                let pinyin = String(line[..<spaceIdx])
                let charsPart = line[line.index(after: spaceIdx)...]
                guard !pinyin.isEmpty, !charsPart.isEmpty else { continue }
                let chars = Array(charsPart)
                extraByPinyin[pinyin] = chars
                let digits = T9PinyinSession.digits(for: pinyin)
                if !digits.isEmpty {
                    for ch in chars {
                        extraByDigits[digits, default: []].append((ch, pinyin))
                    }
                }
            }
        }

        var emojiMap: [String: [String]] = [:]
        var symbolMap: [String: [String]] = [:]
        if let url = Bundle.logicResources.url(forResource: "EmojiSymbolMap", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            emojiMap.reserveCapacity(400)
            symbolMap.reserveCapacity(120)
            for line in text.split(separator: "\n") {
                let fields = line.split(separator: "\t")
                guard fields.count >= 3 else { continue }
                let kind = fields[0]
                let key = String(fields[1])
                let vals = fields[2].split(separator: " ").map(String.init)
                guard !key.isEmpty, !vals.isEmpty else { continue }
                if kind == "E" {
                    emojiMap[key, default: []].append(contentsOf: vals)
                } else {
                    symbolMap[key, default: []].append(contentsOf: vals)
                }
            }
        }

        return Loaded(
            extraByPinyin: extraByPinyin,
            extraByDigits: extraByDigits,
            emojiMap: emojiMap,
            symbolMap: symbolMap
        )
    }
}

public extension T9PinyinSession {
    /// Preloads `Mandarin.t9` for instant first-keystroke decoding while keeping secondary
    /// tables (26-key fuzzy typo maps, 8105 rare chars, emoji map) lazily loaded on demand.
    static func prepareStandaloneResources() {
        prepareSentenceDecoder()
    }

    /// Standalone primary-engine T9 decoding directly against `Mandarin.t9` + `MandarinExtraChars.txt`
    /// with zero `librime` calls.
    ///
    /// Produces full-span sentences/words, natural word prefixes, leading-syllable characters
    /// (including 8105 rare characters), and optional Emoji/symbol + Traditional Chinese transforms.
    func decodeStandaloneCandidates(
        precedingContext: String = "",
        enableEmoji: Bool = true,
        traditionalChinese: Bool = false,
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalPredictions: PersonalPredictionStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        personalPredSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        decodingProfile: DecodingProfile = .daily,
        limit: Int = 24,
        isCancelled: () -> Bool = { false }
    ) -> (candidates: [Candidate], hasMore: Bool) {
        guard !isCancelled(), !isEmpty,
              let model = T9SentenceDecoder.shared else {
            return ([], false)
        }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let predSnap = personalPredSnapshot ?? personalPredictions?.makeDecodeSnapshot()
        let all = applyingUnpinnedPreference(to: model.standaloneCandidatePool(
            locks: lockedSegments,
            rawUnlocked: unlockedInput,
            precedingContext: precedingContext,
            enableEmoji: enableEmoji,
            traditionalChinese: traditionalChinese,
            freqSnapshot: freqSnap,
            predSnapshot: predSnap,
            decodingProfile: decodingProfile,
            maxCount: limit + 1,
            isCancelled: isCancelled
        ))
        if all.count > limit {
            return (Array(all.prefix(limit)), true)
        }
        return (all, false)
    }

    /// Paginated candidate fetch for the expanded Candidate Drawer in standalone T9 mode.
    func fetchStandaloneCandidates(
        offset: Int,
        limit: Int,
        precedingContext: String = "",
        enableEmoji: Bool = true,
        traditionalChinese: Bool = false,
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalPredictions: PersonalPredictionStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        personalPredSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        decodingProfile: DecodingProfile = .daily
    ) -> [Candidate] {
        guard !isEmpty, limit > 0, offset >= 0,
              let model = T9SentenceDecoder.shared else {
            return []
        }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let predSnap = personalPredSnapshot ?? personalPredictions?.makeDecodeSnapshot()
        let all = applyingUnpinnedPreference(to: model.standaloneCandidatePool(
            locks: lockedSegments,
            rawUnlocked: unlockedInput,
            precedingContext: precedingContext,
            enableEmoji: enableEmoji,
            traditionalChinese: traditionalChinese,
            freqSnapshot: freqSnap,
            predSnapshot: predSnap,
            decodingProfile: decodingProfile,
            maxCount: offset + limit,
            isCancelled: { false }
        ))
        guard offset < all.count else { return [] }
        return Array(all[offset..<min(offset + limit, all.count)])
    }
}

internal extension T9SentenceDecoder {
    private static let hansToHantTransform = StringTransform(rawValue: "Hans-Hant")

    private static func convertTraditional(_ text: String) -> String {
        text.applyingTransform(hansToHantTransform, reverse: false) ?? text
    }

    func standaloneCandidatePool(
        locks: [T9LockedSegment],
        rawUnlocked: String,
        precedingContext: String,
        enableEmoji: Bool,
        traditionalChinese: Bool,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot?,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot?,
        decodingProfile: DecodingProfile = .daily,
        maxCount: Int,
        isCancelled: () -> Bool
    ) -> [Candidate] {
        guard !isCancelled(), maxCount > 0 else { return [] }

        let cleanUnlocked = rawUnlocked.hasSuffix("'") ? String(rawUnlocked.dropLast()) : rawUnlocked
        let unlockedDigitsOnly = cleanUnlocked.filter { ("2"..."9").contains($0) }
        let lockedDigitsCount = locks.reduce(0) { $0 + $1.digits.count }
        let totalDigits = lockedDigitsCount + unlockedDigitsOnly.count
        guard totalDigits > 0 else { return [] }

        let context = context(from: precedingContext)
        var cachedResources: T9StandaloneResources.Loaded?
        func getResources() -> T9StandaloneResources.Loaded {
            if let existing = cachedResources { return existing }
            let loaded = T9StandaloneResources.shared
            cachedResources = loaded
            return loaded
        }

        var results: [Candidate] = []
        results.reserveCapacity(min(maxCount, 64))
        var seenTexts = Set<String>()
        var nextFullIndex = Candidate.standaloneFullBase
        var nextPrefixIndex = Candidate.standalonePrefixBase
        var nextEmojiIndex = Candidate.emojiCandidateBase

        func appendFull(_ text: String, reading: String) {
            guard results.count < maxCount, !text.isEmpty, seenTexts.insert(text).inserted else { return }
            results.append(Candidate(index: nextFullIndex, text: text, comment: reading, source: .t9StandaloneFull))
            nextFullIndex -= 1
        }

        func appendPrefix(_ text: String, reading: String) {
            guard results.count < maxCount, !text.isEmpty, seenTexts.insert(text).inserted else { return }
            results.append(Candidate(index: nextPrefixIndex, text: text, comment: reading, source: .t9SentencePrefix))
            nextPrefixIndex -= 1
        }

        // 1. Full-span Viterbi + Word-Lattice decoding (covers 1..24 char exact sentences & words).
        var bestFullLetters: [Letter] = []
        let graph = edges(locks: locks, digits: cleanUnlocked, allowInitials: false)
        let hasFullGraph = !graph.isEmpty && !graph[0].isEmpty

        if hasFullGraph, !isCancelled() {
            let (finalPaths, wordGraph) = data.withUnsafeBytes { bytes -> ([Path], [[WordEdge]]) in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wg = buildWordEdges(
                    locks: locks,
                    digits: cleanUnlocked,
                    charGraph: graph,
                    words: words,
                    freqSnapshot: freqSnapshot
                )
                let locksKey = locks.map { "\($0.digits):\($0.pinyin)" }.joined(separator: "|")
                let personalVersion = (freqSnapshot?.version ?? 0) ^ ((predSnapshot?.version ?? 0) << 1)
                let (paths, _) = decode(
                    graph,
                    wordGraph: wg,
                    native: [],
                    context: context,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot,
                    grammar: Self.wanxiangGrammar,
                    decodingProfile: decodingProfile,
                    incrementalBeamInfo: (locksKey: locksKey, digits: cleanUnlocked, personalVersion: personalVersion),
                    isCancelled: isCancelled,
                    table: table,
                    words: words
                )
                return (paths, wg)
            }
            if isCancelled() { return [] }

            var overflowFullPaths: [Path] = []
            if let best = finalPaths.first {
                bestFullLetters = best.letters
                let charCount = best.letters.count
                let isSentenceProfile = decodingProfile == .sentence
                let scoreFloor = isSentenceProfile
                    ? best.score - max(charCount <= 2 ? 64 : 130, charCount * 28)
                    : best.score - max(charCount <= 2 ? 56 : 110, charCount * 24)
                let relaxedFloor = isSentenceProfile
                    ? best.score - max(220, charCount * 48)
                    : best.score - max(180, charCount * 38)
                let diversePaths = Self.selectDiverseTopSentences(
                    finalPaths,
                    maxCount: 10,
                    scoreFloor: scoreFloor,
                    minGuaranteedFull: charCount >= 3 ? (isSentenceProfile ? 8 : 4) : 0,
                    relaxedFloor: relaxedFloor,
                    relaxDiversity: isSentenceProfile
                )
                // In daily mode, for long sentences (>= 5 chars) keep up to 4 full-span sentences
                // ahead of featured prefix words so Top-5 sentence recall stays high while keeping
                // the primary 2..4 char partial-commit word directly reachable in Top-5.
                // Also, for short 2-char inputs whose best full-pinyin parse is not a real word
                // (e.g. `6442` = `你尬`), cap front slots to 2 so word-level prefix completions
                // (e.g. `你好`) stay reachable on the first candidate bar without displacing slot 0.
                let bestText = String(best.letters.map(\.char))
                let frontLimit: Int
                if !isSentenceProfile && charCount >= 5 {
                    frontLimit = 4
                } else if charCount == 2 && locks.isEmpty && !cleanUnlocked.contains("'") && phraseTier(bestText) == 0 {
                    frontLimit = min(2, diversePaths.count)
                } else {
                    frontLimit = diversePaths.count
                }
                for path in diversePaths.prefix(frontLimit) {
                    let text = String(path.letters.map(\.char))
                    let reading = path.letters.map(\.pinyin).joined(separator: " ")
                    appendFull(text, reading: reading)
                }
                if diversePaths.count > frontLimit {
                    overflowFullPaths = Array(diversePaths.dropFirst(frontLimit))
                }
            } else if totalDigits >= 12 {
                // Beam budget exhausted on a very long input (e.g. 40+ digit rapid mash):
                // synthesize an O(N) greedy full-span candidate so Space commits the entire composition cleanly.
                if let greedy = greedyFullSpanCandidate(locks: locks, cleanUnlocked: cleanUnlocked) {
                    appendFull(greedy.text, reading: greedy.reading)
                }
            }

            // 1b. Exact full-span multi-char lattice words (e.g. 2-char/3-char alternatives for 64426).
            if locks.isEmpty, !cleanUnlocked.contains("'"), (3...19).contains(cleanUnlocked.count),
               let fullKey = Self.encodeDigitKey(cleanUnlocked[...]) {
                let exactWords = data.withUnsafeBytes { bytes in
                    lookupWordLattice(fullKey, digitsSlice: cleanUnlocked[...], in: bytes.bindMemory(to: UInt64.self), limit: 16)
                }
                let scoredExact: [(text: String, reading: String, score: Int)] = exactWords.compactMap { match in
                    let text = String(match.letters.map(\.char))
                    guard !seenTexts.contains(text) else { return nil }
                    let reading = match.letters.map(\.pinyin).joined(separator: " ")
                    let s = shortScore(
                        text,
                        context: context,
                        precedingText: precedingContext,
                        freqSnapshot: freqSnapshot,
                        predSnapshot: predSnapshot
                    ) ?? (match.tier * 10)
                    return (text, reading, s)
                }.sorted { $0.score > $1.score }
                for item in scoredExact.prefix(8) {
                    appendFull(item.text, reading: item.reading)
                }
            }

            // 2. Prefix multi-char words from top decoded sentence & wordGraph[0] (for partial commit).
            if bestFullLetters.count >= 3 {
                if bestFullLetters.count >= 5 {
                    for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 3, by: -1) {
                        let slice = bestFullLetters.prefix(prefixLen)
                        let text = String(slice.map(\.char))
                        if phraseTier(text) >= 4 {
                            let reading = slice.map(\.pinyin).joined(separator: " ")
                            appendPrefix(text, reading: reading)
                            break
                        }
                    }
                    let twoSlice = bestFullLetters.prefix(2)
                    let twoText = String(twoSlice.map(\.char))
                    let twoReading = twoSlice.map(\.pinyin).joined(separator: " ")
                    appendPrefix(twoText, reading: twoReading)
                } else {
                    for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 2, by: -1) {
                        let slice = bestFullLetters.prefix(prefixLen)
                        let text = String(slice.map(\.char))
                        if phraseTier(text) >= 4 || prefixLen == 2 {
                            let reading = slice.map(\.pinyin).joined(separator: " ")
                            appendPrefix(text, reading: reading)
                        }
                    }
                }
            }

            // 2b. Word-level trailing-prefix completion (never fed into full-span sentence Viterbi,
            // so exact trailing full syllables like `tui piao` / `shou cang li` are never hijacked
            // into longer syllables, while partial word lookup still surfaces completions below).
            if locks.isEmpty, !cleanUnlocked.contains("'"), (3...7).contains(cleanUnlocked.count),
               results.count < maxCount {
                let completions = data.withUnsafeBytes { bytes in
                    lookupWordLatticePrefix(
                        prefixDigits: cleanUnlocked[...],
                        in: bytes.bindMemory(to: UInt64.self),
                        minTier: 7,
                        limit: 3
                    )
                }
                for match in completions {
                    let text = String(match.letters.map(\.char))
                    let reading = match.letters.map(\.pinyin).joined(separator: " ")
                    appendFull(text, reading: reading)
                }
            }

            for path in overflowFullPaths {
                let text = String(path.letters.map(\.char))
                let reading = path.letters.map(\.pinyin).joined(separator: " ")
                appendFull(text, reading: reading)
            }

            if !wordGraph.isEmpty, !wordGraph[0].isEmpty {
                let prefixWords = wordGraph[0]
                    .filter { $0.end < graph.count }
                    .sorted { a, b in
                        if a.end != b.end { return a.end > b.end }
                        return a.tier > b.tier
                    }
                for wEdge in prefixWords.prefix(8) {
                    let text = String(wEdge.letters.map(\.char))
                    let reading = wEdge.letters.map(\.pinyin).joined(separator: " ")
                    appendPrefix(text, reading: reading)
                }
            }
        } else if !isCancelled() {
            // Incomplete / mid-syllable input (e.g. `644265` = `ni hao j`, `88474` = `tui p`):
            // Surface longest valid prefix words first (so trailing-initial abbreviation promotion
            // in `mergingLocalAbbreviationCandidates` stays intact), then append word-level
            // trailing-prefix completions (e.g. `88474` -> `退票`).
            if locks.isEmpty, let firstChunk = cleanUnlocked.split(separator: "'").first, firstChunk.count >= 3 {
                let maxSpan = min(19, firstChunk.count)
                var prefixHits: [(span: Int, tier: Int, text: String, reading: String)] = []
                data.withUnsafeBytes { bytes in
                    let words = bytes.bindMemory(to: UInt64.self)
                    for span in stride(from: maxSpan, through: 3, by: -1) {
                        let slice = firstChunk.prefix(span)
                        guard let key = Self.encodeDigitKey(slice) else { continue }
                        let matches = lookupWordLattice(key, digitsSlice: slice, in: words, limit: 4)
                        for m in matches {
                            let text = String(m.letters.map(\.char))
                            let reading = m.letters.map(\.pinyin).joined(separator: " ")
                            prefixHits.append((span, m.tier, text, reading))
                        }
                        if prefixHits.count >= 8 { break }
                    }
                }
                prefixHits.sort { a, b in
                    if a.span != b.span { return a.span > b.span }
                    return a.tier > b.tier
                }
                for hit in prefixHits.prefix(6) {
                    if hit.span == totalDigits {
                        appendFull(hit.text, reading: hit.reading)
                    } else {
                        appendPrefix(hit.text, reading: hit.reading)
                    }
                }
            }
            if locks.isEmpty, !cleanUnlocked.contains("'"), (3...10).contains(cleanUnlocked.count),
               results.count < maxCount {
                let completions = data.withUnsafeBytes { bytes in
                    lookupWordLatticePrefix(
                        prefixDigits: cleanUnlocked[...],
                        in: bytes.bindMemory(to: UInt64.self),
                        minTier: 5,
                        limit: 4
                    )
                }
                for match in completions {
                    let text = String(match.letters.map(\.char))
                    let reading = match.letters.map(\.pinyin).joined(separator: " ")
                    appendFull(text, reading: reading)
                }
            }
        }

        if isCancelled() { return [] }

        // If a very long input (e.g. 40+ digit rapid mash) had no complete beam path
        // (either budget-exhausted or containing unsegmentable digits), ensure a fast O(N)
        // greedy full-span candidate sits at #0 so Space commits and clears composition cleanly.
        if totalDigits >= 12, results.first?.isT9StandaloneFull != true,
           let greedy = greedyFullSpanCandidate(locks: locks, cleanUnlocked: cleanUnlocked),
           seenTexts.insert(greedy.text).inserted {
            results.insert(Candidate(index: nextFullIndex, text: greedy.text, comment: greedy.reading), at: 0)
            nextFullIndex -= 1
            if results.count > maxCount { results.removeLast() }
        }

        // 3. Leading-syllable single characters (primary 4,093 hot chars + 4,343 extra 8105 rare chars).
        //    - If the syllable covers ALL `totalDigits`, emit as `standaloneFull`.
        //    - Otherwise emit as `standalonePrefix` so tapping commits that char and keeps remaining digits.
        if results.count < maxCount {
            appendLeadingSingleCharacters(
                locks: locks,
                cleanUnlocked: cleanUnlocked,
                totalDigits: totalDigits,
                bestFirstSyllable: bestFullLetters.first?.pinyin,
                context: context,
                precedingContext: precedingContext,
                freqSnapshot: freqSnapshot,
                predSnapshot: predSnapshot,
                resources: getResources(),
                maxCount: maxCount,
                appendFull: appendFull,
                appendPrefix: appendPrefix
            )
        }

        // 4. Optional Emoji / Symbol suggestions (injected right after matching top words).
        if enableEmoji, !results.isEmpty {
            var withExtras: [Candidate] = []
            withExtras.reserveCapacity(min(maxCount, results.count + 4))
            var injectedEmojiCount = 0
            for (idx, item) in results.enumerated() {
                withExtras.append(item)
                if idx < 4, injectedEmojiCount < 4, item.isT9StandaloneFull {
                    let extras = (getResources().emojiMap[item.text] ?? []) + (getResources().symbolMap[item.text] ?? [])
                    for sym in extras.prefix(2) {
                        guard withExtras.count < maxCount, seenTexts.insert(sym).inserted else { continue }
                        withExtras.append(Candidate(index: nextEmojiIndex, text: sym, comment: item.comment))
                        nextEmojiIndex -= 1
                        injectedEmojiCount += 1
                    }
                }
                if withExtras.count >= maxCount { break }
            }
            results = withExtras
        }

        // 5. Optional Simplified -> Traditional Chinese transform.
        if traditionalChinese {
            results = results.map { item in
                guard !item.isT9EmojiCandidate else { return item }
                let converted = Self.convertTraditional(item.text)
                guard converted != item.text else { return item }
                return Candidate(index: item.index, text: converted, comment: item.comment)
            }
        }

        return results
    }

    private func appendLeadingSingleCharacters(
        locks: [T9LockedSegment],
        cleanUnlocked: String,
        totalDigits: Int,
        bestFirstSyllable: String?,
        context: Context,
        precedingContext: String,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot?,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot?,
        resources: T9StandaloneResources.Loaded,
        maxCount: Int,
        appendFull: (String, String) -> Void,
        appendPrefix: (String, String) -> Void
    ) {
        // Collect candidate single-char groups: (spanDigits, primaryLetters, extraCharsWithPinyin).
        struct CharGroup {
            let span: Int
            let primary: [Letter]
            let extra: [(char: Character, pinyin: String)]
            let isInitialFallback: Bool
        }

        var groups: [CharGroup] = []

        if let firstLock = locks.first {
            let primary = byPinyin[firstLock.pinyin] ?? []
            let extra = (resources.extraByPinyin[firstLock.pinyin] ?? []).map { ($0, firstLock.pinyin) }
            groups.append(CharGroup(span: firstLock.digits.count, primary: primary, extra: extra, isInitialFallback: false))
        } else if let firstChunk = cleanUnlocked.split(separator: "'").first, !firstChunk.isEmpty {
            // Prioritize the first syllable of the best decoded path if available.
            var addedSpans = Set<Int>()
            if let bestSyl = bestFirstSyllable {
                let d = T9PinyinSession.digits(for: bestSyl)
                if !d.isEmpty, firstChunk.hasPrefix(d) {
                    let primary = byDigits[d] ?? []
                    let extra = resources.extraByDigits[d] ?? []
                    if !primary.isEmpty || !extra.isEmpty {
                        groups.append(CharGroup(span: d.count, primary: primary, extra: extra, isInitialFallback: false))
                        addedSpans.insert(d.count)
                    }
                }
            }
            // Add remaining valid prefix syllables from longest (up to 6) down to 1.
            let maxPrefix = min(6, firstChunk.count)
            for span in stride(from: maxPrefix, through: 1, by: -1) where !addedSpans.contains(span) {
                let key = String(firstChunk.prefix(span))
                let primary = byDigits[key] ?? []
                let extra = resources.extraByDigits[key] ?? []
                if !primary.isEmpty || !extra.isEmpty {
                    groups.append(CharGroup(span: span, primary: primary, extra: extra, isInitialFallback: false))
                    addedSpans.insert(span)
                }
            }
            // Single-digit initial fallback (e.g. user pressed just `7` = p/q/r/s or `9` = w/x/y/z
            // where no 1-letter vowel syllable exists).
            if groups.isEmpty, let firstDigit = firstChunk.first, let initials = byInitialDigit[firstDigit] {
                groups.append(CharGroup(span: 1, primary: initials, extra: [], isInitialFallback: true))
            }
        }

        for group in groups {
            let isFull = (group.span == totalDigits)

            // Score & sort primary hot characters using context + personal frequency.
            let scoredPrimary: [(letter: Letter, score: Int)] = group.primary.map { letter in
                let text = String(letter.char)
                let s = shortScore(
                    text,
                    context: context,
                    precedingText: precedingContext,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot
                ) ?? letter.prior
                let rarePenalty = letter.isRareReading ? -16 : 0
                let measureBonus = context.afterNumericPrefix
                    ? Self.numericMeasureBonus(forLeadingChar: letter.char)
                    : 0
                return (letter, s + rarePenalty + measureBonus)
            }.sorted { $0.score > $1.score }

            for entry in scoredPrimary {
                let reading = group.isInitialFallback ? String(entry.letter.pinyin.prefix(1)) : entry.letter.pinyin
                if isFull {
                    appendFull(String(entry.letter.char), reading)
                } else {
                    appendPrefix(String(entry.letter.char), reading)
                }
            }
            // Append 8105 rare fallback characters (already ordered by descending corpus weight).
            for extra in group.extra {
                if isFull {
                    appendFull(String(extra.char), extra.pinyin)
                } else {
                    appendPrefix(String(extra.char), extra.pinyin)
                }
            }
        }
    }

    /// O(N) greedy full-span fallback for very long or over-budget T9 digit runs.
    private func greedyFullSpanCandidate(
        locks: [T9LockedSegment],
        cleanUnlocked: String
    ) -> (text: String, reading: String)? {
        var chars: [Character] = []
        var readings: [String] = []
        for lock in locks {
            if let top = byPinyin[lock.pinyin]?.first {
                chars.append(top.char)
                readings.append(top.pinyin)
            }
        }
        for chunk in cleanUnlocked.split(separator: "'") {
            let syllables = T9PinyinSession.bestPinyinSegmentation(for: String(chunk))
            for syl in syllables {
                if let top = byPinyin[syl]?.first {
                    chars.append(top.char)
                    readings.append(top.pinyin)
                } else if let first = syl.first, let d = T9PinyinSession.digits(for: String(first)).first,
                          let top = byInitialDigit[d]?.first {
                    chars.append(top.char)
                    readings.append(top.pinyin)
                }
            }
        }
        guard !chars.isEmpty else { return nil }
        return (String(chars), readings.joined(separator: " "))
    }
}
