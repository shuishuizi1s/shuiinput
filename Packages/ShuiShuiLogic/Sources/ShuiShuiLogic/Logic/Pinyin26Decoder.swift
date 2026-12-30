import Foundation

/// 26-key Full Pinyin correction level mapped from Rime schema IDs.
public enum Pinyin26CorrectionLevel: Equatable, Sendable {
    case off       // shuishui_pinyin
    case standard  // shuishui_pinyin_smart
    case enhanced  // shuishui_pinyin_typo
}

/// A decoded 26-key Pinyin candidate with its exact consumed letter count in the raw input.
public struct Pinyin26Entry: Equatable, Sendable {
    public let text: String
    public let reading: String
    public let consumedLength: Int
    public let isFullSpan: Bool
    public let isEmojiOrSymbol: Bool
    public let isTypoCorrection: Bool
}

internal extension T9SentenceDecoder {
    private static let qwertyNeighbors: [UInt8: [UInt8]] = [
        97:  [113, 119, 115, 122],             // a -> q w s z
        98:  [118, 103, 104, 110],             // b -> v g h n
        99:  [120, 100, 102, 118],             // c -> x d f v
        100: [115, 101, 114, 102, 99, 120],    // d -> s e r f c x
        101: [119, 114, 100, 115],             // e -> w r d s
        102: [100, 114, 116, 103, 118, 99],    // f -> d r t g v c
        103: [102, 116, 121, 104, 98, 118],    // g -> f t y h b v
        104: [103, 121, 117, 106, 110, 98],    // h -> g y u j n b
        105: [117, 111, 107, 106],             // i -> u o k j
        106: [104, 117, 105, 107, 109, 110],   // j -> h u i k m n
        107: [106, 105, 111, 108, 109],        // k -> j i o l m
        108: [107, 111, 112],                  // l -> k o p
        109: [110, 106, 107],                  // m -> n j k
        110: [98, 104, 106, 109],              // n -> b h j m
        111: [105, 112, 108, 107],             // o -> i p l k
        112: [111, 108],                       // p -> o l
        113: [119, 97],                        // q -> w a
        114: [101, 116, 102, 100],             // r -> e t f d
        115: [97, 119, 101, 100, 120, 122],    // s -> a w e d x z
        116: [114, 121, 103, 102],             // t -> r y g f
        117: [121, 105, 106, 104],             // u -> y i j h
        118: [99, 102, 103, 98],               // v -> c f g b
        119: [113, 101, 115, 97],              // w -> q e s a
        120: [122, 115, 100, 99],              // x -> z s d c
        121: [116, 117, 104, 103],             // y -> t u h g
        122: [97, 115, 120],                   // z -> a s x
    ]

    private static let hansToHantPinyin = StringTransform(rawValue: "Hans-Hant")

    /// Fast O(N) DP check whether a pure lowercase ASCII string can be segmented into valid Mandarin syllables.
    func canSegmentExactPinyin(_ code: String) -> Bool {
        let chars = Array(code)
        let n = chars.count
        guard n > 0 else { return false }
        var dp = Array(repeating: false, count: n + 1)
        dp[0] = true
        for i in 0..<n where dp[i] {
            let maxLen = min(6, n - i)
            for len in 1...maxLen {
                let sub = String(chars[i..<(i + len)])
                if byPinyin[sub] != nil {
                    dp[i + len] = true
                }
            }
        }
        return dp[n]
    }

    /// Builds exact-pinyin word-lattice hyperedges by querying `Mandarin.t9`'s T9-keyed word-lattice
    /// and filtering to words whose exact syllable spelling matches the typed letters.
    private func buildExactPinyinWordEdges(
        code: String,
        charGraph: [[Edge]],
        words: UnsafeBufferPointer<UInt64>,
        userFreq: [String: [String: Int]]
    ) -> [[WordEdge]] {
        let totalNodes = charGraph.count
        var wordGraph = Array(repeating: [WordEdge](), count: totalNodes)
        guard latticeCount > 0 || !userFreq.isEmpty else { return wordGraph }

        let hasUserFreq = !userFreq.isEmpty
        var node = 0
        for chunk in code.split(separator: "'") {
            let chunkStr = String(chunk)
            let chunkBytes = Array(chunkStr.utf8)
            let chunkLen = chunkBytes.count
            let chunkT9Str = T9PinyinSession.digits(for: chunkStr)
            let chunkT9Indices = Array(chunkT9Str.indices)
            var chunkDigits = [UInt64](repeating: 0, count: chunkLen)
            for idx in 0..<chunkLen {
                let b = chunkBytes[idx]
                let d: UInt64
                switch b {
                case 97...99: d = 0   // a b c
                case 100...102: d = 1 // d e f
                case 103...105: d = 2 // g h i
                case 106...108: d = 3 // j k l
                case 109...111: d = 4 // m n o
                case 112...115: d = 5 // p q r s
                case 116...118: d = 6 // t u v
                default: d = 7        // w x y z
                }
                chunkDigits[idx] = d
            }
            let chunkIndices = Array(chunk.indices)
            for localStart in 0..<chunkLen {
                guard !charGraph[node + localStart].isEmpty else { continue }
                let maxSpan = min(19, chunkLen - localStart)
                guard maxSpan >= 3 else { continue }
                var packed: UInt64 = (chunkDigits[localStart] << 3) | chunkDigits[localStart + 1]
                for span in 3...maxSpan {
                    packed = (packed << 3) | chunkDigits[localStart + span - 1]
                    let endNode = node + localStart + span
                    guard endNode == totalNodes || !charGraph[endNode].isEmpty else { continue }
                    let startIdx = chunkIndices[localStart]
                    let endIdx = localStart + span < chunkLen ? chunkIndices[localStart + span] : chunk.endIndex
                    let slice = chunk[startIdx..<endIdx]
                    var seenWords = Set<String>()

                    if latticeCount > 0 {
                        let key = (UInt64(span) << 57) | packed
                        let t9Start = chunkT9Indices[localStart]
                        let t9End = localStart + span < chunkT9Indices.count ? chunkT9Indices[localStart + span] : chunkT9Str.endIndex
                        let matches = lookupWordLattice(key, digitsSlice: chunkT9Str[t9Start..<t9End], in: words, limit: 24)
                        if !matches.isEmpty {
                            for match in matches {
                                let joinedPinyin = match.letters.map(\.pinyin).joined()
                                guard joinedPinyin == slice else { continue }
                                let text = String(match.letters.map(\.char))
                                if seenWords.insert(text).inserted {
                                    let wKey = Self.packWordKey(match.letters)
                                    wordGraph[node + localStart].append(
                                        WordEdge(end: endNode, letters: match.letters, tier: match.tier, wordKey: wKey)
                                    )
                                }
                            }
                        }
                    }

                    if hasUserFreq, let learned = userFreq[String(slice)], !learned.isEmpty {
                        for (wordText, count) in learned.sorted(by: { $0.value > $1.value }).prefix(3) {
                            guard !seenWords.contains(wordText) else { continue }
                            let letters = wordText.compactMap { byChar[$0] }
                            guard letters.count == wordText.count else { continue }
                            seenWords.insert(wordText)
                            let wKey = Self.packWordKey(letters)
                            let boostTier = min(15, 10 + min(5, count))
                            wordGraph[node + localStart].append(
                                WordEdge(end: endNode, letters: letters, tier: boostTier, wordKey: wKey)
                            )
                        }
                    }
                }
            }
            node += chunkLen
        }
        return wordGraph
    }

    /// Builds a 26-key exact-pinyin + optional 1-letter initial edge graph.
    private func buildPinyin26Graph(code: String, allowInitials: Bool) -> [[Edge]] {
        var graph = [[Edge]]()
        let chunks = code.split(separator: "'")
        for chunk in chunks {
            for i in chunk.indices {
                var nodeEdges = [Edge]()
                let tail = chunk[i...]
                for length in 1...min(6, tail.count) {
                    let key = String(tail.prefix(length))
                    if let choices = byPinyin[key] {
                        nodeEdges.append(Edge(end: graph.count + length, choices: choices, penalty: 0, isInitial: false))
                    }
                }
                if allowInitials, let firstChar = tail.first {
                    let initialChoices = exactPinyinInitialLetters(for: firstChar)
                    if !initialChoices.isEmpty {
                        nodeEdges.append(Edge(end: graph.count + 1, choices: initialChoices, penalty: -18, isInitial: true))
                    }
                }
                graph.append(nodeEdges)
            }
        }
        return graph
    }

    /// Returns top characters whose pinyin starts with exact letter `ch` (e.g. `h` -> 好/很/会/和...).
    private func exactPinyinInitialLetters(for ch: Character) -> [Letter] {
        let s = String(ch)
        var bestByID: [Int: Letter] = [:]
        for (py, list) in byPinyin where py.hasPrefix(s) {
            for letter in list.prefix(10) {
                if let existing = bestByID[letter.id] {
                    if letter.prior > existing.prior {
                        bestByID[letter.id] = letter
                    }
                } else {
                    bestByID[letter.id] = letter
                }
            }
        }
        return Array(bestByID.values.sorted { $0.prior > $1.prior }.prefix(28))
    }

    /// Decodes a 26-key full-pinyin input string into ranked full-span candidates, typo corrections,
    /// prefix words, and leading single characters (including 8105 rare chars).
    func decodePinyin26Pool(
        rawCode: String,
        correctionLevel: Pinyin26CorrectionLevel,
        precedingContext: String,
        enableEmoji: Bool,
        traditionalChinese: Bool,
        userFreq: [String: [String: Int]],
        maxCount: Int
    ) -> [Pinyin26Entry] {
        let lowered = rawCode.lowercased().replacingOccurrences(of: "ü", with: "v")
        let cleanCode = lowered.hasSuffix("'") ? String(lowered.dropLast()) : lowered
        let letterCount = cleanCode.filter { $0 != "'" }.count
        guard letterCount > 0, maxCount > 0 else { return [] }

        let context = context(from: precedingContext)
        let resources = T9StandaloneResources.shared

        var results: [Pinyin26Entry] = []
        results.reserveCapacity(min(maxCount, 64))
        var seenTexts = Set<String>()

        func appendEntry(
            _ text: String,
            reading: String,
            consumedLength: Int,
            isFullSpan: Bool,
            isEmojiOrSymbol: Bool = false,
            isTypoCorrection: Bool = false
        ) {
            guard results.count < maxCount, !text.isEmpty, seenTexts.insert(text).inserted else { return }
            results.append(Pinyin26Entry(
                text: text,
                reading: reading,
                consumedLength: consumedLength,
                isFullSpan: isFullSpan,
                isEmojiOrSymbol: isEmojiOrSymbol,
                isTypoCorrection: isTypoCorrection
            ))
        }

        // 0. User-learned exact matches for the full input string (highest priority for personal words).
        let compactCode = cleanCode.replacingOccurrences(of: "'", with: "")
        if let learned = userFreq[compactCode], !learned.isEmpty {
            for (word, _) in learned.sorted(by: { $0.value > $1.value }).prefix(2) {
                appendEntry(word, reading: cleanCode, consumedLength: rawCode.count, isFullSpan: true)
            }
        }

        // 1. Exact full-pinyin Viterbi + Word-Lattice decoding.
        var bestFullLetters: [Letter] = []
        var bestFullScore: Int? = nil
        var graph = buildPinyin26Graph(code: cleanCode, allowInitials: false)
        let totalNodes = graph.count
        var canReachEnd = false
        if totalNodes > 0 && !graph[0].isEmpty {
            var fwd = [Bool](repeating: false, count: totalNodes + 1)
            fwd[0] = true
            for i in 0..<totalNodes where fwd[i] {
                for e in graph[i] {
                    fwd[e.end] = true
                }
            }
            canReachEnd = fwd[totalNodes]
            if canReachEnd {
                var bwd = [Bool](repeating: false, count: totalNodes + 1)
                bwd[totalNodes] = true
                for i in stride(from: totalNodes - 1, through: 0, by: -1) {
                    guard fwd[i] else {
                        graph[i].removeAll(keepingCapacity: false)
                        continue
                    }
                    var kept: [Edge] = []
                    for e in graph[i] where bwd[e.end] {
                        kept.append(e)
                        bwd[i] = true
                    }
                    graph[i] = kept
                }
            }
        }

        if canReachEnd {
            let (finalPaths, wordGraph) = data.withUnsafeBytes { bytes -> ([Path], [[WordEdge]]) in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wg = buildExactPinyinWordEdges(code: cleanCode, charGraph: graph, words: words, userFreq: userFreq)
                let (paths, _) = decode(
                    graph,
                    wordGraph: wg,
                    native: [],
                    context: context,
                    grammar: T9SentenceDecoder.wanxiangGrammar,
                    exactPinyinMode: true,
                    table: table,
                    words: words
                )
                return (paths, wg)
            }

            if let best = finalPaths.first {
                bestFullLetters = best.letters
                bestFullScore = best.score
                let scoreFloor = best.score - (best.letters.count <= 2 ? 36 : 48)
                var fullAdded = 0
                for path in finalPaths {
                    guard fullAdded < 6, path.score >= scoreFloor else { break }
                    let text = String(path.letters.map(\.char))
                    let reading = path.letters.map(\.pinyin).joined(separator: " ")
                    appendEntry(text, reading: reading, consumedLength: rawCode.count, isFullSpan: true)
                    fullAdded += 1
                }
            }

            // 1b. Exact full-span multi-char lattice words (2..4 char alternatives).
            if !cleanCode.contains("'"), (3...19).contains(cleanCode.count) {
                let t9Str = T9PinyinSession.digits(for: cleanCode)
                if let fullKey = Self.encodeDigitKey(t9Str[...]) {
                    let exactWords = data.withUnsafeBytes { bytes in
                        lookupWordLattice(fullKey, digitsSlice: t9Str[...], in: bytes.bindMemory(to: UInt64.self), limit: 24)
                    }
                    let scoredExact: [(text: String, reading: String, score: Int)] = exactWords.compactMap { match in
                        guard match.letters.map(\.pinyin).joined() == cleanCode else { return nil }
                        let text = String(match.letters.map(\.char))
                        guard !seenTexts.contains(text) else { return nil }
                        let reading = match.letters.map(\.pinyin).joined(separator: " ")
                        let s = shortScore(text, context: context, precedingText: precedingContext) ?? (match.tier * 10)
                        return (text, reading, s)
                    }.sorted { $0.score > $1.score }
                    for item in scoredExact.prefix(8) {
                        appendEntry(item.text, reading: item.reading, consumedLength: rawCode.count, isFullSpan: true)
                    }
                }
            }

            // 1c. Prefix multi-char words from best sentence & wordGraph[0] (for partial commit).
            if bestFullLetters.count >= 3 {
                for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 2, by: -1) {
                    let slice = bestFullLetters.prefix(prefixLen)
                    let text = String(slice.map(\.char))
                    if phraseTier(text) >= 4 || prefixLen == 2 {
                        let reading = slice.map(\.pinyin).joined(separator: " ")
                        let consumed = consumedRawLength(forSyllables: slice.map(\.pinyin), in: rawCode)
                        appendEntry(text, reading: reading, consumedLength: consumed, isFullSpan: false)
                    }
                }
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
                    let consumed = consumedRawLength(forSyllables: wEdge.letters.map(\.pinyin), in: rawCode)
                    appendEntry(text, reading: reading, consumedLength: consumed, isFullSpan: false)
                }
            }
        }

        // 2. 26-key Typo Correction (transposition, extra letter, QWERTY neighbor) for standard/enhanced modes.
        if correctionLevel != .off, !cleanCode.contains("'"), (4...20).contains(cleanCode.count) {
            let bestExactText = bestFullLetters.isEmpty ? "" : String(bestFullLetters.map(\.char))
            let bestExactIsKnownWord = bestExactText.count >= 2 && phraseTier(bestExactText) >= 5
            let needsCorrection = bestFullLetters.isEmpty
                || (!bestExactIsKnownWord && (bestFullScore ?? Int.min) < -24 * max(1, bestFullLetters.count))
            if needsCorrection {
                let typoHits = decodePinyin26TypoVariants(
                    code: cleanCode,
                    enhanced: correctionLevel == .enhanced,
                    context: context,
                    userFreq: userFreq
                )
                for (idx, hit) in typoHits.prefix(2).enumerated() {
                    let beatsObscureExact = !bestExactIsKnownWord
                        && (bestFullScore.map { hit.score >= $0 + 28 } ?? true)
                    if idx == 0 && (bestFullLetters.isEmpty || beatsObscureExact) {
                        // Promote top typo fix to #0 when raw input has no valid segmentation (zhognguo -> 中国)
                        // or beats an accidental obscure split (nihaao -> 你哈傲 vs 你好).
                        if seenTexts.insert(hit.text).inserted {
                            results.insert(
                                Pinyin26Entry(
                                    text: hit.text,
                                    reading: hit.reading,
                                    consumedLength: rawCode.count,
                                    isFullSpan: true,
                                    isEmojiOrSymbol: false,
                                    isTypoCorrection: true
                                ),
                                at: 0
                            )
                            if results.count > maxCount { results.removeLast() }
                        }
                    } else {
                        appendEntry(
                            hit.text,
                            reading: hit.reading,
                            consumedLength: rawCode.count,
                            isFullSpan: true,
                            isTypoCorrection: true
                        )
                    }
                }
            }
        }

        // 3. Initial abbreviations (e.g. `nh` -> 你好, `wsm` -> 为什么, `zhongg` -> 中国, `nih` -> 你好).
        if !cleanCode.contains("'"), (2...12).contains(cleanCode.count) {
            let shouldTryAbbrev = bestFullLetters.isEmpty
                || (cleanCode.count <= 4 && byPinyin[cleanCode] == nil)
            if shouldTryAbbrev {
                let abbrevHits = decodePinyin26Abbreviations(
                    code: cleanCode,
                    context: context,
                    hasExactFull: !bestFullLetters.isEmpty
                )
                for (idx, hit) in abbrevHits.prefix(3).enumerated() {
                    if bestFullLetters.isEmpty && idx == 0 && results.first?.isTypoCorrection != true {
                        if seenTexts.insert(hit.text).inserted {
                            results.insert(
                                Pinyin26Entry(
                                    text: hit.text,
                                    reading: hit.reading,
                                    consumedLength: rawCode.count,
                                    isFullSpan: true,
                                    isEmojiOrSymbol: false,
                                    isTypoCorrection: false
                                ),
                                at: 0
                            )
                            if results.count > maxCount { results.removeLast() }
                        }
                    } else {
                        appendEntry(hit.text, reading: hit.reading, consumedLength: rawCode.count, isFullSpan: true)
                    }
                }
            }
        }

        // 4. Incomplete / mid-syllable prefix words (e.g. `beijin` -> prefix `bei` or `nihaoj` -> `你好`).
        if bestFullLetters.isEmpty, let firstChunk = cleanCode.split(separator: "'").first, firstChunk.count >= 3 {
            let maxSpan = min(19, firstChunk.count)
            var prefixHits: [(span: Int, tier: Int, text: String, reading: String)] = []
            data.withUnsafeBytes { bytes in
                let words = bytes.bindMemory(to: UInt64.self)
                for span in stride(from: maxSpan, through: 3, by: -1) {
                    let sliceStr = String(firstChunk.prefix(span))
                    let t9Str = T9PinyinSession.digits(for: sliceStr)
                    guard let key = Self.encodeDigitKey(t9Str[...]) else { continue }
                    let matches = lookupWordLattice(key, digitsSlice: t9Str[...], in: words, limit: 6)
                    for m in matches where m.letters.map(\.pinyin).joined() == sliceStr {
                        let text = String(m.letters.map(\.char))
                        let reading = m.letters.map(\.pinyin).joined(separator: " ")
                        prefixHits.append((span, m.tier, text, reading))
                    }
                    if prefixHits.count >= 6 { break }
                }
            }
            prefixHits.sort { a, b in
                if a.span != b.span { return a.span > b.span }
                return a.tier > b.tier
            }
            for hit in prefixHits.prefix(6) {
                let isFull = (hit.span == letterCount)
                appendEntry(
                    hit.text,
                    reading: hit.reading,
                    consumedLength: isFull ? rawCode.count : hit.span,
                    isFullSpan: isFull
                )
            }
        }

        // 5. Leading-syllable single characters (4,093 hot chars + 4,343 extra 8105 rare chars).
        if results.count < maxCount, let firstChunk = cleanCode.split(separator: "'").first, !firstChunk.isEmpty {
            var addedSpans = Set<Int>()
            var spansToEmit: [Int] = []
            if let bestSyl = bestFullLetters.first?.pinyin, firstChunk.hasPrefix(bestSyl) {
                spansToEmit.append(bestSyl.count)
                addedSpans.insert(bestSyl.count)
            }
            for span in stride(from: min(6, firstChunk.count), through: 1, by: -1) where !addedSpans.contains(span) {
                let key = String(firstChunk.prefix(span))
                if byPinyin[key] != nil || resources.extraByPinyin[key] != nil {
                    spansToEmit.append(span)
                    addedSpans.insert(span)
                }
            }
            if spansToEmit.isEmpty, let firstChar = firstChunk.first {
                // Single consonant or incomplete prefix like "zh", "ch", "sh", "b" -> show matching initial chars.
                let prefixStr = String(firstChunk)
                var prefixLetters: [Letter] = []
                for (py, list) in byPinyin where py.hasPrefix(prefixStr) {
                    prefixLetters.append(contentsOf: list.prefix(6))
                }
                let consumedSpan: Int
                if prefixLetters.isEmpty {
                    prefixLetters = exactPinyinInitialLetters(for: firstChar)
                    consumedSpan = 1
                } else {
                    consumedSpan = firstChunk.count
                }
                let sorted = prefixLetters.sorted { $0.prior > $1.prior }
                let isFull = (consumedSpan == letterCount)
                for letter in sorted {
                    guard results.count < maxCount else { break }
                    appendEntry(
                        String(letter.char),
                        reading: letter.pinyin,
                        consumedLength: isFull ? rawCode.count : consumedSpan,
                        isFullSpan: isFull
                    )
                }
            } else {
                for span in spansToEmit {
                    guard results.count < maxCount else { break }
                    let key = String(firstChunk.prefix(span))
                    let isFull = (span == letterCount)
                    let consumed = isFull ? rawCode.count : span
                    let primary = byPinyin[key] ?? []
                    let scoredPrimary = primary.map { letter -> (letter: Letter, score: Int) in
                        let s = shortScore(String(letter.char), context: context, precedingText: precedingContext) ?? letter.prior
                        return (letter, s + (letter.isRareReading ? -16 : 0))
                    }.sorted { $0.score > $1.score }
                    for entry in scoredPrimary {
                        guard results.count < maxCount else { break }
                        appendEntry(String(entry.letter.char), reading: key, consumedLength: consumed, isFullSpan: isFull)
                    }
                    if let extras = resources.extraByPinyin[key] {
                        for ch in extras {
                            guard results.count < maxCount else { break }
                            appendEntry(String(ch), reading: key, consumedLength: consumed, isFullSpan: isFull)
                        }
                    }
                }
            }
        }

        // 6. Optional Emoji / Symbol suggestions.
        if enableEmoji, !results.isEmpty {
            var withExtras: [Pinyin26Entry] = []
            withExtras.reserveCapacity(min(maxCount, results.count + 4))
            var injected = 0
            for (idx, item) in results.enumerated() {
                withExtras.append(item)
                if idx < 4, injected < 4, item.isFullSpan {
                    let extras = (resources.emojiMap[item.text] ?? []) + (resources.symbolMap[item.text] ?? [])
                    for sym in extras.prefix(2) {
                        guard withExtras.count < maxCount, seenTexts.insert(sym).inserted else { continue }
                        withExtras.append(Pinyin26Entry(
                            text: sym,
                            reading: item.reading,
                            consumedLength: item.consumedLength,
                            isFullSpan: item.isFullSpan,
                            isEmojiOrSymbol: true,
                            isTypoCorrection: false
                        ))
                        injected += 1
                    }
                }
                if withExtras.count >= maxCount { break }
            }
            results = withExtras
        }

        // 7. Optional Traditional Chinese transform.
        if traditionalChinese {
            results = results.map { item in
                guard !item.isEmojiOrSymbol else { return item }
                let trad = item.text.applyingTransform(Self.hansToHantPinyin, reverse: false) ?? item.text
                guard trad != item.text else { return item }
                return Pinyin26Entry(
                    text: trad,
                    reading: item.reading,
                    consumedLength: item.consumedLength,
                    isFullSpan: item.isFullSpan,
                    isEmojiOrSymbol: false,
                    isTypoCorrection: item.isTypoCorrection
                )
            }
        }

        return results
    }

    private func decodePinyin26TypoVariants(
        code: String,
        enhanced: Bool,
        context: Context,
        userFreq: [String: [String: Int]]
    ) -> [(text: String, reading: String, score: Int)] {
        let bytes = Array(code.utf8)
        let n = bytes.count
        var candidates: [(variant: String, penalty: Int)] = []
        var seen = Set<String>([code])

        // 1. Adjacent transpositions (e.g. zhognguo -> zhongguo, jintina -> jintian).
        for i in 0..<(n - 1) where bytes[i] != bytes[i + 1] {
            var copy = bytes
            copy.swapAt(i, i + 1)
            let v = String(decoding: copy, as: UTF8.self)
            if seen.insert(v).inserted, canSegmentExactPinyin(v) {
                candidates.append((v, -10))
            }
        }

        // 2. Single-letter deletions (extra accidental keystroke, e.g. nihaao -> nihao).
        if n >= 5 {
            for i in 0..<n {
                var copy = bytes
                copy.remove(at: i)
                let v = String(decoding: copy, as: UTF8.self)
                if seen.insert(v).inserted, canSegmentExactPinyin(v) {
                    candidates.append((v, -14))
                }
            }
        }

        // 3. QWERTY neighbor substitutions (e.g. nihso -> nihao, nijao -> nihao).
        let maxNeighborVariants = enhanced ? 8 : 4
        var neighborAdded = 0
        for i in 0..<n {
            guard neighborAdded < maxNeighborVariants else { break }
            guard let neighbors = Self.qwertyNeighbors[bytes[i]] else { continue }
            for nb in neighbors {
                var copy = bytes
                copy[i] = nb
                let v = String(decoding: copy, as: UTF8.self)
                if seen.insert(v).inserted, canSegmentExactPinyin(v) {
                    candidates.append((v, -14))
                    neighborAdded += 1
                    if neighborAdded >= maxNeighborVariants { break }
                }
            }
        }

        guard !candidates.isEmpty else { return [] }
        let limit = enhanced ? 8 : 4
        var scored: [(text: String, reading: String, score: Int)] = []
        var seenText = Set<String>()

        for item in candidates.prefix(limit) {
            let graph = buildPinyin26Graph(code: item.variant, allowInitials: false)
            guard !graph.isEmpty, !graph[0].isEmpty else { continue }
            let paths = data.withUnsafeBytes { bytes -> [Path] in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wg = buildExactPinyinWordEdges(code: item.variant, charGraph: graph, words: words, userFreq: userFreq)
                return decode(graph, wordGraph: wg, native: [], context: context, budgetLimit: 24_000, heuristicBudgetLimit: 20_000, table: table, words: words).0
            }
            if let best = paths.first {
                let text = String(best.letters.map(\.char))
                guard seenText.insert(text).inserted else { continue }
                let reading = best.letters.map(\.pinyin).joined(separator: " ")
                scored.append((text, reading, best.score + item.penalty))
            }
        }
        return scored.sorted { $0.score > $1.score }
    }

    private func decodePinyin26Abbreviations(
        code: String,
        context: Context,
        hasExactFull: Bool
    ) -> [(text: String, reading: String, score: Int)] {
        let t9Digits = T9PinyinSession.digits(for: code)
        var scored: [(text: String, reading: String, score: Int)] = []
        var seen = Set<String>()

        // 1. Exact pure-initial abbreviations (2..4 letters, e.g. nh -> 你好, wsm -> 为什么).
        if (2...4).contains(code.count) {
            let entries = lookupExactAbbrevs(digits: t9Digits)
            let codeChars = Array(code)
            for entry in entries {
                let syls = entry.reading.split(separator: " ")
                guard syls.count == codeChars.count else { continue }
                var matches = true
                for i in 0..<codeChars.count {
                    if syls[i].first != codeChars[i] {
                        matches = false
                        break
                    }
                }
                guard matches, seen.insert(entry.text).inserted else { continue }
                let lm = phraseScore(entry.text, context: context) ?? -40
                scored.append((entry.text, entry.reading, entry.priority + lm / 4))
            }
        }

        // 2. Mixed full-syllable + initial DAG (e.g. `zhongg` -> 中国, `wojint` -> 我今天).
        if !hasExactFull, (3...12).contains(code.count), scored.count < 3 {
            let graph = buildPinyin26Graph(code: code, allowInitials: true)
            if !graph.isEmpty, !graph[0].isEmpty {
                let paths = data.withUnsafeBytes { bytes -> [Path] in
                    let table = bytes.bindMemory(to: UInt32.self)
                    let words = bytes.bindMemory(to: UInt64.self)
                    let wg = buildExactPinyinWordEdges(code: code, charGraph: graph, words: words, userFreq: [:])
                    return decode(graph, wordGraph: wg, native: [], context: context, budgetLimit: 24_000, heuristicBudgetLimit: 20_000, table: table, words: words).0
                }
                for path in paths.prefix(2) {
                    let text = String(path.letters.map(\.char))
                    guard (2...8).contains(text.count), seen.insert(text).inserted else { continue }
                    let reading = path.letters.map(\.pinyin).joined(separator: " ")
                    scored.append((text, reading, path.score))
                }
            }
        }

        return scored.sorted { $0.score > $1.score }
    }

    /// Decodes a Double Pinyin input string (`flypy`, `zrm`, `mspy`, `sogou`) directly over a
    /// syllable-level DAG with full Word-Lattice + `WanxiangGrammar` Beam Search, preserving exact
    /// raw double-pinyin key lengths for partial commit and backspace.
    func decodeDoublePinyinPool(
        rawCode: String,
        scheme: DoublePinyinTranslator.Scheme,
        precedingContext: String,
        enableEmoji: Bool,
        traditionalChinese: Bool,
        userFreq: [String: [String: Int]],
        maxCount: Int
    ) -> [Pinyin26Entry] {
        let lowered = rawCode.lowercased()
        let (syllableChoices, trailingInitial) = DoublePinyinTranslator.segment(lowered, scheme: scheme)
        guard !syllableChoices.isEmpty || trailingInitial != nil, maxCount > 0 else { return [] }

        let ctx = context(from: precedingContext)
        let resources = T9StandaloneResources.shared
        var results: [Pinyin26Entry] = []
        results.reserveCapacity(min(maxCount, 64))
        var seenTexts = Set<String>()

        func appendEntry(
            _ text: String,
            reading: String,
            consumedLength: Int,
            isFullSpan: Bool,
            isEmojiOrSymbol: Bool = false
        ) {
            guard results.count < maxCount, !text.isEmpty, seenTexts.insert(text).inserted else { return }
            results.append(Pinyin26Entry(
                text: text,
                reading: reading,
                consumedLength: consumedLength,
                isFullSpan: isFullSpan,
                isEmojiOrSymbol: isEmojiOrSymbol,
                isTypoCorrection: false
            ))
        }

        // Helper mapping N double-pinyin syllables (2*N raw keys) to consumed rawCode count (accounting for `'`).
        func consumedRawKeys(forSyllableCount sylCount: Int) -> Int {
            var needed = sylCount * 2
            var count = 0
            for ch in rawCode {
                if ch == "'" {
                    count += 1
                    continue
                }
                guard needed > 0 else { break }
                needed -= 1
                count += 1
            }
            let idx = rawCode.index(rawCode.startIndex, offsetBy: min(count, rawCode.count))
            if idx < rawCode.endIndex, rawCode[idx] == "'" {
                count += 1
            }
            return count
        }

        // 0. User-learned exact matches on full double-pinyin key (when no trailing incomplete key).
        let compactDouble = lowered.replacingOccurrences(of: "'", with: "")
        if trailingInitial == nil, let learned = userFreq[compactDouble], !learned.isEmpty {
            for (word, _) in learned.sorted(by: { $0.value > $1.value }).prefix(2) {
                let primaryReading = DoublePinyinTranslator.primaryFullPinyin(for: compactDouble, scheme: scheme) ?? rawCode
                appendEntry(word, reading: primaryReading, consumedLength: rawCode.count, isFullSpan: true)
            }
        }

        // Build syllable-node DAG: node `i` corresponds to syllable index `i` (0..<sylCount).
        let sylCount = syllableChoices.count
        let allPairsValid = sylCount > 0 && syllableChoices.allSatisfy { !$0.isEmpty }
        var bestFullLetters: [Letter] = []

        if allPairsValid {
            var graph = Array(repeating: [Edge](), count: sylCount)
            for i in 0..<sylCount {
                var mergedByID: [Int: Letter] = [:]
                for syl in syllableChoices[i] {
                    if let list = byPinyin[syl] {
                        for letter in list {
                            if let existing = mergedByID[letter.id] {
                                if letter.prior > existing.prior {
                                    mergedByID[letter.id] = letter
                                }
                            } else {
                                mergedByID[letter.id] = letter
                            }
                        }
                    }
                }
                let sortedChoices = mergedByID.values.sorted { $0.prior > $1.prior }
                if !sortedChoices.isEmpty {
                    graph[i].append(Edge(end: i + 1, choices: sortedChoices, penalty: 0, isInitial: false))
                }
            }

            let canReachEnd = graph.allSatisfy { !$0.isEmpty }
            if canReachEnd {
                // Build word-lattice edges for spans of 2..5 syllables.
                let (finalPaths, wordGraph) = data.withUnsafeBytes { bytes -> ([Path], [[WordEdge]]) in
                    let table = bytes.bindMemory(to: UInt32.self)
                    let words = bytes.bindMemory(to: UInt64.self)
                    var wg = Array(repeating: [WordEdge](), count: sylCount)

                    for start in 0..<sylCount {
                        let maxSpan = min(5, sylCount - start)
                        guard maxSpan >= 2 else { continue }
                        for span in 2...maxSpan {
                            // Enumerate Cartesian product of syllable options for this span (capped at 4 combinations).
                            var combos: [[String]] = [[]]
                            for offset in 0..<span {
                                let opts = syllableChoices[start + offset]
                                var nextCombos: [[String]] = []
                                for prefix in combos {
                                    for opt in opts {
                                        nextCombos.append(prefix + [opt])
                                        if nextCombos.count >= 4 { break }
                                    }
                                    if nextCombos.count >= 4 { break }
                                }
                                combos = nextCombos
                            }
                            var seenWords = Set<String>()
                            for combo in combos {
                                let joined = combo.joined()
                                guard (3...19).contains(joined.count) else { continue }
                                let t9Str = T9PinyinSession.digits(for: joined)
                                if latticeCount > 0, let key = Self.encodeDigitKey(t9Str[...]) {
                                    let matches = lookupWordLattice(key, digitsSlice: t9Str[...], in: words, limit: 24)
                                    for match in matches {
                                        guard match.letters.map(\.pinyin).joined() == joined else { continue }
                                        let text = String(match.letters.map(\.char))
                                        if seenWords.insert(text).inserted {
                                            let wKey = Self.packWordKey(match.letters)
                                            wg[start].append(WordEdge(end: start + span, letters: match.letters, tier: match.tier, wordKey: wKey))
                                        }
                                    }
                                }
                                // Also check user-learned words keyed by full pinyin.
                                if let learned = userFreq[joined], !learned.isEmpty {
                                    for (wordText, count) in learned.sorted(by: { $0.value > $1.value }).prefix(2) {
                                        guard !seenWords.contains(wordText) else { continue }
                                        let letters = wordText.compactMap { byChar[$0] }
                                        guard letters.count == wordText.count else { continue }
                                        seenWords.insert(wordText)
                                        let wKey = Self.packWordKey(letters)
                                        let boostTier = min(15, 10 + min(5, count))
                                        wg[start].append(WordEdge(end: start + span, letters: letters, tier: boostTier, wordKey: wKey))
                                    }
                                }
                            }
                        }
                    }

                    let (paths, _) = decode(
                        graph,
                        wordGraph: wg,
                        native: [],
                        context: ctx,
                        grammar: T9SentenceDecoder.wanxiangGrammar,
                        exactPinyinMode: true,
                        table: table,
                        words: words
                    )
                    return (paths, wg)
                }

                let fullConsumed = consumedRawKeys(forSyllableCount: sylCount)
                let isCompleteInput = trailingInitial == nil

                if let best = finalPaths.first {
                    bestFullLetters = best.letters
                    let scoreFloor = best.score - (best.letters.count <= 2 ? 36 : 48)
                    var fullAdded = 0
                    for path in finalPaths {
                        guard fullAdded < 6, path.score >= scoreFloor else { break }
                        let text = String(path.letters.map(\.char))
                        let reading = path.letters.map(\.pinyin).joined(separator: " ")
                        appendEntry(text, reading: reading, consumedLength: fullConsumed, isFullSpan: isCompleteInput)
                        fullAdded += 1
                    }
                }

                // Prefix multi-char words for partial commit.
                if bestFullLetters.count >= 3 {
                    for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 2, by: -1) {
                        let slice = bestFullLetters.prefix(prefixLen)
                        let text = String(slice.map(\.char))
                        if phraseTier(text) >= 4 || prefixLen == 2 {
                            let reading = slice.map(\.pinyin).joined(separator: " ")
                            appendEntry(text, reading: reading, consumedLength: consumedRawKeys(forSyllableCount: prefixLen), isFullSpan: false)
                        }
                    }
                }
                if !wordGraph.isEmpty, !wordGraph[0].isEmpty {
                    let prefixWords = wordGraph[0]
                        .filter { $0.end < sylCount }
                        .sorted { a, b in
                            if a.end != b.end { return a.end > b.end }
                            return a.tier > b.tier
                        }
                    for wEdge in prefixWords.prefix(8) {
                        let text = String(wEdge.letters.map(\.char))
                        let reading = wEdge.letters.map(\.pinyin).joined(separator: " ")
                        appendEntry(text, reading: reading, consumedLength: consumedRawKeys(forSyllableCount: wEdge.end), isFullSpan: false)
                    }
                }

                // Leading single-syllable characters (including 8105 rare chars).
                if let firstSyls = syllableChoices.first {
                    let firstConsumed = consumedRawKeys(forSyllableCount: 1)
                    let isSingleSylComplete = isCompleteInput && sylCount == 1
                    for syl in firstSyls {
                        if let list = byPinyin[syl] {
                            for letter in list {
                                guard results.count < maxCount else { break }
                                appendEntry(String(letter.char), reading: syl, consumedLength: firstConsumed, isFullSpan: isSingleSylComplete)
                            }
                        }
                        if results.count < maxCount, let extras = resources.extraByPinyin[syl] {
                            for extraChar in extras {
                                guard results.count < maxCount else { break }
                                appendEntry(String(extraChar), reading: syl, consumedLength: firstConsumed, isFullSpan: isSingleSylComplete)
                            }
                        }
                    }
                }
            }
        } else if sylCount == 0, let singleKey = trailingInitial {
            // Single initial key typed (e.g. `v` for `zh*` or `n` for `n*`): show top frequent chars.
            let prefixes = DoublePinyinTranslator.initialPrefixes(for: singleKey, scheme: scheme)
            var bestByID: [Int: Letter] = [:]
            for syl in prefixes {
                if let list = byPinyin[syl] {
                    for letter in list.prefix(6) {
                        if let existing = bestByID[letter.id] {
                            if letter.prior > existing.prior { bestByID[letter.id] = letter }
                        } else {
                            bestByID[letter.id] = letter
                        }
                    }
                }
            }
            for letter in bestByID.values.sorted(by: { $0.prior > $1.prior }).prefix(min(maxCount, 20)) {
                appendEntry(String(letter.char), reading: letter.pinyin, consumedLength: rawCode.count, isFullSpan: true)
            }
        }

        // Optional Emoji/Symbol injection on exact top candidate.
        if enableEmoji, trailingInitial == nil, let topText = results.first?.text {
            let emojis = (resources.emojiMap[topText] ?? []) + (resources.symbolMap[topText] ?? [])
            for (idx, emoji) in emojis.prefix(3).enumerated() where results.count < maxCount {
                if seenTexts.insert(emoji).inserted {
                    let insertPos = min(idx + 1, results.count)
                    results.insert(
                        Pinyin26Entry(
                            text: emoji,
                            reading: topText,
                            consumedLength: rawCode.count,
                            isFullSpan: true,
                            isEmojiOrSymbol: true,
                            isTypoCorrection: false
                        ),
                        at: insertPos
                    )
                }
            }
        }

        if traditionalChinese {
            results = results.map { entry in
                guard !entry.isEmojiOrSymbol else { return entry }
                let trad = entry.text.applyingTransform(Self.hansToHantPinyin, reverse: false) ?? entry.text
                return Pinyin26Entry(
                    text: trad,
                    reading: entry.reading,
                    consumedLength: entry.consumedLength,
                    isFullSpan: entry.isFullSpan,
                    isEmojiOrSymbol: entry.isEmojiOrSymbol,
                    isTypoCorrection: entry.isTypoCorrection
                )
            }
        }

        return results
    }

    /// Maps consumed syllable letters back to the exact character count in `rawCode` (accounting for `'`).
    private func consumedRawLength(forSyllables syllables: [String], in rawCode: String) -> Int {
        var needed = syllables.reduce(0) { $0 + $1.count }
        var count = 0
        for ch in rawCode {
            if ch == "'" {
                count += 1
                continue
            }
            guard needed > 0 else { break }
            needed -= 1
            count += 1
        }
        // Also swallow a trailing manual separator immediately after the consumed prefix.
        let idx = rawCode.index(rawCode.startIndex, offsetBy: min(count, rawCode.count))
        if idx < rawCode.endIndex, rawCode[idx] == "'" {
            count += 1
        }
        return count
    }
}
