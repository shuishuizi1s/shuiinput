import Foundation

/// 26-key Full Pinyin correction level mapped from Rime schema IDs.
public enum Pinyin26CorrectionLevel: Equatable, Sendable {
    case off           // shuishui_pinyin
    case conservative  // shuishui_pinyin_conservative
    case standard      // shuishui_pinyin_smart
    case enhanced      // shuishui_pinyin_typo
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

    /// Lazily-built lookup tables for syllable-level typo (transposition / QWERTY neighbor)
    /// and omission (single missing letter) recovery across arbitrary sentence lengths.
    static func releasePinyin26FuzzyTables() {
        Pinyin26FuzzyTables.releaseMemory()
    }

    private final class Pinyin26FuzzyTables: @unchecked Sendable {
        let transpositionMap: [String: [String]]
        let omissionMap: [String: [String]]
        let omissionValidMap: [String: [String]]
        let neighborInvalidMap: [String: [String]]
        let neighborValidMap: [String: [String]]
        /// Phonetic fuzzy pinyin equivalents (z/zh, c/ch, s/sh, n/l, f/h, r/l, an/ang, en/eng, in/ing, ian/iang, uan/uang).
        let phoneticFuzzyMap: [String: [String]]
        /// Strict non-empty prefixes of valid Mandarin pinyin syllables (e.g. "zh", "zho", "xua", "b").
        let validPrefixes: Set<String>

        private static let lock = NSLock()
        private static var cached: Pinyin26FuzzyTables?
        private static var cachedPinyinCount: Int = 0

        static func shared(for byPinyin: [String: [Letter]]) -> Pinyin26FuzzyTables {
            lock.lock()
            if let existing = cached, cachedPinyinCount == byPinyin.count {
                lock.unlock()
                return existing
            }
            lock.unlock()
            let built = Pinyin26FuzzyTables(byPinyin: byPinyin)
            lock.lock()
            cached = built
            cachedPinyinCount = byPinyin.count
            lock.unlock()
            return built
        }

        static func releaseMemory() {
            lock.lock()
            cached = nil
            cachedPinyinCount = 0
            lock.unlock()
        }

        private init(byPinyin: [String: [Letter]]) {
            var trans: [String: [String]] = [:]
            var omit: [String: [String]] = [:]
            var omitValid: [String: [String]] = [:]
            var nbInvalid: [String: [String]] = [:]
            var nbValid: [String: [String]] = [:]

            // Sort valid syllables by their highest character prior so top targets come first.
            let rankedSyllables = byPinyin
                .map { (py: $0.key, topPrior: $0.value.first?.prior ?? -100) }
                .sorted { $0.topPrior > $1.topPrior }

            func insert(_ target: String, into map: inout [String: [String]], key: String, limit: Int) {
                var list = map[key] ?? []
                if list.count < limit, !list.contains(target) {
                    list.append(target)
                    map[key] = list
                }
            }

            for item in rankedSyllables {
                let py = item.py
                let bytes = Array(py.utf8)
                let n = bytes.count

                // 1. Adjacent transpositions (len 2..6)
                if n >= 2 {
                    for i in 0..<(n - 1) where bytes[i] != bytes[i + 1] {
                        var copy = bytes
                        copy.swapAt(i, i + 1)
                        let v = String(decoding: copy, as: UTF8.self)
                        if byPinyin[v] == nil {
                            insert(py, into: &trans, key: v, limit: 3)
                        }
                    }
                }

                // 2. Single-letter omissions (len 3..6 -> missing-letter fragment of len 2..5)
                if n >= 3 {
                    for i in 0..<n {
                        var copy = bytes
                        copy.remove(at: i)
                        let v = String(decoding: copy, as: UTF8.self)
                        if byPinyin[v] == nil {
                            insert(py, into: &omit, key: v, limit: 4)
                        } else if i >= 1, v.count >= 2 {
                            // High-value omissions that accidentally form another valid syllable
                            // (e.g. sheng->shen, zhong->zong, zai->zi, hua->hu, shui->sui).
                            insert(py, into: &omitValid, key: v, limit: 3)
                        }
                    }
                }

                // 3. QWERTY neighbor substitutions (len 2..6)
                if n >= 2 {
                    for i in 0..<n {
                        guard let neighbors = T9SentenceDecoder.qwertyNeighbors[bytes[i]] else { continue }
                        for nb in neighbors {
                            var copy = bytes
                            copy[i] = nb
                            let v = String(decoding: copy, as: UTF8.self)
                            if byPinyin[v] == nil {
                                insert(py, into: &nbInvalid, key: v, limit: 4)
                            } else {
                                insert(py, into: &nbValid, key: v, limit: 6)
                            }
                        }
                    }
                }
            }

            self.transpositionMap = trans
            self.omissionMap = omit
            self.omissionValidMap = omitValid
            self.neighborInvalidMap = nbInvalid
            self.neighborValidMap = nbValid

            // 4. Phonetic fuzzy pinyin map (bidirectional initial & final pairs).
            var phonetic: [String: [String]] = [:]
            let validSet = Set(byPinyin.keys)
            for item in rankedSyllables {
                let py = item.py
                let initialVariants = Self.phoneticInitialVariants(of: py)
                var variants: [String] = []
                for iv in initialVariants {
                    for fv in Self.phoneticFinalVariants(of: iv) where fv != py && validSet.contains(fv) {
                        if !variants.contains(fv) {
                            variants.append(fv)
                        }
                    }
                }
                if !variants.isEmpty {
                    phonetic[py] = variants
                }
            }
            self.phoneticFuzzyMap = phonetic

            var prefixes = Set<String>()
            prefixes.reserveCapacity(512)
            for py in byPinyin.keys where py.count >= 2 {
                var idx = py.startIndex
                for _ in 1..<py.count {
                    idx = py.index(after: idx)
                    prefixes.insert(String(py[..<idx]))
                }
            }
            self.validPrefixes = prefixes
        }

        private static func phoneticInitialVariants(of py: String) -> [String] {
            var out = [py]
            if py.hasPrefix("zh") {
                out.append("z" + py.dropFirst(2))
            } else if py.hasPrefix("z") {
                out.append("zh" + py.dropFirst(1))
            } else if py.hasPrefix("ch") {
                out.append("c" + py.dropFirst(2))
            } else if py.hasPrefix("c") {
                out.append("ch" + py.dropFirst(1))
            } else if py.hasPrefix("sh") {
                out.append("s" + py.dropFirst(2))
            } else if py.hasPrefix("s") {
                out.append("sh" + py.dropFirst(1))
            } else if py.hasPrefix("n") {
                out.append("l" + py.dropFirst(1))
            } else if py.hasPrefix("l") {
                out.append("n" + py.dropFirst(1))
                out.append("r" + py.dropFirst(1))
            } else if py.hasPrefix("r") {
                out.append("l" + py.dropFirst(1))
            } else if py.hasPrefix("f") {
                out.append("h" + py.dropFirst(1))
            } else if py.hasPrefix("h") {
                out.append("f" + py.dropFirst(1))
            }
            return out
        }

        private static func phoneticFinalVariants(of py: String) -> [String] {
            var out = [py]
            if py.hasSuffix("iang") {
                out.append(String(py.dropLast(1)))
            } else if py.hasSuffix("ian") {
                out.append(py + "g")
            } else if py.hasSuffix("uang") {
                out.append(String(py.dropLast(1)))
            } else if py.hasSuffix("uan") {
                out.append(py + "g")
            } else if py.hasSuffix("ang") {
                out.append(String(py.dropLast(1)))
            } else if py.hasSuffix("an") {
                out.append(py + "g")
            } else if py.hasSuffix("eng") {
                out.append(String(py.dropLast(1)))
            } else if py.hasSuffix("en") {
                out.append(py + "g")
            } else if py.hasSuffix("ing") {
                out.append(String(py.dropLast(1)))
            } else if py.hasSuffix("in") {
                out.append(py + "g")
            }
            return out
        }
    }

    /// Merges top characters from a list of candidate syllables, deduplicated by character ID.
    private func mergedLetters(forSyllables syllables: [String], maxPerSyllable: Int, totalLimit: Int) -> [Letter] {
        var bestByID: [Int: Letter] = [:]
        bestByID.reserveCapacity(totalLimit * 2)
        for syl in syllables {
            guard let list = byPinyin[syl] else { continue }
            for letter in list.prefix(maxPerSyllable) {
                if let existing = bestByID[letter.id] {
                    if letter.prior > existing.prior {
                        bestByID[letter.id] = letter
                    }
                } else {
                    bestByID[letter.id] = letter
                }
            }
        }
        return Array(bestByID.values.sorted { $0.prior > $1.prior }.prefix(totalLimit))
    }

    /// Prunes a character graph to only nodes/edges that lie on a complete path from 0 to end.
    private func pruneReachable(_ graph: inout [[Edge]]) -> Bool {
        let totalNodes = graph.count
        guard totalNodes > 0, !graph[0].isEmpty else { return false }
        var fwd = [Bool](repeating: false, count: totalNodes + 1)
        fwd[0] = true
        for i in 0..<totalNodes where fwd[i] {
            for e in graph[i] {
                fwd[e.end] = true
            }
        }
        guard fwd[totalNodes] else { return false }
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
        return true
    }

    /// Builds a unified 26-key syllable DAG supporting exact pinyin, syllable-level typo recovery
    /// (transposition / extra duplicate letter / QWERTY neighbor), omission completion, and
    /// full+initial mixed abbreviations (`a..z` + `zh/ch/sh`) across arbitrary sentence lengths.
    /// Computes the continuous 2D Gaussian log-likelihood ratio for a single-letter QWERTY
    /// neighbor substitution from `typedKey` to `targetSyllable`, given finger touch offsets.
    private func syllableGaussianLLR(
        typedKey: String,
        targetSyllable: String,
        touches: [LetterTouch?],
        touchOffsets: TouchOffsetLearner.Snapshot,
        startOffset: Int
    ) -> Double? {
        guard !touches.isEmpty else { return nil }
        let typedBytes = Array(typedKey.utf8)
        let sylBytes = Array(targetSyllable.utf8)
        let len = typedBytes.count
        guard sylBytes.count == len else { return nil }
        var diffIdx = -1
        var diffCount = 0
        for k in 0..<len where typedBytes[k] != sylBytes[k] {
            diffIdx = k
            diffCount += 1
        }
        guard diffCount == 1, diffIdx >= 0 else { return nil }
        let globalIdx = startOffset + diffIdx
        guard globalIdx < touches.count, let touch = touches[globalIdx] else { return nil }
        return LetterTouch.gaussianLogLikelihoodRatio(
            from: typedBytes[diffIdx],
            to: sylBytes[diffIdx],
            at: touch,
            touchOffsets: touchOffsets
        )
    }

    private func invalidNeighborSpatialPenalty(llr: Double?) -> Int {
        guard let llr else { return -14 }
        return max(-24, min(-3, Int((llr * 4.5).rounded()) - 2))
    }

    private func validNeighborSpatialPenalty(llr: Double?) -> Int {
        guard let llr else { return -28 }
        return max(-44, min(-6, Int((llr * 7.8).rounded()) - 6))
    }

    func prewarmPinyin26Tables() {
        _ = Pinyin26FuzzyTables.shared(for: byPinyin)
    }

    private func buildPinyin26FuzzyGraph(
        code: String,
        allowInitials: Bool,
        allowFuzzy: Bool,
        allowValidNeighborFallback: Bool,
        touches: [LetterTouch?] = [],
        touchOffsets: TouchOffsetLearner.Snapshot = .empty,
        fuzzyWindowStart: Int = 0
    ) -> [[Edge]] {
        let fuzzyTables = allowFuzzy ? Pinyin26FuzzyTables.shared(for: byPinyin) : nil
        var graph = [[Edge]]()
        let chunks = code.split(separator: "'")

        for chunk in chunks {
            let chunkBytes = Array(chunk.utf8)
            let chunkLen = chunkBytes.count
            let chunkIndices = Array(chunk.indices)
            let chunkBase = graph.count

            for localStart in 0..<chunkLen {
                var nodeEdges = [Edge]()
                let remaining = chunkLen - localStart
                let startIdx = chunkIndices[localStart]
                let inFuzzyWindow = (chunkBase + localStart) >= fuzzyWindowStart

                // 1. Exact syllable edges (len 1..6)
                for length in 1...min(6, remaining) {
                    let endIdx = localStart + length < chunkLen ? chunkIndices[localStart + length] : chunk.endIndex
                    let key = String(chunk[startIdx..<endIdx])
                    if let choices = byPinyin[key] {
                        nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: choices, penalty: 0, isInitial: false))
                        if inFuzzyWindow, let tables = fuzzyTables {
                            if allowValidNeighborFallback, let validOmits = tables.omissionValidMap[key] {
                                let merged = mergedLetters(forSyllables: validOmits, maxPerSyllable: 10, totalLimit: 16)
                                if !merged.isEmpty {
                                    nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -24, isInitial: false, editDelta: 1))
                                }
                            }
                            if let validNbs = tables.neighborValidMap[key] {
                                if !touches.isEmpty {
                                    // Per-syllable 2D Gaussian spatial edges:
                                    // - In full fallback mode, score every valid neighbor individually.
                                    // - Otherwise (touch-gated), only expand the specific neighbor the finger leaned toward.
                                    for syl in validNbs {
                                        let llr = syllableGaussianLLR(typedKey: key, targetSyllable: syl, touches: touches, touchOffsets: touchOffsets, startOffset: chunkBase + localStart)
                                        let passesTouchGate = llr.map { $0 >= -1.25 } ?? false
                                        guard allowValidNeighborFallback || passesTouchGate else { continue }
                                        guard let sylChoices = byPinyin[syl], !sylChoices.isEmpty else { continue }
                                        let penalty = validNeighborSpatialPenalty(llr: llr)
                                        nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: Array(sylChoices.prefix(10)), penalty: penalty, isInitial: false, editDelta: 1))
                                    }
                                } else if allowValidNeighborFallback {
                                    let merged = mergedLetters(forSyllables: validNbs, maxPerSyllable: 10, totalLimit: 14)
                                    if !merged.isEmpty {
                                        nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -28, isInitial: false, editDelta: 1))
                                    }
                                }
                            }
                        }
                    } else if inFuzzyWindow, let tables = fuzzyTables, length >= 2 {
                        // 2. Syllable-level transposition (e.g. zhogn -> zhong, tina -> tian)
                        if let transTargets = tables.transpositionMap[key] {
                            let merged = mergedLetters(forSyllables: transTargets, maxPerSyllable: 14, totalLimit: 20)
                            if !merged.isEmpty {
                                nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -11, isInitial: false, editDelta: 1))
                            }
                        }
                        // 3. Syllable-level omission completion (e.g. zhng -> zhong/zhang/zheng, jn -> jin)
                        if length <= 5, let omitTargets = tables.omissionMap[key] {
                            let merged = mergedLetters(forSyllables: omitTargets, maxPerSyllable: 12, totalLimit: 20)
                            if !merged.isEmpty {
                                nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -14, isInitial: false, editDelta: 1))
                            }
                        }
                        // 4. Syllable-level QWERTY neighbor substitution (e.g. hso -> hao, zhpng -> zhong)
                        if let nbTargets = tables.neighborInvalidMap[key] {
                            if !touches.isEmpty {
                                // Emit per-syllable edges so each direction receives its own 2D Gaussian spatial penalty.
                                for syl in nbTargets {
                                    guard let sylChoices = byPinyin[syl], !sylChoices.isEmpty else { continue }
                                    let llr = syllableGaussianLLR(typedKey: key, targetSyllable: syl, touches: touches, touchOffsets: touchOffsets, startOffset: chunkBase + localStart)
                                    let penalty = invalidNeighborSpatialPenalty(llr: llr)
                                    nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: Array(sylChoices.prefix(12)), penalty: penalty, isInitial: false, editDelta: 1))
                                }
                            } else {
                                let merged = mergedLetters(forSyllables: nbTargets, maxPerSyllable: 12, totalLimit: 18)
                                if !merged.isEmpty {
                                    nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -14, isInitial: false, editDelta: 1))
                                }
                            }
                        }
                    }
                }

                // 5. Extra accidental letter inside a syllable (len 3..7, e.g. haoo -> hao, zhonng -> zhong)
                if inFuzzyWindow, allowFuzzy, remaining >= 3 {
                    for length in 3...min(7, remaining) {
                        let endIdx = localStart + length < chunkLen ? chunkIndices[localStart + length] : chunk.endIndex
                        let key = String(chunk[startIdx..<endIdx])
                        guard byPinyin[key] == nil else { continue }
                        let subBytes = Array(chunkBytes[localStart..<(localStart + length)])
                        var dedupTargets: [String] = []
                        for pos in 0..<(length - 1) where subBytes[pos] == subBytes[pos + 1] {
                            var copy = subBytes
                            copy.remove(at: pos)
                            let candidate = String(decoding: copy, as: UTF8.self)
                            if byPinyin[candidate] != nil, !dedupTargets.contains(candidate) {
                                dedupTargets.append(candidate)
                            }
                        }
                        if !dedupTargets.isEmpty {
                            let merged = mergedLetters(forSyllables: dedupTargets, maxPerSyllable: 14, totalLimit: 20)
                            if !merged.isEmpty {
                                nodeEdges.append(Edge(end: chunkBase + localStart + length, choices: merged, penalty: -11, isInitial: false, editDelta: 1))
                            }
                        }
                    }
                }

                // 6. Initial abbreviation edges (zh/ch/sh 2-letter initials + single-letter initials)
                if inFuzzyWindow, allowInitials {
                    if remaining >= 2 {
                        let b0 = chunkBytes[localStart]
                        let b1 = chunkBytes[localStart + 1]
                        if b1 == 104 && (b0 == 122 || b0 == 99 || b0 == 115) { // zh, ch, sh
                            let key = String(decoding: [b0, b1], as: UTF8.self)
                            if let choices = byInitialLetter[key], !choices.isEmpty {
                                nodeEdges.append(Edge(end: chunkBase + localStart + 2, choices: Array(choices.prefix(18)), penalty: -18, isInitial: true))
                            }
                        }
                    }
                    let singleKey = String(UnicodeScalar(chunkBytes[localStart]))
                    if let choices = byInitialLetter[singleKey], !choices.isEmpty {
                        nodeEdges.append(Edge(end: chunkBase + localStart + 1, choices: Array(choices.prefix(16)), penalty: -22, isInitial: true))
                    }
                }

                graph.append(nodeEdges)
            }
        }
        return graph
    }

    /// A token starting at a byte position inside a 26-key pinyin chunk, representing either an exact
    /// full syllable, a 2-letter digraph initial (`zh`/`ch`/`sh`), or a 1-letter initial (`a`..`z`).
    private struct P26WordToken {
        let end: Int          // local end offset within chunk
        let firstByte: UInt8  // lowercase ASCII 'a'..'z'
        let text: String      // exact syllable or digraph ("zh"/"ch"/"sh") or 1-letter initial
        let isInitial: Bool
        let isDigraph: Bool
    }

    /// Resolves a character ID against a `P26WordToken` using the character's true readings (`byIDAllPinyins`)
    /// so polyphones always match their real word reading rather than guessing from default character readings.
    @inline(__always)
    private func matchP26Token(charID: Int, token: P26WordToken) -> Letter? {
        guard charID >= 0 && charID < byIDAllPinyins.count else { return nil }
        let readings = byIDAllPinyins[charID]
        guard !readings.isEmpty else { return nil }
        if !token.isInitial {
            for letter in readings where letter.pinyin == token.text {
                return letter
            }
            return nil
        }
        if token.isDigraph {
            for letter in readings where letter.pinyin.hasPrefix(token.text) {
                return letter
            }
            return nil
        }
        let b = token.firstByte
        for letter in readings where letter.pinyin.utf8.first == b {
            return letter
        }
        return nil
    }

    /// Injects high-frequency pure-initial and arbitrary full+initial mixed word edges (2..4 chars,
    /// e.g. `nh` -> 你好, `tdui` -> 团队, `zaos` -> 早上, `wsm` -> 为什么, `zijiz` -> 自己做,
    /// `gcshi` -> 工程师, `zhguo` -> 中国) into `wordGraph` using the collision-free T9C6 26-key
    /// native word index (falling back gracefully to T9C5 `lookupExactAbbrevs` on legacy files).
    func appendAbbrevWordEdges(
        code: String,
        charGraph: [[Edge]],
        words: UnsafeBufferPointer<UInt64>,
        pureInitialsMode: Bool = false,
        windowStart: Int = 0,
        into wordGraph: inout [[WordEdge]]
    ) {
        let totalNodes = charGraph.count
        let useNativeP26 = p26AbbrevCount > 0

        // Per-call caches keyed by packed 5-bit initials (zero collisions across a..z).
        var nativeCache: [UInt64: [P26AbbrevRawEntry]] = [:]
        nativeCache.reserveCapacity(128)
        func cachedNative(_ initials: [UInt8], limit: Int) -> [P26AbbrevRawEntry] {
            guard let key = Self.encodeP26InitialKey(initials) else { return [] }
            if let hit = nativeCache[key] { return hit }
            let entries = lookupP26NativeAbbrevs(initials: initials, in: words, limit: limit)
            nativeCache[key] = entries
            return entries
        }

        // Legacy fallback cache when running against an older T9C5 binary.
        var legacyCache: [String: [ShortInitialEntry]] = [:]
        func cachedLegacy(_ digits: String) -> [ShortInitialEntry] {
            if let hit = legacyCache[digits] { return hit }
            let entries = lookupExactAbbrevs(digits: digits)
            legacyCache[digits] = entries
            return entries
        }

        var node = 0
        for chunk in code.split(separator: "'") {
            let chunkBytes = Array(chunk.utf8)
            let chunkLen = chunkBytes.count
            guard chunkLen >= 2 else {
                node += chunkLen
                continue
            }
            let chunkIndices = Array(chunk.indices)

            // Precompute tokens starting at each local position in this chunk.
            var tokensAt = Array(repeating: [P26WordToken](), count: chunkLen)
            for p in 0..<chunkLen {
                let b0 = chunkBytes[p]
                guard b0 >= 97 && b0 <= 122 else { continue }
                var list: [P26WordToken] = []
                list.reserveCapacity(6)
                // 1-letter initial
                let s1 = String(UnicodeScalar(b0))
                list.append(P26WordToken(end: p + 1, firstByte: b0, text: s1, isInitial: true, isDigraph: false))
                // 2-letter digraph initial (zh / ch / sh)
                if p + 1 < chunkLen && chunkBytes[p + 1] == 104 && (b0 == 122 || b0 == 99 || b0 == 115) {
                    let dig = String(decoding: [b0, 104], as: UTF8.self)
                    list.append(P26WordToken(end: p + 2, firstByte: b0, text: dig, isInitial: true, isDigraph: true))
                }
                // Exact full syllables (len 1..6)
                let startIdx = chunkIndices[p]
                let maxSyl = min(6, chunkLen - p)
                for len in 1...maxSyl {
                    let endIdx = p + len < chunkLen ? chunkIndices[p + len] : chunk.endIndex
                    let syl = String(chunk[startIdx..<endIdx])
                    if byPinyin[syl] != nil {
                        list.append(P26WordToken(end: p + len, firstByte: b0, text: syl, isInitial: false, isDigraph: false))
                    }
                }
                tokensAt[p] = list
            }

            func emitNativeWord(
                startNode: Int,
                endNode: Int,
                entry: P26AbbrevRawEntry,
                tokens: [P26WordToken],
                seen: inout Set<String>
            ) -> Bool {
                var letters: [Letter] = []
                letters.reserveCapacity(tokens.count)
                for idx in 0..<tokens.count {
                    guard let matched = matchP26Token(charID: entry.ids[idx], token: tokens[idx]) else {
                        return false
                    }
                    letters.append(matched)
                }
                let text = String(letters.map(\.char))
                guard seen.insert("\(endNode):\(text)").inserted else { return false }
                var initCount = 0
                var penalty = 0
                let wordLen = tokens.count
                for tok in tokens where tok.isInitial {
                    initCount += 1
                    if wordLen >= 4 {
                        penalty += tok.isDigraph ? -1 : -2
                    } else if wordLen == 3 {
                        penalty += tok.isDigraph ? -2 : -3
                    } else {
                        penalty += tok.isDigraph ? -4 : -6
                    }
                }
                if wordLen == 2 && initCount == 2 {
                    penalty -= (pureInitialsMode ? 0 : 2)
                } else if wordLen == 3 {
                    // 3-char dictionary words with mixed full+initial readings have very low ambiguity.
                    penalty += (initCount < 3 ? 6 : 3)
                } else if wordLen >= 4 {
                    // 4-char dictionary words/idioms are nearly collision-free.
                    penalty += (initCount < 4 ? 10 : 6)
                }
                let wKey = Self.packWordKey(letters)
                let tier = max(6, min(14, entry.priority / 8))
                wordGraph[startNode].append(
                    WordEdge(
                        end: endNode,
                        letters: letters,
                        tier: tier,
                        wordKey: wKey,
                        penalty: penalty,
                        initialCount: initCount
                    )
                )
                return true
            }

            let localWindowFloor = windowStart > 0 ? max(0, windowStart - node - 8) : 0
            for localStart in localWindowFloor..<chunkLen {
                let startNode = node + localStart
                guard !charGraph[startNode].isEmpty else { continue }
                var seenAtStart = Set<String>()

                // 1. 2-char pure-initial & full+initial mixed word edges (e.g. mt, tdui, zaos, zhguo, yih, jru)
                for tok0 in tokensAt[localStart] where tok0.end < chunkLen {
                    if pureInitialsMode && !tok0.isInitial { continue }
                    for tok1 in tokensAt[tok0.end] {
                        if pureInitialsMode && !tok1.isInitial { continue }
                        guard tok0.isInitial || tok1.isInitial else { continue }
                        let endNode = node + tok1.end
                        guard endNode == totalNodes || !charGraph[endNode].isEmpty else { continue }
                        let bothSingle = tok0.isInitial && !tok0.isDigraph && tok1.isInitial && !tok1.isDigraph
                        var validTwoLetterSyl = false
                        if bothSingle && !pureInitialsMode {
                            let s0 = chunkIndices[localStart]
                            let e0 = tok1.end < chunkLen ? chunkIndices[tok1.end] : chunk.endIndex
                            validTwoLetterSyl = (byPinyin[String(chunk[s0..<e0])] != nil)
                        }
                        let perComboLimit = pureInitialsMode ? 12 : (validTwoLetterSyl ? 6 : (bothSingle ? 10 : 8))
                        if useNativeP26 {
                            let entries = cachedNative([tok0.firstByte, tok1.firstByte], limit: 64)
                            var added = 0
                            for entry in entries {
                                if validTwoLetterSyl && entry.priority < 48 { break }
                                guard added < perComboLimit else { break }
                                if emitNativeWord(startNode: startNode, endNode: endNode, entry: entry, tokens: [tok0, tok1], seen: &seenAtStart) {
                                    added += 1
                                }
                            }
                        } else {
                            // Legacy T9C5 fallback: resolve true per-char readings via byIDAllPinyins
                            let t9Pair = T9PinyinSession.digits(for: String(decoding: [tok0.firstByte, tok1.firstByte], as: UTF8.self))
                            let entries = cachedLegacy(t9Pair)
                            var added = 0
                            for entry in entries {
                                guard added < perComboLimit else { break }
                                let chars = Array(entry.text)
                                guard chars.count == 2,
                                      let id0 = byChar[chars[0]]?.id,
                                      let id1 = byChar[chars[1]]?.id,
                                      let l0 = matchP26Token(charID: id0, token: tok0),
                                      let l1 = matchP26Token(charID: id1, token: tok1) else { continue }
                                guard seenAtStart.insert("\(endNode):\(entry.text)").inserted else { continue }
                                let initCount = (tok0.isInitial ? 1 : 0) + (tok1.isInitial ? 1 : 0)
                                let pen = (tok0.isInitial ? (tok0.isDigraph ? -5 : -7) : 0)
                                    + (tok1.isInitial ? (tok1.isDigraph ? -5 : -7) : 0)
                                    - (initCount == 2 && !pureInitialsMode ? 2 : 0)
                                let letters = [l0, l1]
                                let wKey = Self.packWordKey(letters)
                                let tier = max(6, min(14, entry.priority / 8))
                                wordGraph[startNode].append(
                                    WordEdge(end: endNode, letters: letters, tier: tier, wordKey: wKey, penalty: pen, initialCount: initCount)
                                )
                                added += 1
                            }
                        }
                    }
                }

                // 2. 3-char pure-initial & high-frequency full+initial mixed word edges (e.g. wsm, zijiz, gcshi)
                if useNativeP26 && chunkLen - localStart >= 3 {
                    // 2a. Pure 3-letter initials (fast path)
                    let end3 = node + localStart + 3
                    if end3 == totalNodes || !charGraph[end3].isEmpty {
                        let b0 = chunkBytes[localStart], b1 = chunkBytes[localStart + 1], b2 = chunkBytes[localStart + 2]
                        if b0 >= 97 && b0 <= 122 && b1 >= 97 && b1 <= 122 && b2 >= 97 && b2 <= 122 {
                            let s0 = chunkIndices[localStart]
                            let e0 = localStart + 3 < chunkLen ? chunkIndices[localStart + 3] : chunk.endIndex
                            if pureInitialsMode || byPinyin[String(chunk[s0..<e0])] == nil {
                                let entries = cachedNative([b0, b1, b2], limit: 16)
                                if !entries.isEmpty {
                                    let toks = [
                                        P26WordToken(end: localStart + 1, firstByte: b0, text: String(UnicodeScalar(b0)), isInitial: true, isDigraph: false),
                                        P26WordToken(end: localStart + 2, firstByte: b1, text: String(UnicodeScalar(b1)), isInitial: true, isDigraph: false),
                                        P26WordToken(end: localStart + 3, firstByte: b2, text: String(UnicodeScalar(b2)), isInitial: true, isDigraph: false),
                                    ]
                                    var added = 0
                                    let minPrio = pureInitialsMode ? 32 : 48
                                    let maxAdd = pureInitialsMode ? 6 : 4
                                    for entry in entries where entry.priority >= minPrio {
                                        guard added < maxAdd else { break }
                                        if emitNativeWord(startNode: startNode, endNode: end3, entry: entry, tokens: toks, seen: &seenAtStart) {
                                            added += 1
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 2b. High-frequency 3-char mixed full+initial words (supports zh/ch/sh digraphs + 1..2 initials)
                    if !pureInitialsMode {
                        for tok0 in tokensAt[localStart] where tok0.end < chunkLen {
                            for tok1 in tokensAt[tok0.end] where tok1.end < chunkLen {
                                for tok2 in tokensAt[tok1.end] {
                                    let initCnt = (tok0.isInitial ? 1 : 0) + (tok1.isInitial ? 1 : 0) + (tok2.isInitial ? 1 : 0)
                                    guard initCnt >= 1 && initCnt <= 3 else { continue }
                                    let hasRealFull = (!tok0.isInitial && tok0.text.count >= 2)
                                        || (!tok1.isInitial && tok1.text.count >= 2)
                                        || (!tok2.isInitial && tok2.text.count >= 2)
                                    let hasDigraph = tok0.isDigraph || tok1.isDigraph || tok2.isDigraph
                                    guard hasRealFull || hasDigraph else { continue }
                                    let endNode = node + tok2.end
                                    guard endNode == totalNodes || !charGraph[endNode].isEmpty else { continue }
                                    let entries = cachedNative([tok0.firstByte, tok1.firstByte, tok2.firstByte], limit: 20)
                                    guard !entries.isEmpty else { continue }
                                    var added = 0
                                    for entry in entries where entry.priority >= 36 {
                                        guard added < 4 else { break }
                                        if emitNativeWord(startNode: startNode, endNode: endNode, entry: entry, tokens: [tok0, tok1, tok2], seen: &seenAtStart) {
                                            added += 1
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // 3. 4-char pure-initial & mixed full+initial word edges (e.g. bhys -> 不好意思, yysbie -> 语音识别, caiwbaob -> 财务报表)
                if useNativeP26 && chunkLen - localStart >= 4 {
                    let endNode = node + localStart + 4
                    if endNode == totalNodes || !charGraph[endNode].isEmpty {
                        let b0 = chunkBytes[localStart]
                        let b1 = chunkBytes[localStart + 1]
                        let b2 = chunkBytes[localStart + 2]
                        let b3 = chunkBytes[localStart + 3]
                        if b0 >= 97 && b0 <= 122 && b1 >= 97 && b1 <= 122 && b2 >= 97 && b2 <= 122 && b3 >= 97 && b3 <= 122 {
                            let entries = cachedNative([b0, b1, b2, b3], limit: 16)
                            if !entries.isEmpty {
                                let toks = [
                                    P26WordToken(end: localStart + 1, firstByte: b0, text: String(UnicodeScalar(b0)), isInitial: true, isDigraph: false),
                                    P26WordToken(end: localStart + 2, firstByte: b1, text: String(UnicodeScalar(b1)), isInitial: true, isDigraph: false),
                                    P26WordToken(end: localStart + 3, firstByte: b2, text: String(UnicodeScalar(b2)), isInitial: true, isDigraph: false),
                                    P26WordToken(end: localStart + 4, firstByte: b3, text: String(UnicodeScalar(b3)), isInitial: true, isDigraph: false),
                                ]
                                var added = 0
                                for entry in entries {
                                    guard added < 5 else { break }
                                    if emitNativeWord(startNode: startNode, endNode: endNode, entry: entry, tokens: toks, seen: &seenAtStart) {
                                        added += 1
                                    }
                                }
                            }
                        }
                    }

                    // 3b. 4-char mixed full+initial words (prune early: require at least 1 full syllable among first 3 tokens).
                    if !pureInitialsMode {
                        for tok0 in tokensAt[localStart] where tok0.end < chunkLen {
                            let f0 = !tok0.isInitial && tok0.text.count >= 2
                            for tok1 in tokensAt[tok0.end] where tok1.end < chunkLen {
                                let f1 = f0 || (!tok1.isInitial && tok1.text.count >= 2)
                                for tok2 in tokensAt[tok1.end] where tok2.end < chunkLen {
                                    let f2 = f1 || (!tok2.isInitial && tok2.text.count >= 2)
                                    for tok3 in tokensAt[tok2.end] {
                                        guard f2 || (!tok3.isInitial && tok3.text.count >= 2) else { continue }
                                        let initCnt = (tok0.isInitial ? 1 : 0) + (tok1.isInitial ? 1 : 0) + (tok2.isInitial ? 1 : 0) + (tok3.isInitial ? 1 : 0)
                                        guard initCnt >= 1 && initCnt <= 3 else { continue }
                                        let end4 = node + tok3.end
                                        guard end4 == totalNodes || !charGraph[end4].isEmpty else { continue }
                                        let entries = cachedNative([tok0.firstByte, tok1.firstByte, tok2.firstByte, tok3.firstByte], limit: 16)
                                        guard !entries.isEmpty else { continue }
                                        var added = 0
                                        for entry in entries where entry.priority >= 32 {
                                            guard added < 3 else { break }
                                            if emitNativeWord(startNode: startNode, endNode: end4, entry: entry, tokens: [tok0, tok1, tok2, tok3], seen: &seenAtStart) {
                                                added += 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            node += chunkLen
        }
    }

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
        userFreq: [String: [String: Int]],
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        enableFuzzyPinyin: Bool = false
    ) -> [[WordEdge]] {
        let totalNodes = charGraph.count
        var wordGraph = Array(repeating: [WordEdge](), count: totalNodes)
        let hasSharedPinyin = freqSnapshot?.hasLearnedPinyinEntries == true
        guard latticeCount > 0 || !userFreq.isEmpty || hasSharedPinyin else { return wordGraph }

        let phoneticMap = enableFuzzyPinyin ? Pinyin26FuzzyTables.shared(for: byPinyin).phoneticFuzzyMap : nil
        let hasUserFreq = !userFreq.isEmpty
        let canUseCache = !code.contains("'") && !enableFuzzyPinyin
        let cacheLocksKey = "p26wg"
        let cacheVersion = userFreq.count ^ ((freqSnapshot?.version ?? 0) << 1)
        let reusable = canUseCache
            ? cache.reusableWordGraphPrefix(locksKey: cacheLocksKey, digits: code, personalVersion: cacheVersion)
            : nil
        let reusableShared = reusable?.sharedDigitsCount ?? 0

        var node = 0
        for chunk in code.split(separator: "'") {
            let chunkStr = String(chunk)
            let chunkBytes = Array(chunkStr.utf8)
            let chunkLen = chunkBytes.count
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
            let extLex = ModernExtLexicon.shared
            for localStart in 0..<chunkLen {
                let maxLatticeSpan = min(19, chunkLen - localStart)
                let maxSpan = extLex != nil ? min(28, chunkLen - localStart) : maxLatticeSpan
                guard maxSpan >= 3 else { continue }
                var startSpan = 3
                if let cached = reusable, localStart < reusableShared,
                   node + localStart < cached.graph.count {
                    let copied = cached.graph[node + localStart].filter { edge in
                        edge.end <= reusableShared && edge.end <= totalNodes
                    }
                    wordGraph[node + localStart] = copied
                    startSpan = max(3, reusableShared - localStart + 1)
                    if startSpan > maxSpan { continue }
                }
                var packed: UInt64 = (chunkDigits[localStart] << 3) | chunkDigits[localStart + 1]
                let preloadEnd = min(startSpan, maxLatticeSpan + 1)
                if preloadEnd > 3 {
                    for span in 3..<preloadEnd {
                        packed = (packed << 3) | chunkDigits[localStart + span - 1]
                    }
                }
                for span in startSpan...maxSpan {
                    let endNode = node + localStart + span
                    let startIdx = chunkIndices[localStart]
                    let endIdx = localStart + span < chunkLen ? chunkIndices[localStart + span] : chunk.endIndex
                    let slice = chunk[startIdx..<endIdx]
                    var seenWords = Set<String>()

                    if let extLex, extLex.isFullPrimary {
                        // Unified uncapped exact-pinyin primary lookup (Shui::ExtLex/3):
                        // zero T9 digit-collision truncation, pre-sorted by 16-bit freq16.
                        if span <= maxLatticeSpan {
                            packed = (packed << 3) | chunkDigits[localStart + span - 1]
                        }
                        let extHits = extLex.lookupPinyin(slice, limit: 16)
                        for entry in extHits where entry.tier >= 3 {
                            guard seenWords.insert(entry.word).inserted,
                                  let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                continue
                            }
                            wordGraph[node + localStart].append(
                                WordEdge(
                                    end: endNode,
                                    letters: resolved.letters,
                                    tier: entry.tier,
                                    wordKey: resolved.wordKey,
                                    freq16: entry.freq16
                                )
                            )
                        }
                    } else {
                        if span <= maxLatticeSpan {
                            packed = (packed << 3) | chunkDigits[localStart + span - 1]
                            if latticeCount > 0 {
                                let key = (UInt64(span) << 57) | packed
                                let matches = lookupExactPinyinWordLattice(key, exactPinyin: slice, in: words, limit: 12)
                                if !matches.isEmpty {
                                    for match in matches {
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
                        }

                        // Legacy v2 supplement path.
                        if let extLex {
                            let extHits = extLex.lookupPinyin(slice, limit: 6)
                            for entry in extHits where entry.tier >= 4 {
                                guard seenWords.insert(entry.word).inserted,
                                      let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                    continue
                                }
                                wordGraph[node + localStart].append(
                                    WordEdge(
                                        end: endNode,
                                        letters: resolved.letters,
                                        tier: entry.tier,
                                        wordKey: resolved.wordKey,
                                        freq16: entry.freq16
                                    )
                                )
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

                    // Shared T9 / Full-Pinyin personal lexicon edges keyed by canonical pinyin.
                    if hasSharedPinyin, let sharedEntries = freqSnapshot?.learnedEntries(forPinyin: String(slice)), !sharedEntries.isEmpty {
                        for entry in sharedEntries.prefix(3) {
                            guard (2...5).contains(entry.text.count), !seenWords.contains(entry.text) else { continue }
                            let letters = entry.text.compactMap { byChar[$0] }
                            guard letters.count == entry.text.count else { continue }
                            seenWords.insert(entry.text)
                            let wKey = Self.packWordKey(letters)
                            let boostTier = min(15, 10 + min(5, entry.count))
                            wordGraph[node + localStart].append(
                                WordEdge(end: endNode, letters: letters, tier: boostTier, wordKey: wKey)
                            )
                        }
                    }
                }

                // When phonetic fuzzy pinyin is enabled, also look up 2-syllable words whose
                // canonical syllables differ in length or spelling from typed fuzzy syllables
                // (e.g. `zong`+`guo` -> `zhongguo` 中国, `min`+`tian` -> `mingtian` 明天).
                if let phoneticMap, latticeCount > 0 {
                    var seenFuzzyWords = Set<String>()
                    let rem1 = chunkLen - localStart
                    for len1 in 1...min(6, rem1) {
                        let s1Start = chunkIndices[localStart]
                        let s1End = localStart + len1 < chunkLen ? chunkIndices[localStart + len1] : chunk.endIndex
                        let syl1 = String(chunk[s1Start..<s1End])
                        guard byPinyin[syl1] != nil else { continue }
                        let mid = localStart + len1
                        let rem2 = chunkLen - mid
                        guard rem2 >= 1 else { continue }
                        let fuzzy1 = phoneticMap[syl1] ?? []
                        for len2 in 1...min(6, rem2) {
                            let endNode = node + mid + len2
                            guard endNode == totalNodes || !charGraph[endNode].isEmpty else { continue }
                            let s2Start = chunkIndices[mid]
                            let s2End = mid + len2 < chunkLen ? chunkIndices[mid + len2] : chunk.endIndex
                            let syl2 = String(chunk[s2Start..<s2End])
                            guard byPinyin[syl2] != nil else { continue }
                            let fuzzy2 = phoneticMap[syl2] ?? []
                            guard !fuzzy1.isEmpty || !fuzzy2.isEmpty else { continue }

                            let opts1 = [syl1] + fuzzy1.prefix(2)
                            let opts2 = [syl2] + fuzzy2.prefix(2)
                            for o1 in opts1 {
                                for o2 in opts2 {
                                    if o1 == syl1 && o2 == syl2 { continue }
                                    let joined = o1 + o2
                                    if let extLex, extLex.isFullPrimary {
                                        let extHits = extLex.lookupPinyin(joined[...], limit: 12)
                                        for entry in extHits {
                                            guard entry.syllables.count == 2,
                                                  entry.syllables[0] == o1,
                                                  entry.syllables[1] == o2,
                                                  let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                                continue
                                            }
                                            let dedupKey = "\(endNode):\(entry.word)"
                                            guard seenFuzzyWords.insert(dedupKey).inserted else { continue }
                                            let adjustedTier = max(1, entry.tier - 1)
                                            wordGraph[node + localStart].append(
                                                WordEdge(
                                                    end: endNode,
                                                    letters: resolved.letters,
                                                    tier: adjustedTier,
                                                    wordKey: resolved.wordKey,
                                                    freq16: entry.freq16
                                                )
                                            )
                                        }
                                    } else {
                                        guard let key = Self.encodePinyinKey(joined[...]) else { continue }
                                        let matches = lookupExactPinyinWordLattice(key, exactPinyin: joined[...], in: words, limit: 12)
                                        for match in matches {
                                            guard match.letters.count == 2,
                                                  match.letters[0].pinyin == o1,
                                                  match.letters[1].pinyin == o2 else { continue }
                                            let text = String(match.letters.map(\.char))
                                            let dedupKey = "\(endNode):\(text)"
                                            guard seenFuzzyWords.insert(dedupKey).inserted else { continue }
                                            let wKey = Self.packWordKey(match.letters)
                                            let adjustedTier = max(1, match.tier - 1)
                                            wordGraph[node + localStart].append(
                                                WordEdge(end: endNode, letters: match.letters, tier: adjustedTier, wordKey: wKey)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            node += chunkLen
        }
        if canUseCache {
            cache.saveWordGraph(locksKey: cacheLocksKey, digits: code, personalVersion: cacheVersion, graph: wordGraph)
        }
        return wordGraph
    }

    /// Builds a 26-key exact-pinyin + optional phonetic fuzzy + optional 1-letter initial edge graph.
    private func buildPinyin26Graph(code: String, allowInitials: Bool, enableFuzzyPinyin: Bool = false) -> [[Edge]] {
        let phoneticMap = enableFuzzyPinyin ? Pinyin26FuzzyTables.shared(for: byPinyin).phoneticFuzzyMap : nil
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
                        if let fuzzyTargets = phoneticMap?[key], !fuzzyTargets.isEmpty {
                            let merged = mergedLetters(forSyllables: fuzzyTargets, maxPerSyllable: 12, totalLimit: 24)
                            if !merged.isEmpty {
                                nodeEdges.append(Edge(end: graph.count + length, choices: merged, penalty: -5, isInitial: false))
                            }
                        }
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
        if let cached = byInitialLetter[String(ch)] {
            return cached
        }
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
        enableFuzzyPinyin: Bool = false,
        decodingProfile: DecodingProfile = .daily,
        userFreq: [String: [String: Int]],
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        touches: [LetterTouch?] = [],
        touchOffsets: TouchOffsetLearner.Snapshot = .empty,
        maxCount: Int
    ) -> [Pinyin26Entry] {
        let lowered = rawCode.lowercased().replacingOccurrences(of: "ü", with: "v")
        let cleanCode = lowered.hasSuffix("'") ? String(lowered.dropLast()) : lowered
        let letterCount = cleanCode.filter { $0 != "'" }.count
        guard letterCount > 0, maxCount > 0 else { return [] }

        let context = context(from: precedingContext)
        var cachedResources: T9StandaloneResources.Loaded?
        func getResources() -> T9StandaloneResources.Loaded {
            if let existing = cachedResources { return existing }
            let loaded = T9StandaloneResources.shared
            cachedResources = loaded
            return loaded
        }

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

        // 0. User-learned exact matches for the full input string (highest priority for personal words),
        // combining 26-key userFreq and shared T9/Full-Pinyin entries keyed by canonical pinyin.
        let compactCode = cleanCode.replacingOccurrences(of: "'", with: "")
        if let learned = userFreq[compactCode], !learned.isEmpty {
            for (word, _) in learned.sorted(by: { $0.value > $1.value }).prefix(2) {
                appendEntry(word, reading: cleanCode, consumedLength: rawCode.count, isFullSpan: true)
            }
        }
        if let sharedLearned = freqSnapshot?.learnedEntries(forPinyin: compactCode), !sharedLearned.isEmpty {
            for entry in sharedLearned.prefix(2) {
                appendEntry(entry.text, reading: entry.reading ?? cleanCode, consumedLength: rawCode.count, isFullSpan: true)
            }
        }

        // 1. Exact full-pinyin (plus optional phonetic fuzzy) Viterbi + Word-Lattice decoding.
        var bestFullLetters: [Letter] = []
        var bestFullScore: Int? = nil
        var graph = buildPinyin26Graph(code: cleanCode, allowInitials: false, enableFuzzyPinyin: enableFuzzyPinyin)
        let maxExactReach: Int = {
            guard !graph.isEmpty else { return 0 }
            var reach = [Bool](repeating: false, count: graph.count + 1)
            reach[0] = true
            var furthest = 0
            for i in 0..<graph.count where reach[i] {
                for edge in graph[i] where edge.end <= graph.count {
                    if !reach[edge.end] {
                        reach[edge.end] = true
                        if edge.end > furthest { furthest = edge.end }
                    }
                }
            }
            return furthest
        }()
        let canReachEnd = pruneReachable(&graph)

        if canReachEnd {
            let (finalPaths, wordGraph) = data.withUnsafeBytes { bytes -> ([Path], [[WordEdge]]) in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wg = buildExactPinyinWordEdges(
                    code: cleanCode,
                    charGraph: graph,
                    words: words,
                    userFreq: userFreq,
                    freqSnapshot: freqSnapshot,
                    enableFuzzyPinyin: enableFuzzyPinyin
                )
                let personalVer = userFreq.count
                    ^ ((freqSnapshot?.version ?? 0) << 12)
                    ^ ((predSnapshot?.version ?? 0) << 20)
                let incrementalInfo: (locksKey: String, digits: String, personalVersion: Int)? =
                    (!cleanCode.contains("'"))
                    ? (locksKey: "p26:\(enableFuzzyPinyin ? 1 : 0)", digits: cleanCode, personalVersion: personalVer)
                    : nil
                let (paths, _) = decode(
                    graph,
                    wordGraph: wg,
                    native: [],
                    context: context,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot,
                    grammar: T9SentenceDecoder.wanxiangGrammar,
                    exactPinyinMode: true,
                    decodingProfile: decodingProfile,
                    incrementalBeamInfo: incrementalInfo,
                    table: table,
                    words: words
                )
                return (paths, wg)
            }

            var overflowFullPaths: [Path] = []
            if let best = finalPaths.first {
                bestFullLetters = best.letters
                bestFullScore = best.score
                let charCount = best.letters.count
                let isSentenceProfile = decodingProfile == .sentence
                let scoreFloor = isSentenceProfile
                    ? best.score - max(charCount <= 2 ? 72 : 120, charCount * 24)
                    : best.score - max(charCount <= 2 ? 56 : 92, charCount * 18)
                let relaxedFloor = isSentenceProfile
                    ? best.score - max(200, charCount * 40)
                    : best.score - max(140, charCount * 28)
                let diversePaths = Self.selectDiverseTopSentences(
                    finalPaths,
                    maxCount: 10,
                    scoreFloor: scoreFloor,
                    minGuaranteedFull: charCount >= 3 ? (isSentenceProfile ? 8 : 2) : 0,
                    relaxedFloor: relaxedFloor,
                    relaxDiversity: isSentenceProfile
                )
                // In daily mode, for long sentences (>= 5 chars) keep at most 3 full-span sentences
                // ahead of featured prefix words so 2..4 char partial-commit words stay reachable in Top-5.
                // In sentence-first mode, surface all full-span sentences before prefix words.
                let frontLimit = (!isSentenceProfile && charCount >= 5) ? 3 : diversePaths.count
                for path in diversePaths.prefix(frontLimit) {
                    let text = String(path.letters.map(\.char))
                    let reading = path.letters.map(\.pinyin).joined(separator: " ")
                    appendEntry(text, reading: reading, consumedLength: rawCode.count, isFullSpan: true)
                }
                if diversePaths.count > frontLimit {
                    overflowFullPaths = Array(diversePaths.dropFirst(frontLimit))
                }
            }

            // 1b. Exact full-span multi-char words (2..6 char homophone alternatives).
            if !cleanCode.contains("'") {
                var scoredExact: [(text: String, reading: String, score: Int)] = []
                var seenExact = Set<String>()
                if let extLex = ModernExtLexicon.shared, extLex.isFullPrimary {
                    let extHits = extLex.lookupPinyin(cleanCode[...], limit: 24)
                    for entry in extHits {
                        guard !seenTexts.contains(entry.word), seenExact.insert(entry.word).inserted else { continue }
                        let reading = entry.syllables.joined(separator: " ")
                        let freqBonus = Int(entry.freq16) / 400
                        let s = (shortScore(entry.word, context: context, precedingText: precedingContext) ?? (entry.tier * 10 - 120)) + freqBonus
                        scoredExact.append((entry.word, reading, s))
                    }
                } else if let fullKey = Self.encodePinyinKey(cleanCode[...]) {
                    let exactWords = data.withUnsafeBytes { bytes in
                        lookupExactPinyinWordLattice(fullKey, exactPinyin: cleanCode[...], in: bytes.bindMemory(to: UInt64.self), limit: 12)
                    }
                    for match in exactWords {
                        let text = String(match.letters.map(\.char))
                        guard !seenTexts.contains(text), seenExact.insert(text).inserted else { continue }
                        let reading = match.letters.map(\.pinyin).joined(separator: " ")
                        let s = shortScore(text, context: context, precedingText: precedingContext) ?? (match.tier * 10)
                        scoredExact.append((text, reading, s))
                    }
                }
                scoredExact.sort { $0.score > $1.score }
                for item in scoredExact.prefix(16) {
                    appendEntry(item.text, reading: item.reading, consumedLength: rawCode.count, isFullSpan: true)
                }
            }

            // 1c. Prefix multi-char words from best sentence & wordGraph[0] (for partial commit).
            if bestFullLetters.count >= 3 {
                var emittedPrefixCount = 0
                if bestFullLetters.count >= 5 {
                    // Prioritize one high-confidence 3..4 char prefix plus the leading 2-char word
                    // so both fit inside the first-screen Top-5 candidate bar.
                    for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 3, by: -1) {
                        let slice = bestFullLetters.prefix(prefixLen)
                        let text = String(slice.map(\.char))
                        if phraseTier(text) >= 4 {
                            let reading = slice.map(\.pinyin).joined(separator: " ")
                            let consumed = consumedRawLength(forSyllables: slice.map(\.pinyin), in: rawCode)
                            appendEntry(text, reading: reading, consumedLength: consumed, isFullSpan: false)
                            emittedPrefixCount += 1
                            break
                        }
                    }
                    let twoSlice = bestFullLetters.prefix(2)
                    let twoText = String(twoSlice.map(\.char))
                    let twoReading = twoSlice.map(\.pinyin).joined(separator: " ")
                    let twoConsumed = consumedRawLength(forSyllables: twoSlice.map(\.pinyin), in: rawCode)
                    appendEntry(twoText, reading: twoReading, consumedLength: twoConsumed, isFullSpan: false)
                    emittedPrefixCount += 1
                } else {
                    for prefixLen in stride(from: min(4, bestFullLetters.count - 1), through: 2, by: -1) {
                        let slice = bestFullLetters.prefix(prefixLen)
                        let text = String(slice.map(\.char))
                        if phraseTier(text) >= 4 || prefixLen == 2 {
                            let reading = slice.map(\.pinyin).joined(separator: " ")
                            let consumed = consumedRawLength(forSyllables: slice.map(\.pinyin), in: rawCode)
                            appendEntry(text, reading: reading, consumedLength: consumed, isFullSpan: false)
                            emittedPrefixCount += 1
                        }
                    }
                }
                _ = emittedPrefixCount
            }
            for path in overflowFullPaths {
                let text = String(path.letters.map(\.char))
                let reading = path.letters.map(\.pinyin).joined(separator: " ")
                appendEntry(text, reading: reading, consumedLength: rawCode.count, isFullSpan: true)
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
                    let consumed = consumedRawLength(forLetterCount: wEdge.end, in: rawCode)
                    appendEntry(text, reading: reading, consumedLength: consumed, isFullSpan: false)
                }
            }
        }

        // 2. Unified Syllable-Level Typo + Omission + Mixed-Initial DAG (no 20/12-char cap).
        //    Handles arbitrary-length sentences with multiple typos, omitted letters, mixed initials,
        //    or combinations of both, scored with `WanxiangGrammar` + `exactPinyinMode: true`.
        let bestExactText = bestFullLetters.isEmpty ? "" : String(bestFullLetters.map(\.char))
        let bestExactIsKnownWord = bestExactText.count >= 2 && phraseTier(bestExactText) >= 5
        let allowFuzzy = correctionLevel != .off
        let exactLooksWeak = !bestExactIsKnownWord
            && (bestFullScore ?? Int.min) < (correctionLevel == .enhanced ? -18 : -22) * max(1, bestFullLetters.count)
        let exactHasWeakSeam: Bool = {
            guard allowFuzzy, !bestExactIsKnownWord, bestFullLetters.count >= 3 else { return false }
            if exactLooksWeak { return true }
            // Fast O(N) scan for an unnatural local bigram seam caused by a typo/omission that
            // accidentally landed on a valid syllable (e.g. shenhuo -> 什活, youhu -> 有糊, xianzi -> 现自).
            return data.withUnsafeBytes { bytes -> Bool in
                let table = bytes.bindMemory(to: UInt32.self)
                var covered = [Bool](repeating: false, count: bestFullLetters.count)
                for i in 0..<(bestFullLetters.count - 1) {
                    let two = String([bestFullLetters[i].char, bestFullLetters[i + 1].char])
                    if phraseTier(two) >= 4 {
                        covered[i] = true
                        covered[i + 1] = true
                    }
                }
                for i in 0..<bestFullLetters.count where !covered[i] {
                    let cur = bestFullLetters[i]
                    let badLeft = i > 0 && transition(table, 0, bestFullLetters[i - 1].id, cur.id) <= -7
                    let badRight = (i + 1 < bestFullLetters.count) && transition(table, 0, cur.id, bestFullLetters[i + 1].id) <= -7
                    if (badLeft && badRight) || (cur.prior < -22 && (badLeft || badRight)) {
                        return true
                    }
                }
                return false
            }
        }()

        if letterCount >= 2 && letterCount <= 72 {
            if bestFullLetters.isEmpty {
                // 2a. Pure short initial abbreviations (2..4 letters, e.g. nh -> 你好, wsm -> 为什么).
                if !cleanCode.contains("'"), (2...4).contains(cleanCode.count) {
                    let shortHits = decodePinyin26ShortInitials(code: cleanCode, context: context)
                    for hit in shortHits.prefix(3) {
                        appendEntry(hit.text, reading: hit.reading, consumedLength: rawCode.count, isFullSpan: true)
                    }
                }

                // 2b. Three-tier unified decoding:
                //     Tier 1: Pure typo/omission DAG (`allowFuzzy: true, allowInitials: false`).
                //             Clean 1-2 edit typo/omission sentences finish immediately with zero abbrev interference.
                //     Tier 2: Pure full+initial mixed DAG (`allowFuzzy: false, allowInitials: true`).
                //             Clean full+initial and pure-initial sentences finish with zero typo interference.
                //     Tier 3: Combined fuzzy+mixed DAG (`allowFuzzy: true, allowInitials: true`) when both
                //             pure tiers show heavy penalties (e.g. mixed jianpin + typo/omission sentences).
                var candidatePool: [(text: String, reading: String, score: Int, usedFuzzy: Bool, totalPenalty: Int, initialCount: Int, editCount: Int)] = []

                // Fast-path windowing for mid-typing long exact sentences: when a valid exact prefix
                // (>= 4 letters) already segments cleanly and the remaining 1..4 letters form a valid
                // partial pinyin prefix (e.g. `zh`, `zho`, `b`), restrict fuzzy/initial expansion to the
                // trailing window so mid-typing stays fast without losing typo recall on trailing typos.
                let tailLen = letterCount - maxExactReach
                let tailStr = (!cleanCode.contains("'") && maxExactReach >= 4 && (1...4).contains(tailLen))
                    ? String(cleanCode.suffix(tailLen))
                    : ""
                let tailIsValidPrefix = !tailStr.isEmpty && Pinyin26FuzzyTables.shared(for: byPinyin).validPrefixes.contains(tailStr)
                let tailFuzzyWindowStart: Int = tailIsValidPrefix ? max(0, maxExactReach - 4) : 0

                var tier1Clean = false
                if allowFuzzy && cleanCode.count >= 4 {
                    let t1 = decodePinyin26UnifiedFuzzyDAG(
                        code: cleanCode,
                        allowFuzzy: true,
                        allowInitials: false,
                        allowValidNeighborFallback: false,
                        context: context,
                        userFreq: userFreq,
                        touches: touches,
                        touchOffsets: touchOffsets,
                        fuzzyWindowStart: tailFuzzyWindowStart,
                        decodingProfile: decodingProfile
                    )
                    candidatePool.append(contentsOf: t1)
                    if let bestT1 = t1.first, bestT1.editCount <= 2, bestT1.totalPenalty >= -30 {
                        tier1Clean = true
                    }
                }

                // Always run Tier 2 (pure full+initial mixed DAG, zero typo interference) so clean
                // full+initial inputs like `tdui` (团队), `tuand` (团队), `mtzaos...` (每天早上...)
                // are never suppressed by an accidental 1-edit typo interpretation from Tier 1.
                // When Tier 1 already found a clean 1-2 edit typo path, apply a modest anti-hijack
                // offset to heavy-initial Tier 2 paths so typo sentences stay protected.
                let t2Raw = decodePinyin26UnifiedFuzzyDAG(
                    code: cleanCode,
                    allowFuzzy: false,
                    allowInitials: true,
                    allowValidNeighborFallback: false,
                    context: context,
                    userFreq: userFreq,
                    fuzzyWindowStart: tailFuzzyWindowStart,
                    decodingProfile: decodingProfile
                )
                let t2 = tier1Clean
                    ? t2Raw.map { item -> (text: String, reading: String, score: Int, usedFuzzy: Bool, totalPenalty: Int, initialCount: Int, editCount: Int) in
                        let hijackPenalty = item.initialCount >= 1
                            ? ((cleanCode.count <= 8 ? 16 : 6) + item.initialCount * 8)
                            : 0
                        return (item.text, item.reading, item.score - hijackPenalty, item.usedFuzzy, item.totalPenalty, item.initialCount, item.editCount)
                    }
                    : t2Raw
                candidatePool.append(contentsOf: t2)

                // Tier 3: Combined fuzzy+mixed DAG (`allowFuzzy: true, allowInitials: true`) only
                // when `allowFuzzy` is on and neither Tier 1 nor Tier 2 found a clean path.
                let tier2LooksClean: Bool = {
                    guard let bestT2 = t2.first, !bestT2.text.isEmpty else { return false }
                    let avgPenalty = Double(bestT2.totalPenalty) / Double(max(1, bestT2.text.count))
                    return avgPenalty >= -11.0 && bestT2.score >= -16 * bestT2.text.count
                }()
                if allowFuzzy && !tailIsValidPrefix && !tier1Clean && !tier2LooksClean {
                    let t3 = decodePinyin26UnifiedFuzzyDAG(
                        code: cleanCode,
                        allowFuzzy: true,
                        allowInitials: true,
                        allowValidNeighborFallback: false,
                        context: context,
                        userFreq: userFreq,
                        touches: touches,
                        touchOffsets: touchOffsets,
                        decodingProfile: decodingProfile
                    )
                    candidatePool.append(contentsOf: t3)
                }

                // Deduplicate by text keeping highest score across tiers, then sort by unified score.
                var bestByText: [String: (text: String, reading: String, score: Int, usedFuzzy: Bool, totalPenalty: Int, initialCount: Int, editCount: Int)] = [:]
                for item in candidatePool {
                    if let prev = bestByText[item.text], prev.score >= item.score { continue }
                    bestByText[item.text] = item
                }
                let unifiedHits = bestByText.values.sorted { $0.score > $1.score }
                for (idx, hit) in unifiedHits.prefix(10).enumerated() {
                    let shouldPromoteOverShort = idx == 0
                        && results.first?.isFullSpan == true
                        && (cleanCode.count > 4 || (!hit.usedFuzzy && hit.text.count < cleanCode.count))
                    if idx == 0 && results.isEmpty {
                        appendEntry(
                            hit.text,
                            reading: hit.reading,
                            consumedLength: rawCode.count,
                            isFullSpan: true,
                            isTypoCorrection: hit.usedFuzzy
                        )
                    } else if shouldPromoteOverShort {
                        if seenTexts.insert(hit.text).inserted {
                            results.insert(
                                Pinyin26Entry(
                                    text: hit.text,
                                    reading: hit.reading,
                                    consumedLength: rawCode.count,
                                    isFullSpan: true,
                                    isEmojiOrSymbol: false,
                                    isTypoCorrection: hit.usedFuzzy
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
                            isTypoCorrection: hit.usedFuzzy
                        )
                    }
                }

                // 2c. Fallback for cross-syllable boundary transpositions / extra letters when DAG still missed.
                if allowFuzzy, !cleanCode.contains("'"), results.first?.isFullSpan != true, cleanCode.count >= 4 {
                    let typoHits = decodePinyin26TypoVariants(
                        code: cleanCode,
                        enhanced: correctionLevel == .enhanced,
                        context: context,
                        userFreq: userFreq
                    )
                    for hit in typoHits.prefix(2) {
                        appendEntry(
                            hit.text,
                            reading: hit.reading,
                            consumedLength: rawCode.count,
                            isFullSpan: true,
                            isTypoCorrection: true
                        )
                    }
                }
            } else if allowFuzzy && correctionLevel != .conservative && cleanCode.count >= 4,
                      exactLooksWeak || exactHasWeakSeam || (!bestExactIsKnownWord && {
                          let codeLetters = Array(cleanCode.utf8.filter { $0 != 39 })
                          for (idx, t) in touches.enumerated() {
                              guard let t else { continue }
                              let bias = idx < codeLetters.count ? touchOffsets.effectiveOffset(for: codeLetters[idx]) : (x: 0.0, y: 0.0)
                              if max(abs(t.x - bias.x), abs(t.y - bias.y)) >= 0.28 { return true }
                          }
                          return false
                      }()) {
                let codeLetters = Array(cleanCode.utf8.filter { $0 != 39 })
                let hasEdgeTouch: Bool = {
                    for (idx, t) in touches.enumerated() {
                        guard let t else { continue }
                        let bias = idx < codeLetters.count ? touchOffsets.effectiveOffset(for: codeLetters[idx]) : (x: 0.0, y: 0.0)
                        if max(abs(t.x - bias.x), abs(t.y - bias.y)) >= 0.28 { return true }
                    }
                    return false
                }()
                let exactNeedsFallback = exactLooksWeak || exactHasWeakSeam
                // Exact segmentation succeeded, but either has a weak seam/low score or carries
                // a clear edge touch toward an adjacent key (e.g. `mihao` with `m` leaning toward `n`).
                // Apply strict exact-path protection: only single-edit (or <=2 in enhanced), same-char-count
                // corrections with strong confidence gain may displace an exact full-pinyin Top-1.
                let correctionHits = decodePinyin26UnifiedFuzzyDAG(
                    code: cleanCode,
                    allowFuzzy: true,
                    allowInitials: false,
                    allowValidNeighborFallback: exactNeedsFallback,
                    context: context,
                    userFreq: userFreq,
                    touches: touches,
                    touchOffsets: touchOffsets,
                    decodingProfile: decodingProfile
                )
                let maxAllowedEdits = correctionLevel == .enhanced ? 2 : 1
                let isFullGram = (T9SentenceDecoder.wanxiangGrammar?.isLite == false)
                let promoteMargin = hasEdgeTouch
                    ? (correctionLevel == .enhanced ? 14 : 20)
                    : (correctionLevel == .enhanced ? (isFullGram ? 40 : 36) : (isFullGram ? 54 : 48))
                let secondaryMargin = hasEdgeTouch
                    ? (correctionLevel == .enhanced ? 2 : 6)
                    : (correctionLevel == .enhanced ? 6 : 12)
                for (idx, hit) in correctionHits.prefix(3).enumerated() {
                    guard hit.text != bestExactText else { continue }
                    let sameLength = hit.text.count == bestExactText.count
                    let withinEditBudget = hit.editCount > 0 && hit.editCount <= maxAllowedEdits
                    let beatsExactConfidently = sameLength && withinEditBudget
                        && (bestFullScore.map { hit.score >= $0 + promoteMargin } ?? false)
                    if idx == 0 && beatsExactConfidently {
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
                    } else if sameLength && hit.editCount <= maxAllowedEdits + 1,
                              bestFullScore.map({ hit.score >= $0 + secondaryMargin }) ?? false {
                        appendEntry(
                            hit.text,
                            reading: hit.reading,
                            consumedLength: rawCode.count,
                            isFullSpan: true,
                            isTypoCorrection: true
                        )
                    }
                }
            } else if !cleanCode.contains("'"), (2...4).contains(cleanCode.count), byPinyin[cleanCode] == nil {
                // Short multi-letter codes that also happen to segment (e.g. `an`? no, `a`+`n` fails; `e`+`r` etc.)
                let shortHits = decodePinyin26ShortInitials(code: cleanCode, context: context)
                for hit in shortHits.prefix(2) {
                    appendEntry(hit.text, reading: hit.reading, consumedLength: rawCode.count, isFullSpan: true)
                }
            }
        }

        // 4. Incomplete / mid-syllable prefix words (e.g. `beijin` -> prefix `bei` or `nihaoj` -> `你好`).
        if bestFullLetters.isEmpty, let firstChunk = cleanCode.split(separator: "'").first, firstChunk.count >= 3 {
            let extLex = ModernExtLexicon.shared
            let maxSpan = min(extLex?.isFullPrimary == true ? 28 : 19, firstChunk.count)
            var prefixHits: [(span: Int, score: Int, text: String, reading: String)] = []
            if let extLex, extLex.isFullPrimary {
                for span in stride(from: maxSpan, through: 3, by: -1) {
                    let slice = firstChunk.prefix(span)
                    let extHits = extLex.lookupPinyin(slice, limit: 8)
                    for entry in extHits {
                        prefixHits.append((span, Int(entry.freq16), entry.word, entry.syllables.joined(separator: " ")))
                    }
                    if prefixHits.count >= 8 { break }
                }
            } else {
                data.withUnsafeBytes { bytes in
                    let words = bytes.bindMemory(to: UInt64.self)
                    for span in stride(from: maxSpan, through: 3, by: -1) {
                        let slice = firstChunk.prefix(span)
                        guard let key = Self.encodePinyinKey(slice) else { continue }
                        let matches = lookupExactPinyinWordLattice(key, exactPinyin: slice, in: words, limit: 6)
                        for m in matches {
                            let text = String(m.letters.map(\.char))
                            let reading = m.letters.map(\.pinyin).joined(separator: " ")
                            prefixHits.append((span, m.tier, text, reading))
                        }
                        if prefixHits.count >= 6 { break }
                    }
                }
            }
            prefixHits.sort { a, b in
                if a.span != b.span { return a.span > b.span }
                return a.score > b.score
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
                if byPinyin[key] != nil || getResources().extraByPinyin[key] != nil {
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
                    if let extras = getResources().extraByPinyin[key] {
                        for ch in extras {
                            guard results.count < maxCount else { break }
                            appendEntry(String(ch), reading: key, consumedLength: consumed, isFullSpan: isFull)
                        }
                    }
                    if enableFuzzyPinyin, results.count < maxCount,
                       let fuzzyTargets = Pinyin26FuzzyTables.shared(for: byPinyin).phoneticFuzzyMap[key] {
                        let fuzzyChars = mergedLetters(forSyllables: fuzzyTargets, maxPerSyllable: 8, totalLimit: 16)
                        for letter in fuzzyChars {
                            guard results.count < maxCount else { break }
                            appendEntry(String(letter.char), reading: letter.pinyin, consumedLength: consumed, isFullSpan: isFull)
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
                    let extras = (getResources().emojiMap[item.text] ?? []) + (getResources().symbolMap[item.text] ?? [])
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

    /// Heuristic check whether `code` looks like a pure-initials sequence (e.g. `jwjxlsdf`, `zmmmzmkl...`),
    /// where almost no vowels appear and no 3+ letter exact syllable exists.
    private func isLikelyPureInitials(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        let n = bytes.count
        guard n >= 4 else { return false }
        var vowelCount = 0
        for b in bytes {
            if b == 97 || b == 101 || b == 105 || b == 111 || b == 117 || b == 118 { // a e i o u v
                vowelCount += 1
            }
        }
        // Pure Mandarin initials have very few vowels (only a/e/o zero-initials); full/mixed pinyin has >= 30% vowels.
        return Double(vowelCount) / Double(n) < 0.16
    }

    private func decodePinyin26UnifiedFuzzyDAG(
        code: String,
        allowFuzzy: Bool,
        allowInitials: Bool,
        allowValidNeighborFallback: Bool,
        context: Context,
        userFreq: [String: [String: Int]],
        touches: [LetterTouch?] = [],
        touchOffsets: TouchOffsetLearner.Snapshot = .empty,
        fuzzyWindowStart: Int = 0,
        decodingProfile: DecodingProfile = .daily
    ) -> [(text: String, reading: String, score: Int, usedFuzzy: Bool, totalPenalty: Int, initialCount: Int, editCount: Int)] {
        let pureInitials = allowInitials && fuzzyWindowStart == 0 && isLikelyPureInitials(code)
        var graph: [[Edge]]
        if pureInitials {
            // Pure-initials graph: each letter is an initial edge (no fuzzy/typo distortion).
            graph = []
            for chunk in code.split(separator: "'") {
                let bytes = Array(chunk.utf8)
                let base = graph.count
                for i in 0..<bytes.count {
                    let singleKey = String(UnicodeScalar(bytes[i]))
                    let choices = byInitialLetter[singleKey] ?? []
                    if !choices.isEmpty {
                        graph.append([Edge(end: base + i + 1, choices: choices, penalty: -18, isInitial: true)])
                    } else {
                        graph.append([])
                    }
                }
            }
        } else {
            graph = buildPinyin26FuzzyGraph(
                code: code,
                allowInitials: allowInitials,
                allowFuzzy: allowFuzzy,
                allowValidNeighborFallback: allowValidNeighborFallback,
                touches: touches,
                touchOffsets: touchOffsets,
                fuzzyWindowStart: fuzzyWindowStart
            )
        }
        guard pruneReachable(&graph) else { return [] }

        let isSentenceProfile = decodingProfile == .sentence
        let beamWidth = allowInitials
            ? (isSentenceProfile ? (graph.count > 48 ? 26 : 36) : (graph.count > 48 ? 20 : 28))
            : nil
        let paths = data.withUnsafeBytes { bytes -> [Path] in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            var wg = pureInitials
                ? Array(repeating: [WordEdge](), count: graph.count)
                : buildExactPinyinWordEdges(code: code, charGraph: graph, words: words, userFreq: userFreq)
            if allowInitials {
                appendAbbrevWordEdges(
                    code: code,
                    charGraph: graph,
                    words: words,
                    pureInitialsMode: pureInitials,
                    windowStart: fuzzyWindowStart,
                    into: &wg
                )
            }
            let fuzzyBeamInfo: (locksKey: String, digits: String, personalVersion: Int)? =
                (!code.contains("'") && fuzzyWindowStart == 0 && !pureInitials)
                ? (
                    locksKey: "p26f:\(allowFuzzy ? 1 : 0):\(allowInitials ? 1 : 0):\(allowValidNeighborFallback ? 1 : 0):\(isSentenceProfile ? 1 : 0)",
                    digits: code,
                    personalVersion: 0
                )
                : nil
            return decode(
                graph,
                wordGraph: wg,
                native: [],
                context: context,
                grammar: T9SentenceDecoder.wanxiangGrammar,
                budgetLimit: allowInitials ? (isSentenceProfile ? 480_000 : 360_000) : (isSentenceProfile ? 320_000 : 240_000),
                heuristicBudgetLimit: allowInitials ? (isSentenceProfile ? 260_000 : 200_000) : (isSentenceProfile ? 200_000 : 150_000),
                exactPinyinMode: true,
                beamWidthOverride: beamWidth,
                decodingProfile: decodingProfile,
                incrementalBeamInfo: fuzzyBeamInfo,
                table: table,
                words: words
            ).0
        }

        guard let best = paths.first else { return [] }
        let charCount = best.letters.count
        let floor = isSentenceProfile
            ? best.score - max(charCount <= 2 ? 64 : 110, charCount * 22)
            : best.score - max(charCount <= 2 ? 48 : 80, charCount * 16)
        let relaxed = isSentenceProfile
            ? best.score - max(180, charCount * 36)
            : best.score - max(120, charCount * 24)
        let diverse = Self.selectDiverseTopSentences(
            paths,
            maxCount: 10,
            scoreFloor: floor,
            minGuaranteedFull: charCount >= 3 ? (isSentenceProfile ? 6 : 2) : 0,
            relaxedFloor: relaxed,
            relaxDiversity: isSentenceProfile
        )
        var results: [(text: String, reading: String, score: Int, usedFuzzy: Bool, totalPenalty: Int, initialCount: Int, editCount: Int)] = []
        var seen = Set<String>()
        for path in diverse {
            let text = String(path.letters.map(\.char))
            guard seen.insert(text).inserted else { continue }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            let usedFuzzy = allowFuzzy && (path.editCount > 0 || (path.totalPenalty < 0 && path.initialCount == 0))
            results.append((text, reading, path.score, usedFuzzy, path.totalPenalty, path.initialCount, path.editCount))
        }
        return results
    }

    private func decodePinyin26ShortInitials(
        code: String,
        context: Context
    ) -> [(text: String, reading: String, score: Int)] {
        guard (2...4).contains(code.count) else { return [] }
        let codeBytes = Array(code.utf8)
        if p26AbbrevCount > 0 {
            let rawEntries = data.withUnsafeBytes { bytes in
                lookupP26NativeAbbrevs(initials: codeBytes, in: bytes.bindMemory(to: UInt64.self), limit: 16)
            }
            var scored: [(text: String, reading: String, score: Int)] = []
            var seen = Set<String>()
            for entry in rawEntries {
                var letters: [Letter] = []
                letters.reserveCapacity(entry.ids.count)
                var ok = true
                for (i, cid) in entry.ids.enumerated() {
                    let b = codeBytes[i]
                    if cid < byIDAllPinyins.count, let matched = byIDAllPinyins[cid].first(where: { $0.pinyin.utf8.first == b }) {
                        letters.append(matched)
                    } else {
                        ok = false
                        break
                    }
                }
                guard ok else { continue }
                let text = String(letters.map(\.char))
                guard seen.insert(text).inserted else { continue }
                let reading = letters.map(\.pinyin).joined(separator: " ")
                let lm = phraseScore(text, context: context) ?? -40
                scored.append((text, reading, entry.priority + lm / 4))
            }
            return scored.sorted { $0.score > $1.score }
        }

        let t9Digits = T9PinyinSession.digits(for: code)
        let entries = lookupExactAbbrevs(digits: t9Digits)
        let codeChars = Array(code)
        var scored: [(text: String, reading: String, score: Int)] = []
        var seen = Set<String>()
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
        return scored.sorted { $0.score > $1.score }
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
        let maxNeighborVariants = enhanced ? 6 : 3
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
        let limit = enhanced ? 4 : 3
        var scored: [(text: String, reading: String, score: Int)] = []
        var seenText = Set<String>()

        for item in candidates.prefix(limit) {
            var graph = buildPinyin26Graph(code: item.variant, allowInitials: false)
            guard pruneReachable(&graph) else { continue }
            let paths = data.withUnsafeBytes { bytes -> [Path] in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wg = buildExactPinyinWordEdges(code: item.variant, charGraph: graph, words: words, userFreq: userFreq)
                return decode(
                    graph,
                    wordGraph: wg,
                    native: [],
                    context: context,
                    grammar: T9SentenceDecoder.wanxiangGrammar,
                    budgetLimit: 64_000,
                    heuristicBudgetLimit: 48_000,
                    exactPinyinMode: true,
                    table: table,
                    words: words
                ).0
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
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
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

                    let extLex = ModernExtLexicon.shared
                    for start in 0..<sylCount {
                        let maxSpan = min(6, sylCount - start)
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
                                guard (3...28).contains(joined.count) else { continue }
                                if let extLex, extLex.isFullPrimary {
                                    let extHits = extLex.lookupPinyin(joined[...], limit: 12)
                                    for entry in extHits where entry.tier >= 3 {
                                        guard seenWords.insert(entry.word).inserted,
                                              let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                            continue
                                        }
                                        wg[start].append(
                                            WordEdge(
                                                end: start + span,
                                                letters: resolved.letters,
                                                tier: entry.tier,
                                                wordKey: resolved.wordKey,
                                                freq16: entry.freq16
                                            )
                                        )
                                    }
                                } else {
                                    if latticeCount > 0, joined.count <= 19, let key = Self.encodePinyinKey(joined[...]) {
                                        let matches = lookupExactPinyinWordLattice(key, exactPinyin: joined[...], in: words, limit: 12)
                                        for match in matches {
                                            let text = String(match.letters.map(\.char))
                                            if seenWords.insert(text).inserted {
                                                let wKey = Self.packWordKey(match.letters)
                                                wg[start].append(WordEdge(end: start + span, letters: match.letters, tier: match.tier, wordKey: wKey))
                                            }
                                        }
                                    }
                                    // Legacy v2 supplement path.
                                    if let extLex {
                                        let extHits = extLex.lookupPinyin(joined[...], limit: 6)
                                        for entry in extHits where entry.tier >= 4 {
                                            guard seenWords.insert(entry.word).inserted,
                                                  let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                                continue
                                            }
                                            wg[start].append(
                                                WordEdge(
                                                    end: start + span,
                                                    letters: resolved.letters,
                                                    tier: entry.tier,
                                                    wordKey: resolved.wordKey,
                                                    freq16: entry.freq16
                                                )
                                            )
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
                        freqSnapshot: freqSnapshot,
                        predSnapshot: predSnapshot,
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
        consumedRawLength(forLetterCount: syllables.reduce(0) { $0 + $1.count }, in: rawCode)
    }

    private func consumedRawLength(forLetterCount letterCount: Int, in rawCode: String) -> Int {
        var needed = letterCount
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
