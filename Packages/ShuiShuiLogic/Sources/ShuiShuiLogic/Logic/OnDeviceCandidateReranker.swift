import Foundation

/// Lightweight, zero-copy, offline on-device candidate reranker for 26-key and T9 Chinese decoding.
///
/// Extracts an 18-dimensional global feature vector per full-span candidate using the already-mmap'd
/// `Mandarin.t9` lexicon and `WanxiangGrammar` trie (zero extra memory footprint, < 0.5 ms per query),
/// then scores candidates with a trained Pairwise MLP + linear residual model with strict
/// exact-path / top-1 anti-regression margin gating.
public final class OnDeviceCandidateReranker: @unchecked Sendable {
    public enum InputKind: Int, Sendable {
        case pinyin26 = 0
        case t9 = 1
    }

    /// Structured path metadata passed from the decoder into the reranking layer so no signal is lost.
    public struct CandidateMetadata: Sendable {
        public let dagRank: Int
        public let isTypoCorrection: Bool
        public let isAbbreviation: Bool
        public let editCount: Int
        public let initialCount: Int
        public let userFreqBonus: Double

        public init(
            dagRank: Int,
            isTypoCorrection: Bool = false,
            isAbbreviation: Bool = false,
            editCount: Int = 0,
            initialCount: Int = 0,
            userFreqBonus: Double = 0
        ) {
            self.dagRank = dagRank
            self.isTypoCorrection = isTypoCorrection
            self.isAbbreviation = isAbbreviation
            self.editCount = editCount
            self.initialCount = initialCount
            self.userFreqBonus = userFreqBonus
        }
    }

    /// 18-dimensional feature vector for Learning-to-Rank training and inference.
    public struct FeatureVector: Sendable {
        public let values: [Double]
        public static let dimension = 18
    }

    /// Trained pairwise ranking model parameters (linear + 1-hidden-layer MLP residual).
    public struct ModelWeights: Codable, Sendable {
        public var linear: [Double]       // [18]
        public var hiddenW: [[Double]]    // [H][18]
        public var hiddenB: [Double]      // [H]
        public var outW: [Double]         // [H]
        public var promoteMarginP26: Double
        public var promoteMarginT9: Double
        public var rankPenaltyP26: Double
        public var rankPenaltyT9: Double

        /// Trained pairwise ranking weights (trained offline via Scripts/train_reranker.py on isolated corpus with WanxiangLite.gram).
        public static let `default` = ModelWeights(
            linear: [
                0.42657,  // 0:  rankNorm
                0.06573,  // 1:  avgWordGramScore
                0.14784,  // 2:  minSeamGramScore
                0.10504,  // 3:  rearGramScore
                0.00000,  // 4:  ctxTransitionGramScore
                0.30995,  // 5:  avgCharLMScore
                0.44100,  // 6:  wordCoverageRatio
               -0.07010,  // 7:  avgWordTier
               -0.55070,  // 8:  orphanCharRatio
                0.18852,  // 9:  maxWordLenNorm
                0.32193,  // 10: wordBigramDensity
               -0.08571,  // 11: charCountNorm
               -0.03459,  // 12: inputLenMismatch
               -0.06216,  // 13: isTypoCorrection
               -0.28143,  // 14: isAbbreviation
                0.00000,  // 15: userFreqBonus
                0.00000,  // 16: rareReadingRatio
                0.00000,  // 17: modeIndicator
            ],
            hiddenW: [
                [0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000, 0.00000],
                [0.88597, 0.13217, 0.29309, 0.21284, 0.00000, 0.64333, 0.92486, -0.14167, -1.14936, 0.39739, 0.67411, -0.17614, -0.07229, -0.13038, -0.58744, 0.00000, 0.00000, 0.00094],
                [0.42411, 0.06327, 0.14030, 0.10188, 0.00000, 0.30796, 0.44272, -0.06782, -0.55019, 0.19023, 0.32269, -0.08432, -0.03461, -0.06241, -0.28120, 0.00000, 0.00000, 0.00045],
                [0.06437, 0.00960, 0.02130, 0.01547, 0.00000, 0.04674, 0.06719, -0.01029, -0.08351, 0.02887, 0.04898, -0.01280, -0.00525, -0.00947, -0.04268, 0.00000, 0.00000, 0.00007],
            ],
            hiddenB: [-0.00690, 1.16385, 0.55884, 0.08515],
            outW: [0.00000, 2.08915, 1.00006, 0.15178],
            promoteMarginP26: 0.85,
            promoteMarginT9: 0.58,
            rankPenaltyP26: 0.04,
            rankPenaltyT9: 0.08
        )
    }

    public static let shared = OnDeviceCandidateReranker()

    private let lock = NSLock()
    private var weights: ModelWeights
    private var cacheOrder: [String] = []
    private var cacheMap: [String: String] = [:] // cacheKey -> promoted top1 text
    private let maxCacheEntries = 64

    /// Common Chinese function characters that legitimately appear standalone between content words.
    private static let functionChars: Set<Character> = [
        "的", "了", "在", "是", "我", "你", "他", "她", "它", "们",
        "有", "和", "就", "也", "都", "不", "很", "把", "被", "给",
        "去", "来", "到", "从", "向", "对", "跟", "与", "或", "而",
        "着", "过", "得", "地", "吧", "吗", "呢", "啊", "呀", "啦",
        "这", "那", "个", "一", "两", "几", "多", "少", "再", "又",
        "还", "才", "刚", "最", "更", "太", "真", "好", "会", "能",
        "要", "想", "说", "看", "做", "吃", "喝", "买", "点", "用",
    ]

    public init(weights: ModelWeights = .default) {
        self.weights = weights
    }

    public func updateWeights(_ newWeights: ModelWeights) {
        lock.lock()
        weights = newWeights
        cacheMap.removeAll()
        cacheOrder.removeAll()
        lock.unlock()
    }

    public func loadWeights(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(ModelWeights.self, from: data)
        updateWeights(decoded)
    }

    public func clearCache() {
        lock.lock()
        cacheMap.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// Evaluates a feature vector with the trained Linear + MLP residual model.
    public func score(features: FeatureVector) -> Double {
        lock.lock()
        let w = weights
        lock.unlock()
        return Self.evaluate(features.values, weights: w)
    }

    private static func evaluate(_ x: [Double], weights w: ModelWeights) -> Double {
        let d = min(x.count, w.linear.count)
        var total = 0.0
        for i in 0..<d {
            total += x[i] * w.linear[i]
        }
        let hCount = min(w.hiddenW.count, min(w.hiddenB.count, w.outW.count))
        for h in 0..<hCount {
            var acc = w.hiddenB[h]
            let row = w.hiddenW[h]
            let rLen = min(d, row.count)
            for i in 0..<rLen {
                acc += x[i] * row[i]
            }
            // ReLU / GELU-like smooth activation
            let act = acc > 0 ? acc : 0.05 * acc
            total += act * w.outW[h]
        }
        return total
    }

    /// Extracts the 18-dimensional feature vector for a candidate sentence/word.
    public func extractFeatures(
        text: String,
        context: String,
        inputKind: InputKind,
        expectedLength: Int,
        meta: CandidateMetadata
    ) -> FeatureVector? {
        guard let model = T9SentenceDecoder.shared else { return nil }
        return extractFeatures(
            text: text,
            context: context,
            inputKind: inputKind,
            expectedLength: expectedLength,
            meta: meta,
            model: model,
            grammar: T9SentenceDecoder.wanxiangGrammar
        )
    }

    internal func extractFeatures(
        text: String,
        context: String,
        inputKind: InputKind,
        expectedLength: Int,
        meta: CandidateMetadata,
        model: T9SentenceDecoder,
        grammar: WanxiangGrammar?
    ) -> FeatureVector? {
        let chars = Array(text)
        let n = chars.count
        guard n >= 2 else { return nil }

        // 1. Greedy + DP maximum-word segmentation over `Mandarin.t9` weighted phrases
        //    so we evaluate word-level WanxiangGrammar collocations uniformly across ALL candidates
        //    (eliminating the char-step vs word-step accumulation mismatch from Beam Search).
        var segs: [(start: Int, end: Int, text: String, tier: Int, wordKey: UInt64)] = []
        segs.reserveCapacity(n)

        var coveredChars = 0
        var totalWordTier = 0
        var wordSegCount = 0
        var maxWordLen = 1
        var orphanCount = 0
        var rareCount = 0

        // DP segmentation maximizing sum of phrase tier bonuses
        var dpScore = Array(repeating: Int.min / 4, count: n + 1)
        var dpPrev = Array(repeating: -1, count: n + 1)
        var dpTier = Array(repeating: 0, count: n + 1)
        dpScore[0] = 0

        for i in 0..<n where dpScore[i] > Int.min / 8 {
            // Single-char step
            let singleVal = dpScore[i] + (Self.functionChars.contains(chars[i]) ? 1 : -2)
            if singleVal > dpScore[i + 1] {
                dpScore[i + 1] = singleVal
                dpPrev[i + 1] = i
                dpTier[i + 1] = 0
            }
            // Multi-char word steps (2..4 chars)
            let maxSpan = min(4, n - i)
            if maxSpan >= 2 {
                for span in 2...maxSpan {
                    let sub = String(chars[i..<(i + span)])
                    let tier = model.phraseTier(sub)
                    if tier >= 4 {
                        let bonus = tier * span + (span >= 3 ? span * 3 : 0)
                        let candVal = dpScore[i] + bonus
                        if candVal > dpScore[i + span] {
                            dpScore[i + span] = candVal
                            dpPrev[i + span] = i
                            dpTier[i + span] = tier
                        }
                    }
                }
            }
        }

        // Backtrack optimal segmentation
        var pos = n
        while pos > 0 {
            let prev = dpPrev[pos] >= 0 ? dpPrev[pos] : pos - 1
            let sub = String(chars[prev..<pos])
            let tier = dpTier[pos]
            let letters = sub.compactMap { model.byChar[$0] }
            let wKey = letters.count == sub.count ? T9SentenceDecoder.packWordKey(letters) : 0
            segs.append((prev, pos, sub, tier, wKey))
            pos = prev
        }
        segs.reverse()

        for s in segs {
            let len = s.end - s.start
            if len >= 2 {
                coveredChars += len
                totalWordTier += s.tier
                wordSegCount += 1
                if len > maxWordLen { maxWordLen = len }
            } else if let ch = s.text.first {
                if !Self.functionChars.contains(ch) {
                    orphanCount += 1
                }
                if model.byChar[ch]?.isRareReading == true {
                    rareCount += 1
                }
            }
        }

        // 2. Global WanxiangGrammar scoring over the clean word segmentation
        var avgWordGram = 0.0
        var minSeamGram = 0.0
        var rearGram = 0.0
        var ctxTransGram = 0.0

        if let g = grammar, g.isLoaded {
            let missThreshold = g.configuration.weakCollocationPenalty + 0.5
            let missFloor = g.isLite ? -12.5 : -16.0
            g.withReader { reader in
                guard let reader else { return }
                var sumGram = 0.0
                var worst = 100.0
                var runningCtx = String(context.suffix(4))
                for (idx, seg) in segs.enumerated() {
                    let isLast = (idx == segs.count - 1)
                    let gs = reader.score(context: runningCtx, word: seg.text, isRear: isLast)
                    let clamped = gs > missThreshold ? max(-14.0, min(14.0, gs)) : missFloor
                    // Weight by character length so 2..4-char words and single chars are strictly length-normalized
                    let segLen = Double(seg.end - seg.start)
                    sumGram += clamped * segLen
                    if idx > 0 && clamped < worst {
                        worst = clamped
                    }
                    if idx == 0 && !context.isEmpty {
                        ctxTransGram = clamped / 12.0
                    }
                    if isLast {
                        rearGram = clamped / 12.0
                    }
                    runningCtx = String((runningCtx + seg.text).suffix(4))
                }
                avgWordGram = (sumGram / Double(n)) / 10.0
                minSeamGram = (worst < 99.0 ? worst : 0.0) / 12.0
            }
        }

        // 3. Mandarin.t9 char-level LM + word-bigram density (combining WanxiangGrammar + Mandarin.t9 T9C6 word-bigrams)
        let lmCtx = model.context(from: context)
        let rawCharLM = model.phraseScore(text, context: lmCtx) ?? (-35 * n)
        let avgCharLM = (Double(rawCharLM) / Double(n) + 25.0) / 25.0

        // Word-bigram hits between consecutive segmented words (including 1-char <-> 2..4-char transitions)
        var bigramScoreSum = 0.0
        var bigramChecks = 0
        if segs.count >= 2 {
            model.data.withUnsafeBytes { bytes in
                let wordsBuf = bytes.bindMemory(to: UInt64.self)
                for idx in 1..<segs.count {
                    let prev = segs[idx - 1]
                    let cur = segs[idx]
                    let k1: UInt64 = prev.wordKey != 0 ? prev.wordKey : (prev.text.count == 1 ? UInt64(model.byChar[prev.text.first!]?.id ?? 0) : 0)
                    let k2: UInt64 = cur.wordKey != 0 ? cur.wordKey : (cur.text.count == 1 ? UInt64(model.byChar[cur.text.first!]?.id ?? 0) : 0)
                    guard k1 != 0 && k2 != 0 else { continue }
                    bigramChecks += 1
                    var hitVal = 0.0
                    let t9Bonus = model.wordBigramBonus(k1, k2, in: wordsBuf)
                    if t9Bonus > 0 {
                        hitVal = min(1.0, Double(t9Bonus) / 16.0)
                    }
                    if let g = grammar, g.isLoaded, g.rawValue(for: prev.text + cur.text) != nil {
                        hitVal = max(hitVal, 1.0)
                    }
                    bigramScoreSum += hitVal
                }
            }
        }
        let wordBigramDensity = bigramChecks > 0 ? bigramScoreSum / Double(bigramChecks) : 0.0

        let wordCoverageRatio = Double(coveredChars) / Double(n)
        let avgWordTier = wordSegCount > 0 ? (Double(totalWordTier) / Double(wordSegCount)) / 12.0 : 0.0
        let orphanRatio = Double(orphanCount) / Double(n)
        let maxWordLenNorm = Double(maxWordLen) / 4.0
        let charCountNorm = min(1.5, Double(n) / 16.0)
        let lenMismatch = expectedLength > 0 ? Double(abs(n - expectedLength)) / Double(max(n, expectedLength)) : 0.0
        let rareRatio = Double(rareCount) / Double(n)

        return FeatureVector(values: [
            -Double(meta.dagRank) / 10.0,            // 0
            avgWordGram,                             // 1
            minSeamGram,                             // 2
            rearGram,                                // 3
            ctxTransGram,                            // 4
            avgCharLM,                               // 5
            wordCoverageRatio,                       // 6
            avgWordTier,                             // 7
            orphanRatio,                             // 8
            maxWordLenNorm,                          // 9
            wordBigramDensity,                       // 10
            charCountNorm,                           // 11
            lenMismatch,                             // 12
            meta.isTypoCorrection ? 1.0 : 0.0,       // 13
            meta.isAbbreviation ? 1.0 : 0.0,         // 14
            min(1.0, meta.userFreqBonus / 20.0),     // 15
            rareRatio,                               // 16
            inputKind == .t9 ? 1.0 : 0.0,            // 17
        ])
    }

    /// Reranks the top full-span candidates while preserving original `Candidate.index` and selection semantics.
    /// Only promotes a challenger from rank 1..7 to position 0 when its calibrated global score beats the
    /// primary candidate by at least `promoteMargin` (protecting against top-1 regression and flicker).
    public func rerank(
        _ candidates: [Candidate],
        context: String,
        inputKind: InputKind,
        maxInspect: Int = 6
    ) -> [Candidate] {
        guard candidates.count >= 2,
              let first = candidates.first,
              first.text.count >= 4,
              !first.isT9Learned,
              !first.isMixedEnglish,
              !first.isURLCandidate,
              !first.isContactLexicon,
              first.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              let model = T9SentenceDecoder.shared else {
            return candidates
        }

        let targetLen = first.text.count
        let inspectSlice = Array(candidates.prefix(min(maxInspect, candidates.count)))

        // Check lightweight LRU cache
        let cacheKey = "\(inputKind.rawValue)|\(context.suffix(4))|\(inspectSlice.map(\.text).joined(separator: "/"))"
        lock.lock()
        let activeWeights = weights
        if let cachedTop = cacheMap[cacheKey] {
            lock.unlock()
            if cachedTop == first.text { return candidates }
            if let idx = candidates.firstIndex(where: { $0.text == cachedTop }), idx > 0 {
                var reordered = candidates
                reordered.insert(reordered.remove(at: idx), at: 0)
                return reordered
            }
            return candidates
        }
        lock.unlock()

        let grammar = T9SentenceDecoder.wanxiangGrammar
        let baseMargin = inputKind == .t9 ? activeWeights.promoteMarginT9 : activeWeights.promoteMarginP26
        // Short 4-5 char everyday phrases already have strong exact char-LM/word-lattice signals;
        // require extra margin before displacing Top-1 to prevent false flips like "你吃饭了吗" -> "你吃到了吗".
        let margin = baseMargin + (targetLen <= 5 ? 0.35 : 0.0)
        let rankPenalty = inputKind == .t9 ? activeWeights.rankPenaltyT9 : activeWeights.rankPenaltyP26

        // Only compete among full-span Chinese candidates of matching (or very close) length so
        // partial prefix candidates are never erroneously promoted over a complete sentence!
        var scored: [(indexInCandidates: Int, score: Double)] = []
        scored.reserveCapacity(inspectSlice.count)

        for (idx, cand) in inspectSlice.enumerated() {
            guard cand.text.count >= 2,
                  abs(cand.text.count - targetLen) <= 1,
                  !cand.isT9SentencePrefix,
                  !cand.isT9EmojiCandidate,
                  !cand.isMixedEnglish,
                  cand.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
                continue
            }
            let meta = CandidateMetadata(
                dagRank: idx,
                isTypoCorrection: cand.isT9TypoCorrection,
                isAbbreviation: cand.isT9Abbreviation
            )
            guard let fv = extractFeatures(
                text: cand.text,
                context: context,
                inputKind: inputKind,
                expectedLength: targetLen,
                meta: meta,
                model: model,
                grammar: grammar
            ) else { continue }
            let rawScore = Self.evaluate(fv.values, weights: activeWeights)
            let adjusted = rawScore - Double(idx) * rankPenalty
            scored.append((idx, adjusted))
        }

        guard let baseEntry = scored.first(where: { $0.indexInCandidates == 0 }) else {
            return candidates
        }

        var winnerIdx = 0
        var bestScore = baseEntry.score + margin
        for entry in scored where entry.indexInCandidates > 0 {
            if entry.score > bestScore {
                bestScore = entry.score
                winnerIdx = entry.indexInCandidates
            }
        }

        let winnerText = candidates[winnerIdx].text
        lock.lock()
        if cacheMap[cacheKey] == nil {
            cacheOrder.append(cacheKey)
            if cacheOrder.count > maxCacheEntries {
                let evicted = cacheOrder.removeFirst()
                cacheMap.removeValue(forKey: evicted)
            }
        }
        cacheMap[cacheKey] = winnerText
        lock.unlock()

        guard winnerIdx > 0 else { return candidates }
        var reordered = candidates
        reordered.insert(reordered.remove(at: winnerIdx), at: 0)
        return reordered
    }
}
