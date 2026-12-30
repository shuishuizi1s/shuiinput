import Foundation

/// Tunable scoring parameters for T9SentenceDecoder (overridable via environment variables in benchmarks).
public struct T9DecoderTuning: Equatable, Sendable {
    public var charBonus: Int = -4
    public var wordBigramScale: Int = 10
    public var compoundThreshold: Int = 20
    public var compoundDivisor: Int = 3
    public var lexicalTierBase: Int = 5
    public var marginPlain: Int = 8
    public var marginStrong2: Int = 28
    public var marginPhrase: Int = 34
    public var lengthSlackPerChar: Int = 3
    public var initialPenalty: Int = -18

    public init() {}

    public static let `default`: T9DecoderTuning = {
        var t = T9DecoderTuning()
        let env = ProcessInfo.processInfo.environment
        if let v = env["T9_CHAR_BONUS"].flatMap(Int.init) { t.charBonus = v }
        if let v = env["T9_WORD_BIGRAM_SCALE"].flatMap(Int.init) { t.wordBigramScale = v }
        if let v = env["T9_COMPOUND_THRESHOLD"].flatMap(Int.init) { t.compoundThreshold = v }
        if let v = env["T9_COMPOUND_DIVISOR"].flatMap(Int.init), v > 0 { t.compoundDivisor = v }
        if let v = env["T9_LEXICAL_TIER_BASE"].flatMap(Int.init) { t.lexicalTierBase = v }
        if let v = env["T9_MARGIN_PLAIN"].flatMap(Int.init) { t.marginPlain = v }
        if let v = env["T9_MARGIN_STRONG2"].flatMap(Int.init) { t.marginStrong2 = v }
        if let v = env["T9_MARGIN_PHRASE"].flatMap(Int.init) { t.marginPhrase = v }
        if let v = env["T9_LENGTH_SLACK"].flatMap(Int.init) { t.lengthSlackPerChar = v }
        if let v = env["T9_INITIAL_PENALTY"].flatMap(Int.init) { t.initialPenalty = v }
        return t
    }()
}

/// Full-key T9 decoding. The native candidate remains selectable at its Rime
/// index. A synthesized sentence has no corresponding entry in Rime's menu.
public extension Candidate {
    fileprivate static let sentenceIndex = -9000
    fileprivate static let abbreviationIndex = -9010
    fileprivate static let sentencePrefixIndex = -9030
    fileprivate static let typoCorrectionIndex = -9040
    fileprivate static let sentenceFinalParticleIndex = -9050
    internal static let emojiCandidateBase = -9060
    internal static let standaloneFullBase = -10_000
    internal static let standalonePrefixBase = -20_000

    var isT9Sentence: Bool { (Self.sentenceIndex - 3 ... Self.sentenceIndex).contains(index) }
    var isT9Abbreviation: Bool { (Self.abbreviationIndex - 5 ... Self.abbreviationIndex).contains(index) }
    var isT9SentencePrefix: Bool {
        (Self.sentencePrefixIndex - 2 ... Self.sentencePrefixIndex).contains(index)
            || (-39_999 ... Self.standalonePrefixBase).contains(index)
    }
    var isT9StandaloneFull: Bool { (-19_999 ... Self.standaloneFullBase).contains(index) }
    var isT9EmojiCandidate: Bool { (-9099 ... Self.emojiCandidateBase).contains(index) }
    var isT9TypoCorrection: Bool { (Self.typoCorrectionIndex - 2 ... Self.typoCorrectionIndex).contains(index) }
    var isSentenceFinalParticle: Bool { index == Self.sentenceFinalParticleIndex }
}

public extension CompositionState {
    /// When the sentence ends with a modal-particle syllable (ba/ya/ma/ne/la/a/wa/o/yo/lo)
    /// and cannot combine with preceding characters into a high-frequency word, prefers
    /// the corresponding modal particle (吧/呀/吗/呢/啦/啊/哇/哦/哟/咯) as the final character.
    func preferringSentenceFinalParticle(precedingContext: String = "") -> CompositionState {
        guard let model = T9SentenceDecoder.shared else { return self }
        return model.preferringSentenceFinalParticle(in: self, precedingContext: precedingContext)
    }
}

public extension T9PinyinSession {
    static func prepareSentenceDecoder() {
        _ = T9SentenceDecoder.shared
    }

    /// Releases the in-memory T9 decoder dictionaries and decode cache under memory pressure.
    /// They will be lazily rebuilt from the memory-mapped `Mandarin.t9` file on next T9 input.
    static func releaseSentenceDecoderMemory() {
        T9SentenceDecoder.releaseMemory()
    }

    func rankedCandidates(
        _ candidates: [Candidate],
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalPredictions: PersonalPredictionStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        personalPredSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        isCancelled: () -> Bool = { false },
        onFullPaths: (([Candidate]) -> Void)? = nil
    ) -> [Candidate] {
        guard !isCancelled(),
              let first = candidates.first, let hint = first.comment,
              unlockedInput.last != "'",
              lockedSegments.count <= 24, unlockedInput.utf8.count <= 64,
              let model = T9SentenceDecoder.shared else { return candidates }
        let chunks = unlockedInput.split(separator: "'")
        guard matchingReading(hint, for: chunks) != nil else { return candidates }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let predSnap = personalPredSnapshot ?? personalPredictions?.makeDecodeSnapshot()
        let context = model.context(from: precedingContext)
        if (1...2).contains(first.text.count) {
            guard candidates.count > 1 else { return candidates }
            return model.rankShort(
                candidates,
                context: context,
                precedingText: precedingContext,
                freqSnapshot: freqSnap,
                predSnapshot: predSnap,
                matching: { reading in
                    matchingReading(reading, for: chunks) != nil
                }
            )
        }
        guard (3...24).contains(first.text.count) else { return candidates }
        return model.rank(
            candidates,
            locks: lockedSegments,
            digits: unlockedInput,
            context: context,
            freqSnapshot: freqSnap,
            predSnapshot: predSnap,
            isCancelled: isCancelled,
            onFullPaths: onFullPaths
        )
    }

    /// Decodes mixed full-pinyin + single-digit initial sequences (e.g. `965468` = `wo jin t` -> `我今天`,
    /// `649244266` = `ni zai gan m` -> `你在干嘛`) using a unified DAG with both full-syllable edges,
    /// word-lattice hyperedges, and penalized single-digit initial edges.
    func mergingMixedAbbreviationCandidates(
        into candidates: [Candidate],
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalPredictions: PersonalPredictionStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        personalPredSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        guard !isCancelled(),
              !candidates.isEmpty,
              unlockedInput.last != "'",
              lockedSegments.count <= 12,
              (4...16).contains(unlockedInput.utf8.count),
              candidates.first?.isT9Abbreviation != true,
              let model = T9SentenceDecoder.shared else { return candidates }
        let chunks = unlockedInput.split(separator: "'")
        let context = model.context(from: precedingContext)
        // If the primary candidate is already a valid full-syllable reading that is either
        // a known dictionary word or has a solid LM score, never let mixed initials override it.
        var hasValidFullPrimary = false
        if let first = candidates.first, let hint = first.comment,
           matchingReading(hint, for: chunks) != nil {
            hasValidFullPrimary = true
            if model.phraseTier(first.text) >= 3 {
                return candidates
            }
            if let score = model.phraseScore(first.text, context: context), score >= -30 * first.text.count {
                return candidates
            }
        }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let predSnap = personalPredSnapshot ?? personalPredictions?.makeDecodeSnapshot()
        return model.rankMixedAbbreviation(
            candidates,
            locks: lockedSegments,
            digits: unlockedInput,
            context: context,
            hasValidFullPrimary: hasValidFullPrimary,
            freqSnapshot: freqSnap,
            predSnapshot: predSnap,
            isCancelled: isCancelled
        )
    }

    /// Merges Rime-probed `full_syllable + initial` abbreviation candidates (e.g. `明天` for `64648`)
    /// into the primary candidate list using `Mandarin.t9` LM scores so high-frequency words beat
    /// accidental full-syllable collisions (`你牛`, `妓女`, `我哦`) without displacing exact single-char
    /// syllables (`民`, `只`, `谈`) from position 0.
    func mergingAbbreviationCandidates(
        _ probed: [Candidate],
        expectedCharCount: Int,
        into candidates: [Candidate],
        precedingContext: String = ""
    ) -> [Candidate] {
        guard !probed.isEmpty else { return candidates }
        let existing = Set(candidates.map(\.text))
        var seen = existing
        var filtered: [Candidate] = []
        for item in probed {
            guard item.text.count == expectedCharCount,
                  item.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
                  seen.insert(item.text).inserted else { continue }
            filtered.append(item)
        }
        guard !filtered.isEmpty else { return candidates }

        let model = T9SentenceDecoder.shared
        let context = model?.context(from: precedingContext) ?? .sentenceStart
        let scored: [(candidate: Candidate, score: Int?)] = filtered.map { ($0, model?.phraseScore($0.text, context: context)) }
        let ordered = scored.sorted { a, b in
            switch (a.score, b.score) {
            case let (sa?, sb?): return sa > sb
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }

        let primary = candidates.first
        let primaryIsSameLength = primary?.text.count == expectedCharCount
        let primaryScore = primaryIsSameLength ? primary.flatMap { model?.phraseScore($0.text, context: context) } : nil
        let primaryIsFrequentWord = primary.map { (model?.phraseTier($0.text) ?? 0) >= 7 } ?? false

        var result = candidates
        var added = 0
        for entry in ordered {
            guard added < 3 else { break }
            if let score = entry.score {
                if let pScore = primaryScore, score < pScore - 16 { continue }
                if primaryScore == nil, score < -105 { continue }
            } else if added > 0 {
                continue
            }
            let promoteMargin = primaryIsFrequentWord ? 28 : 16
            let promote: Bool
            if added == 0, primaryIsSameLength,
               let score = entry.score, let pScore = primaryScore {
                promote = score >= pScore + promoteMargin
            } else {
                promote = false
            }
            let synth = Candidate(
                index: Candidate.abbreviationIndex - added,
                text: entry.candidate.text,
                comment: entry.candidate.comment
            )
            let insertAt = promote ? 0 : min(1 + added, result.count)
            result.insert(synth, at: insertAt)
            added += 1
        }
        return result
    }


    /// Pure-local replacement for Rime-probed `full_syllable + trailing_initial` abbreviations
    /// (e.g. `64648` -> `明天`, `5468` -> `今天`, `74366` -> `什么`, `966` -> `我们`, `34264` -> `电话`).
    /// Runs directly against `Mandarin.t9` with zero extra Rime `replaceComposition` round-trips.
    func mergingLocalAbbreviationCandidates(
        into candidates: [Candidate],
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil
    ) -> [Candidate] {
        guard !candidates.isEmpty,
              lockedSegments.isEmpty,
              unlockedInput.last != "'",
              !unlockedInput.contains("'"),
              (3...8).contains(unlockedInput.count),
              candidates.first?.isT9Sentence != true,
              let model = T9SentenceDecoder.shared else { return candidates }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let context = model.context(from: precedingContext)
        return model.mergingLocalTrailingInitials(
            digits: unlockedInput,
            into: candidates,
            context: context,
            personalWordBonus: { freqSnap?.wordBonus(for: $0) ?? 0 }
        )
    }

    /// Merges high-frequency 2-, 3-, and 4-key pure-initial abbreviations (e.g. `72` -> `收到`,
    /// `97` -> `微信`, `64` -> `你好`, `976` -> `为什么`, `2497` -> `不好意思`, `7755` -> `生日快乐`).
    /// Never displaces a valid full-syllable primary candidate unless no full syllable matches;
    /// frequent user selections are naturally promoted via `T9PersonalFrequencyStore`.
    func mergingShortInitialCandidates(
        into candidates: [Candidate],
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil
    ) -> [Candidate] {
        guard lockedSegments.isEmpty,
              !unlockedInput.contains("'"),
              (2...4).contains(unlockedInput.count),
              unlockedInput.allSatisfy({ ("2"..."9").contains($0) }),
              let model = T9SentenceDecoder.shared else { return candidates }
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        let context = model.context(from: precedingContext)
        return model.mergingShortInitials(
            digits: unlockedInput,
            into: candidates,
            context: context,
            personalWordBonus: { freqSnap?.wordBonus(for: $0) ?? 0 }
        )
    }

    /// Lightweight T9 key-error tolerance covering adjacent-key mistaps (邻键误触),
    /// single extra digit (多按一位), and single missing digit (少按一位).
    /// Runs 100% locally against `Mandarin.t9` with zero extra Rime round-trips,
    /// and bails out immediately when exact digits already produce a valid common match.
    func mergingTypoCorrectionCandidates(
        into candidates: [Candidate],
        strength: CorrectionStrength = .standard,
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        preserveAbbreviation: Bool = false,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        guard !isCancelled(),
              strength != .off,
              unlockedInput.last != "'",
              !unlockedInput.contains("'"),
              (4...18).contains(unlockedInput.count),
              unlockedInput.allSatisfy({ ("2"..."9").contains($0) }),
              lockedSegments.count <= 16,
              let model = T9SentenceDecoder.shared else { return candidates }
        let context = model.context(from: precedingContext)
        if let first = candidates.first {
            if first.isT9Learned {
                return candidates
            }
            if first.isT9Abbreviation, preserveAbbreviation || first.text.count >= 3 {
                return candidates
            }
        }
        let chunks = [unlockedInput[...]]
        let exactCoversAll: Bool = {
            guard let first = candidates.first, let hint = first.comment else { return false }
            return matchingReading(hint, for: chunks) != nil
        }()
        let freqSnap = personalFreqSnapshot ?? personalFrequency?.makeDecodeSnapshot()
        return model.mergingTypoCorrections(
            locks: lockedSegments,
            digits: unlockedInput,
            touches: unlockedTouches,
            into: candidates,
            exactCoversAll: exactCoversAll,
            strength: strength,
            context: context,
            freqSnapshot: freqSnap,
            isCancelled: isCancelled
        )
    }
}

private final class T9DecodeCache: @unchecked Sendable {
    struct DecodeKey: Hashable {
        let locksKey: String
        let digits: String
        let contextKey: Int
        let nativeText: String
        let personalVersion: Int
    }

    private let lock = NSLock()
    private var order: [DecodeKey] = []
    private var entries: [DecodeKey: (paths: [T9SentenceDecoder.Path], baseline: Int)] = [:]
    private let maxEntries = 32

    // Incremental word-graph prefix cache for consecutive typing.
    private var lastLocksKey: String = ""
    private var lastDigits: String = ""
    private var lastPersonalVersion: Int = -1
    private var lastWordGraph: [[T9SentenceDecoder.WordEdge]] = []

    func lookup(_ key: DecodeKey) -> (paths: [T9SentenceDecoder.Path], baseline: Int)? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func store(_ key: DecodeKey, value: (paths: [T9SentenceDecoder.Path], baseline: Int)) {
        lock.lock()
        defer { lock.unlock() }
        if entries[key] == nil {
            order.append(key)
            if order.count > maxEntries {
                let evicted = order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
        }
        entries[key] = value
    }

    func reusableWordGraphPrefix(
        locksKey: String,
        digits: String,
        personalVersion: Int
    ) -> (sharedDigitsCount: Int, graph: [[T9SentenceDecoder.WordEdge]])? {
        lock.lock()
        defer { lock.unlock() }
        guard locksKey == lastLocksKey, personalVersion == lastPersonalVersion,
              !lastDigits.isEmpty,
              !digits.contains("'"), !lastDigits.contains("'"),
              digits.hasPrefix(lastDigits) || lastDigits.hasPrefix(digits) else { return nil }
        let shared = min(digits.count, lastDigits.count)
        guard shared >= 4 else { return nil }
        return (shared, lastWordGraph)
    }

    func saveWordGraph(locksKey: String, digits: String, personalVersion: Int, graph: [[T9SentenceDecoder.WordEdge]]) {
        lock.lock()
        defer { lock.unlock() }
        guard !digits.contains("'") else { return }
        lastLocksKey = locksKey
        lastDigits = digits
        lastPersonalVersion = personalVersion
        lastWordGraph = graph
    }
}

private final class T9DecoderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: T9SentenceDecoder?
    private var cachedSourceKey: String?
    private var cachedIsFull: Bool = false
    private var customMandarinURL: URL?
    private var cachedGrammar: WanxiangGrammar?
    private var cachedGrammarURL: URL?

    func isUsingFullLexicon() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedIsFull
    }

    func configureExternalResources(mandarinURL: URL?, grammarURL: URL?) {
        lock.lock()
        if customMandarinURL != mandarinURL {
            customMandarinURL = mandarinURL
            cached = nil
            cachedSourceKey = nil
            cachedIsFull = false
        }
        if cachedGrammarURL != grammarURL {
            cachedGrammar?.releaseMemory()
            cachedGrammar = nil
            cachedGrammarURL = grammarURL
        }
        lock.unlock()

        if let grammarURL {
            let loaded = WanxiangGrammar(fileURL: grammarURL)
            lock.lock()
            if cachedGrammarURL == grammarURL {
                cachedGrammar = loaded
            }
            lock.unlock()
        }
    }

    func getGrammar() -> WanxiangGrammar? {
        lock.lock()
        if let g = cachedGrammar, g.isLoaded {
            lock.unlock()
            return g
        }
        let url = cachedGrammarURL
        lock.unlock()
        guard let url else { return nil }
        guard let reloaded = WanxiangGrammar(fileURL: url) else { return nil }
        lock.lock()
        if cachedGrammarURL == url {
            cachedGrammar = reloaded
            lock.unlock()
            return reloaded
        }
        let current = cachedGrammar
        lock.unlock()
        return current
    }

    func getOrLoad() -> T9SentenceDecoder? {
        lock.lock()
        let overrideURL = customMandarinURL
        lock.unlock()

        let targetURL: URL?
        let isFull: Bool
        let sourceKey: String
        if let overrideURL {
            targetURL = overrideURL
            isFull = true
            sourceKey = "custom:\(overrideURL.path)"
        } else {
            let prefs = PreferencesStore()
            let wantsFull = prefs.offlineLexiconTier == .full
            let gen = prefs.lexiconPackGeneration
            let fullURL = wantsFull ? OfflineLexiconPackLayout.installedMandarinFullURL() : nil
            if let fullURL {
                targetURL = fullURL
                isFull = true
            } else {
                targetURL = Bundle.logicResources.url(forResource: "Mandarin", withExtension: "t9")
                isFull = false
            }
            guard let url = targetURL else { return nil }
            sourceKey = "\(isFull ? "full" : "lite"):g\(gen):\(url.path)"
        }
        guard let url = targetURL else { return nil }

        lock.lock()
        if let cached, cachedSourceKey == sourceKey {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let decoded = T9SentenceDecoder(data) else {
            // Fall back to bundled lite Mandarin.t9 if the downloaded full file is unreadable.
            if isFull,
               let fallbackURL = Bundle.logicResources.url(forResource: "Mandarin", withExtension: "t9"),
               let fallbackData = try? Data(contentsOf: fallbackURL, options: .alwaysMapped),
               let fallbackDecoded = T9SentenceDecoder(fallbackData) {
                lock.lock()
                defer { lock.unlock() }
                cached = fallbackDecoded
                cachedSourceKey = "lite:fallback:\(fallbackURL.path)"
                cachedIsFull = false
                return fallbackDecoded
            }
            return nil
        }

        lock.lock()
        defer { lock.unlock() }
        cached = decoded
        cachedSourceKey = sourceKey
        cachedIsFull = isFull
        return decoded
    }

    func release() {
        lock.lock()
        cached = nil
        cachedSourceKey = nil
        cachedIsFull = false
        cachedGrammar?.releaseMemory()
        cachedGrammar = nil
        lock.unlock()
    }
}

internal struct T9SentenceDecoder {
    private static let sharedBox = T9DecoderBox()
    static var shared: Self? { sharedBox.getOrLoad() }
    static var wanxiangGrammar: WanxiangGrammar? { sharedBox.getGrammar() }
    static var isUsingFullLexicon: Bool { sharedBox.isUsingFullLexicon() }
    static func configureExternalResources(mandarinURL: URL?, grammarURL: URL?) {
        sharedBox.configureExternalResources(mandarinURL: mandarinURL, grammarURL: grammarURL)
    }
    static func releaseMemory() {
        sharedBox.release()
        T9StandaloneResources.releaseMemory()
    }

    struct Letter {
        let id: Int
        let char: Character
        let pinyin: String
        let prior: Int
        var isRareReading: Bool = false
    }

    struct ShortInitialEntry {
        let text: String
        let reading: String
        let priority: Int
    }

    private final class AbbreviationIndexBox: @unchecked Sendable {
        private let lock = NSLock()
        private var built = false
        private var shortInitialWords = [String: [ShortInitialEntry]]()
        private var trailingInitialIndex = [String: [ShortInitialEntry]]()

        func getOrBuild(_ builder: () -> ([String: [ShortInitialEntry]], [String: [ShortInitialEntry]])) -> (
            short: [String: [ShortInitialEntry]],
            trailing: [String: [ShortInitialEntry]]
        ) {
            lock.lock()
            if built {
                let result = (shortInitialWords, trailingInitialIndex)
                lock.unlock()
                return result
            }
            lock.unlock()
            let (s, t) = builder()
            lock.lock()
            if !built {
                shortInitialWords = s
                trailingInitialIndex = t
                built = true
            }
            let result = (shortInitialWords, trailingInitialIndex)
            lock.unlock()
            return result
        }
    }

    internal let data: Data
    private let tuning = T9DecoderTuning.default
    private let cache = T9DecodeCache()
    private let abbrevIndexBox = AbbreviationIndexBox()
    private let isWeightedPhrases: Bool
    private let phraseStartU64: Int
    private let phraseCount: Int
    private let latticeStartU64: Int
    internal let latticeCount: Int
    private let wordBigramStartU64: Int
    private let wordBigramCount: Int
    private let abbrevStartU64: Int
    private let abbrevCount: Int
    private let offsets: [Int]
    private let records: Int
    internal var byIDAndDigits = [Int: [String: Letter]]()
    internal var byChar = [Character: Letter]()
    internal var byID = [Int: Letter]()
    internal var byDigits = [String: [Letter]]()
    internal var byPinyin = [String: [Letter]]()
    internal var byInitialDigit = [Character: [Letter]]()

    // Scripts/build_t9.py writes little-endian records (T9C5 exact-abbrev+word-bigram, T9C4 word-bigram, T9C3 word-lattice, T9C2 weighted phrases, or legacy T9C1).
    fileprivate init?(_ data: Data) {
        let isV5 = data.count >= 32 && data.prefix(4).elementsEqual("T9C5".utf8)
        let isV4 = data.count >= 24 && data.prefix(4).elementsEqual("T9C4".utf8)
        let isV3 = data.count >= 24 && data.prefix(4).elementsEqual("T9C3".utf8)
        let isV2 = data.count >= 16 && data.prefix(4).elementsEqual("T9C2".utf8)
        let isV1 = data.count >= 16 && data.prefix(4).elementsEqual("T9C1".utf8)
        guard isV5 || isV4 || isV3 || isV2 || isV1 else { return nil }
        isWeightedPhrases = isV5 || isV4 || isV3 || isV2
        let hasExtendedHeader = isV5 || isV4 || isV3
        let headerBytes = isV5 ? 32 : (hasExtendedHeader ? 24 : 16)
        let header = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self).prefix(headerBytes / 4)) }
        phraseStartU64 = headerBytes / 8
        phraseCount = Int(header[1])
        let recordCount = Int(header[2])
        let textLen = Int(header[3])
        let latticeEntries = hasExtendedHeader ? Int(header[4]) : 0
        let bigramEntries = (isV5 || isV4) ? Int(header[5]) : 0
        let abbrevEntries = isV5 ? Int(header[6]) : 0
        let start = headerBytes + 8 * phraseCount
        let end = start + 4097 * 4
        let alphabet = end + recordCount * 4
        let textEnd = alphabet + textLen
        let paddedTextEnd = hasExtendedHeader ? ((textEnd + 7) & ~7) : textEnd
        let expectedSize = paddedTextEnd + latticeEntries * 16 + bigramEntries * 8 + abbrevEntries * 16
        guard expectedSize == data.count else { return nil }
        let bounds = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: UInt32.self)[(start / 4)..<(end / 4)].map(Int.init)
        }
        guard bounds.last == recordCount else { return nil }
        for idx in 1..<bounds.count where bounds[idx] < bounds[idx - 1] {
            return nil
        }
        self.data = data
        self.latticeStartU64 = paddedTextEnd / 8
        self.latticeCount = latticeEntries
        self.wordBigramStartU64 = self.latticeStartU64 + latticeEntries * 2
        self.wordBigramCount = bigramEntries
        self.abbrevStartU64 = self.wordBigramStartU64 + bigramEntries
        self.abbrevCount = abbrevEntries
        offsets = bounds
        records = end / 4

        byChar.reserveCapacity(4096)
        byID.reserveCapacity(4096)
        byIDAndDigits.reserveCapacity(4096)
        byDigits.reserveCapacity(260)
        byPinyin.reserveCapacity(440)
        byInitialDigit.reserveCapacity(8)

        let asciiDigitMap: [Character?] = [
            "2","2","2", "3","3","3", "4","4","4", "5","5","5", "6","6","6",
            "7","7","7","7", "8","8","8", "9","9","9","9"
        ]
        var pinyinToDigitsCache = [String: String]()
        pinyinToDigitsCache.reserveCapacity(440)

        for line in String(decoding: data[alphabet..<textEnd], as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 4, let id = Int(fields[0]), (3..<4096).contains(id),
                  let char = fields[1].first, let prior = Int(fields[3]) else { return nil }
            let pinyin = String(fields[2])
            let letter = Letter(id: id, char: char, pinyin: pinyin, prior: prior)
            if prior > (byChar[char]?.prior ?? Int.min) {
                byChar[char] = letter
                byID[id] = letter
            }
            let d: String
            if let cached = pinyinToDigitsCache[pinyin] {
                d = cached
            } else {
                let computed = T9PinyinSession.digits(for: pinyin)
                pinyinToDigitsCache[pinyin] = computed
                d = computed
            }
            if let existing = byIDAndDigits[id]?[d] {
                if prior > existing.prior {
                    byIDAndDigits[id, default: [:]][d] = letter
                }
            } else {
                byIDAndDigits[id, default: [:]][d] = letter
            }
            byDigits[d, default: []].append(letter)
            byPinyin[pinyin, default: []].append(letter)
            if let firstByte = pinyin.utf8.first, firstByte >= 97, firstByte <= 122,
               let digit = asciiDigitMap[Int(firstByte - 97)] {
                byInitialDigit[digit, default: []].append(letter)
            }
        }
        for key in byDigits.keys {
            byDigits[key] = byDigits[key]?.map { letter in
                var copy = letter
                if let primary = byChar[letter.char], letter.prior <= primary.prior - 10 {
                    copy.isRareReading = true
                }
                return copy
            }.sorted { $0.prior > $1.prior }
        }
        for key in byPinyin.keys {
            byPinyin[key] = byPinyin[key]?.map { letter in
                var copy = letter
                if let primary = byChar[letter.char], letter.prior <= primary.prior - 10 {
                    copy.isRareReading = true
                }
                return copy
            }.sorted { $0.prior > $1.prior }
        }
        for key in byInitialDigit.keys {
            byInitialDigit[key] = byInitialDigit[key]?.map { letter in
                var copy = letter
                if let primary = byChar[letter.char], letter.prior <= primary.prior - 10 {
                    copy.isRareReading = true
                }
                return copy
            }.sorted { $0.prior > $1.prior }
            if let list = byInitialDigit[key], list.count > 36 {
                byInitialDigit[key] = Array(list.prefix(36))
            }
        }
    }

    private func abbreviationIndexes() -> (
        short: [String: [ShortInitialEntry]],
        trailing: [String: [ShortInitialEntry]]
    ) {
        abbrevIndexBox.getOrBuild {
            self.buildCompactAbbreviationIndexes()
        }
    }

    private func buildCompactAbbreviationIndexes() -> (
        [String: [ShortInitialEntry]],
        [String: [ShortInitialEntry]]
    ) {
        var shortInitialWords = [String: [ShortInitialEntry]]()
        var trailingInitialIndex = [String: [ShortInitialEntry]]()
        // 1. Seed curated everyday 2-3 key pure-initial phrases with highest priority so chat
        //    staples are always ranked intuitively (e.g. 64->你好, 72->收到, 97->微信, 63->没事).
        let curatedShort: [(text: String, reading: String, priority: Int)] = [
            ("你好", "n h", 130), ("收到", "s d", 130), ("微信", "w x", 130), ("没事", "m s", 128),
            ("好的", "h d", 130), ("可以", "k y", 130), ("谢谢", "x x", 130), ("没有", "m y", 128),
            ("知道", "z d", 128), ("明天", "m t", 126), ("今天", "j t", 126), ("什么", "s m", 128),
            ("怎么", "z m", 126), ("我们", "w m", 128), ("一起", "y q", 125), ("回家", "h j", 124),
            ("吃饭", "c f", 124), ("上班", "s b", 124), ("下班", "x b", 124), ("在吗", "z m", 124),
            ("晚安", "w a", 125), ("早安", "z a", 124), ("电话", "d h", 124), ("手机", "s j", 122),
            ("现在", "x z", 122), ("时间", "s j", 121), ("问题", "w t", 122), ("喜欢", "x h", 122),
            ("开心", "k x", 122), ("加油", "j y", 122), ("哈哈", "h h", 125), ("拜拜", "b b", 125),
            ("不行", "b x", 122), ("不用", "b y", 122), ("不是", "b s", 123), ("不能", "b n", 122),
            ("不要", "b y", 123), ("已经", "y j", 122), ("刚才", "g c", 121), ("马上", "m s", 124),
            ("等会", "d h", 120), ("东西", "d x", 121), ("地方", "d f", 120), ("朋友", "p y", 121),
            ("工作", "g z", 121), ("公司", "g s", 120), ("周末", "z m", 121), ("晚上", "w s", 122),
            ("早上", "z s", 121), ("中午", "z w", 121), ("下午", "x w", 121), ("昨天", "z t", 121),
            ("快递", "k d", 122), ("外卖", "w m", 123), ("奶茶", "n c", 122), ("咖啡", "k f", 122),
            ("电影", "d y", 121), ("睡觉", "s j", 123), ("起床", "q c", 121), ("天气", "t q", 121),
            ("为什么", "w s m", 130), ("没关系", "m g x", 130), ("不客气", "b k q", 130),
            ("怎么办", "z m b", 130), ("什么事", "s m s", 128), ("差不多", "c b d", 128),
            ("对不起", "d b q", 130), ("没问题", "m w t", 130), ("不知道", "b z d", 130),
            ("有没有", "y m y", 128), ("要不要", "y b y", 128), ("行不行", "x b x", 126),
            ("好不好", "h b h", 126), ("在哪里", "z n l", 128), ("怎么样", "z m y", 128),
            ("太好了", "t h l", 128), ("等一下", "d y x", 128), ("打电话", "d d h", 126),
            ("发微信", "f w x", 126), ("看一下", "k y x", 126), ("帮我拿", "b w n", 122),
            ("支付宝", "z f b", 126), ("朋友圈", "p y q", 126), ("小程序", "x c x", 124),
            ("可以吗", "k y m", 128), ("在干嘛", "z g m", 128), ("好久不", "h j b", 118),
        ]
        var shortSeen = [String: Set<String>]()
        for item in curatedShort {
            let initDigits = T9PinyinSession.digits(for: item.reading)
            guard (2...3).contains(initDigits.count) else { continue }
            if shortSeen[initDigits, default: []].insert(item.text).inserted {
                shortInitialWords[initDigits, default: []].append(
                    ShortInitialEntry(text: item.text, reading: item.reading, priority: item.priority)
                )
            }
        }

        // 2. Mine high-frequency 2..3 char words from T9C3/T9C4 word-lattice for both
        //    2-3 key pure-initial abbreviations AND local `full_syllable + trailing_initial` abbreviations.
        guard latticeCount > 0 else { return (shortInitialWords, trailingInitialIndex) }
        var trailingSeen = [String: Set<String>]()
        data.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt64.self)
            for idx in 0..<latticeCount {
                let payload = words[latticeStartU64 + idx * 2 + 1]
                let tier = Int(payload & 0xFF)
                let charCount = Int((payload >> 8) & 0xFF)
                guard (2...3).contains(charCount), tier >= 7 else { continue }
                let key = payload >> 16
                var chars: [Letter] = []
                chars.reserveCapacity(charCount)
                var ok = true
                for pos in stride(from: charCount - 1, through: 0, by: -1) {
                    let cid = Int((key >> (pos * 12)) & 0xFFF)
                    guard let letter = byID[cid] else { ok = false; break }
                    chars.append(letter)
                }
                guard ok else { continue }
                let text = String(chars.map(\.char))
                let initials = chars.compactMap { $0.pinyin.first.map(String.init) }
                guard initials.count == charCount else { continue }

                // 2-3 key pure-initial entry (high tier >= 8 so index stays compact & clean)
                if tier >= 8 {
                    let initDigits = T9PinyinSession.digits(for: initials.joined())
                    if (2...3).contains(initDigits.count),
                       shortSeen[initDigits, default: []].insert(text).inserted {
                        shortInitialWords[initDigits, default: []].append(
                            ShortInitialEntry(text: text, reading: initials.joined(separator: " "), priority: tier * 8)
                        )
                    }
                }

                // Local `full_syllable(s) + trailing_initial` entry (e.g. "ming t" -> "明天", "jin t" -> "今天")
                if charCount == 2, tier >= 7 {
                    let firstDigits = T9PinyinSession.digits(for: chars[0].pinyin)
                    let lastInitDigit = T9PinyinSession.digits(for: initials[1])
                    let abbrevDigits = firstDigits + lastInitDigit
                    if (3...7).contains(abbrevDigits.count),
                       trailingSeen[abbrevDigits, default: []].insert(text).inserted {
                        trailingInitialIndex[abbrevDigits, default: []].append(
                            ShortInitialEntry(
                                text: text,
                                reading: "\(chars[0].pinyin) \(initials[1])",
                                priority: tier * 10
                            )
                        )
                    }
                } else if charCount == 3, tier >= 8 {
                    let prefixDigits = T9PinyinSession.digits(for: chars[0].pinyin + chars[1].pinyin)
                    let lastInitDigit = T9PinyinSession.digits(for: initials[2])
                    let abbrevDigits = prefixDigits + lastInitDigit
                    if (4...8).contains(abbrevDigits.count),
                       trailingSeen[abbrevDigits, default: []].insert(text).inserted {
                        trailingInitialIndex[abbrevDigits, default: []].append(
                            ShortInitialEntry(
                                text: text,
                                reading: "\(chars[0].pinyin) \(chars[1].pinyin) \(initials[2])",
                                priority: tier * 10
                            )
                        )
                    }
                }
            }
        }
        for k in shortInitialWords.keys {
            shortInitialWords[k]?.sort { $0.priority > $1.priority }
            if let list = shortInitialWords[k], list.count > 6 {
                shortInitialWords[k] = Array(list.prefix(6))
            }
        }
        for k in trailingInitialIndex.keys {
            trailingInitialIndex[k]?.sort { $0.priority > $1.priority }
            if let list = trailingInitialIndex[k], list.count > 6 {
                trailingInitialIndex[k] = Array(list.prefix(6))
            }
        }
        return (shortInitialWords, trailingInitialIndex)
    }

    // Deterministic 58-bit word-pair hash matching Scripts/build_t9.py.
    private static func splitmix64(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    private static func hashWordPair58(_ prevKey: UInt64, _ nextKey: UInt64) -> UInt64 {
        let h = splitmix64(prevKey ^ splitmix64(nextKey ^ 0x517CC1B727220A95))
        return (h >> 6) & ((UInt64(1) << 58) - 1)
    }

    internal static func packWordKey(_ letters: [Letter]) -> UInt64 {
        guard (2...4).contains(letters.count) else { return 0 }
        var key: UInt64 = 0
        for letter in letters {
            key = (key << 12) | UInt64(letter.id)
        }
        return key
    }

    private static func packWordKey(_ letters: ArraySlice<Letter>) -> UInt64 {
        guard (2...4).contains(letters.count) else { return 0 }
        var key: UInt64 = 0
        for letter in letters {
            key = (key << 12) | UInt64(letter.id)
        }
        return key
    }

    /// Binary-searches the mmap'd T9C4 word-bigram table for (prevWordKey, nextWordKey).
    private func wordBigramBonus(
        _ prevWordKey: UInt64,
        _ nextWordKey: UInt64,
        in words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        guard wordBigramCount > 0, prevWordKey != 0, nextWordKey != 0, tuning.wordBigramScale > 0 else { return 0 }
        let targetHash = Self.hashWordPair58(prevWordKey, nextWordKey)
        var low = 0, high = wordBigramCount
        while low < high {
            let mid = (low + high) / 2
            if (words[wordBigramStartU64 + mid] >> 6) < targetHash {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low < wordBigramCount {
            let entry = words[wordBigramStartU64 + low]
            if (entry >> 6) == targetHash {
                let rawBonus = Int(entry & 0x3F)
                return (rawBonus * tuning.wordBigramScale) / 16
            }
        }
        return 0
    }

    /// Resolves a trailing 2..4 char known word key from `letters` (fallback when previous step was char-level).
    private func trailingWordKey(in letters: [Letter], words: UnsafeBufferPointer<UInt64>) -> UInt64 {
        let count = letters.count
        guard count >= 2 else { return 0 }
        for len in stride(from: min(4, count), through: 2, by: -1) {
            let key = Self.packWordKey(letters[(count - len)..<count])
            if phraseTier(key, in: words) >= 5 {
                return key
            }
        }
        return 0
    }

    /// Looks up the quantized log-frequency tier (1...15) for a 2–5 character phrase key, or 0 if absent.
    private func phraseTier(_ key: UInt64, in words: UnsafeBufferPointer<UInt64>) -> Int {
        var low = phraseStartU64, high = phraseStartU64 + phraseCount
        if isWeightedPhrases {
            while low < high {
                let mid = (low + high) / 2
                if (words[mid] >> 4) < key { low = mid + 1 } else { high = mid }
            }
            if low < phraseStartU64 + phraseCount, (words[low] >> 4) == key {
                return Int(words[low] & 0xF)
            }
            return 0
        }
        while low < high {
            let mid = (low + high) / 2
            if words[mid] < key { low = mid + 1 } else { high = mid }
        }
        return (low < phraseStartU64 + phraseCount && words[low] == key) ? 6 : 0
    }

    struct WordEdge {
        let end: Int
        let letters: [Letter]
        let tier: Int
        let wordKey: UInt64
    }

    /// Binary-searches the mmap'd T9C5 exact-pinyin pure-initial abbreviation table (2..4 keys).
    internal func lookupExactAbbrevs(digits: String) -> [ShortInitialEntry] {
        guard abbrevCount > 0, (2...4).contains(digits.count),
              let digitKey = Self.encodeDigitKey(digits[...], minLen: 2) else {
            return abbreviationIndexes().short[digits] ?? []
        }
        let digitChars = Array(digits)
        return data.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt64.self)
            var low = 0, high = abbrevCount
            while low < high {
                let mid = (low + high) / 2
                if words[abbrevStartU64 + mid * 2] < digitKey {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            var results: [ShortInitialEntry] = []
            var idx = low
            while idx < abbrevCount && results.count < 6 {
                let base = abbrevStartU64 + idx * 2
                guard words[base] == digitKey else { break }
                let payload = words[base + 1]
                let priority = Int(payload & 0xFF)
                let charCount = Int((payload >> 8) & 0xFF)
                if charCount == digitChars.count {
                    var key = payload >> 16
                    var ids = Array(repeating: 0, count: charCount)
                    for pos in stride(from: charCount - 1, through: 0, by: -1) {
                        ids[pos] = Int(key & 0xFFF)
                        key >>= 12
                    }
                    var chars = ""
                    var initials: [String] = []
                    var ok = true
                    for pos in 0..<charCount {
                        let cid = ids[pos]
                        guard let primary = byID[cid] else { ok = false; break }
                        chars.append(primary.char)
                        let targetDigit = digitChars[pos]
                        // Pick the character reading whose initial letter maps to targetDigit (polyphone-exact).
                        var chosenInitial: String?
                        if let readingMap = byIDAndDigits[cid] {
                            var bestPrior = Int.min
                            for (d, letter) in readingMap {
                                if d.first == targetDigit, let firstChar = letter.pinyin.first, letter.prior > bestPrior {
                                    bestPrior = letter.prior
                                    chosenInitial = String(firstChar)
                                }
                            }
                        }
                        if let initStr = chosenInitial ?? primary.pinyin.first.map(String.init) {
                            initials.append(initStr)
                        } else {
                            ok = false
                            break
                        }
                    }
                    if ok {
                        results.append(ShortInitialEntry(
                            text: chars,
                            reading: initials.joined(separator: " "),
                            priority: priority
                        ))
                    }
                }
                idx += 1
            }
            return results
        }
    }

    internal static func encodeDigitKey(_ slice: Substring, minLen: Int = 3) -> UInt64? {
        let count = slice.utf8.count
        guard (minLen...19).contains(count) else { return nil }
        var packed: UInt64 = 0
        for byte in slice.utf8 {
            guard byte >= 50 && byte <= 57 else { return nil } // '2'...'9'
            packed = (packed << 3) | UInt64(byte - 50)
        }
        return (UInt64(count) << 57) | packed
    }

    /// Resolves exact per-character `Letter` readings for `ids` so their concatenated T9 digits
    /// match `targetDigits` byte-for-byte (critical for polyphones like 这=zhe/zhei, 了=le/liao).
    private func matchLetters(ids: [Int], targetDigits: Substring) -> [Letter]? {
        var resolved: [Letter] = []
        resolved.reserveCapacity(ids.count)
        func dfs(_ idx: Int, _ remaining: Substring) -> Bool {
            if idx == ids.count { return remaining.isEmpty }
            guard let readingMap = byIDAndDigits[ids[idx]] else { return false }
            let remainingChars = ids.count - idx - 1
            for (d, letter) in readingMap {
                guard !d.isEmpty, remaining.count - d.count >= remainingChars,
                      remaining.hasPrefix(d) else { continue }
                resolved.append(letter)
                if dfs(idx + 1, remaining.dropFirst(d.count)) {
                    return true
                }
                resolved.removeLast()
            }
            return false
        }
        return dfs(0, targetDigits) ? resolved : nil
    }

    /// Binary-searches the mmap'd T9C3 word-lattice index for multi-character words matching `digitKey`.
    internal func lookupWordLattice(
        _ digitKey: UInt64,
        digitsSlice: Substring,
        in words: UnsafeBufferPointer<UInt64>,
        limit: Int = 6
    ) -> [(letters: [Letter], tier: Int)] {
        guard latticeCount > 0 else { return [] }
        var low = 0, high = latticeCount
        while low < high {
            let mid = (low + high) / 2
            if words[latticeStartU64 + mid * 2] < digitKey {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var results: [(letters: [Letter], tier: Int)] = []
        var idx = low
        while idx < latticeCount && results.count < limit {
            let base = latticeStartU64 + idx * 2
            guard words[base] == digitKey else { break }
            let payload = words[base + 1]
            let tier = Int(payload & 0xFF)
            let charCount = Int((payload >> 8) & 0xFF)
            if (2...4).contains(charCount) {
                var key = payload >> 16
                var ids = Array(repeating: 0, count: charCount)
                for pos in stride(from: charCount - 1, through: 0, by: -1) {
                    ids[pos] = Int(key & 0xFFF)
                    key >>= 12
                }
                if let letters = matchLetters(ids: ids, targetDigits: digitsSlice) {
                    results.append((letters, tier))
                }
            }
            idx += 1
        }
        return results
    }

    internal func buildWordEdges(
        locks: [T9LockedSegment],
        digits: String,
        charGraph: [[Edge]],
        words: UnsafeBufferPointer<UInt64>,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil
    ) -> [[WordEdge]] {
        let totalNodes = charGraph.count
        var wordGraph = Array(repeating: [WordEdge](), count: totalNodes)
        let hasPersonalWords = freqSnapshot?.hasLearnedWordEdges == true
        guard latticeCount > 0 || hasPersonalWords else { return wordGraph }

        let locksKey = locks.map(\.pinyin).joined(separator: "'")
        let personalVersion = freqSnapshot?.version ?? 0
        let reusable = cache.reusableWordGraphPrefix(
            locksKey: locksKey,
            digits: digits,
            personalVersion: personalVersion
        )

        var node = locks.count
        for chunk in digits.split(separator: "'") {
            let indices = Array(chunk.indices)
            let chunkLen = indices.count
            let reusableShared = reusable?.sharedDigitsCount ?? 0
            let reusableEndNode = node + reusableShared
            for localStart in 0..<chunkLen {
                let maxSpan = min(19, chunkLen - localStart)
                guard maxSpan >= 3 else { continue }
                var startSpan = 3
                if let cached = reusable, localStart < reusableShared,
                   node + localStart < cached.graph.count {
                    // Reuse all edges strictly contained within the unchanged prefix [0..<shared].
                    // Cached edges are stored independent of charGraph reachability so newly-completable
                    // intermediate nodes on subsequent keystrokes are never missing.
                    let copied = cached.graph[node + localStart].filter { edge in
                        edge.end <= reusableEndNode && edge.end <= totalNodes
                    }
                    wordGraph[node + localStart] = copied
                    // Only compute new spans crossing past the cached prefix (zero extra lookups on backspace).
                    startSpan = max(3, reusableShared - localStart + 1)
                    if startSpan > maxSpan { continue }
                }
                for span in startSpan...maxSpan {
                    let endNode = node + localStart + span
                    let startIdx = indices[localStart]
                    let endIdx = localStart + span < chunkLen ? indices[localStart + span] : chunk.endIndex
                    let slice = chunk[startIdx..<endIdx]
                    var seenWords = Set<String>()
                    if latticeCount > 0, let key = Self.encodeDigitKey(slice) {
                        let matches = lookupWordLattice(key, digitsSlice: slice, in: words, limit: 6)
                        for match in matches {
                            let wKey = Self.packWordKey(match.letters)
                            if hasPersonalWords {
                                seenWords.insert(String(match.letters.map(\.char)))
                            }
                            wordGraph[node + localStart].append(
                                WordEdge(end: endNode, letters: match.letters, tier: match.tier, wordKey: wKey)
                            )
                        }
                    }
                    // Dynamically inject user-learned 2..5 char words (names, slang, custom phrases)
                    // as first-class lattice hyperedges so personal vocabulary wins inside new sentences.
                    if hasPersonalWords, let learned = freqSnapshot?.learnedWordEdges(forDigits: String(slice)),
                       !learned.isEmpty {
                        for entry in learned {
                            guard !seenWords.contains(entry.text) else { continue }
                            let ids = entry.text.compactMap { byChar[$0]?.id }
                            guard ids.count == entry.text.count,
                                  let letters = matchLetters(ids: ids, targetDigits: slice) else { continue }
                            let wKey = Self.packWordKey(letters)
                            seenWords.insert(entry.text)
                            wordGraph[node + localStart].append(
                                WordEdge(end: endNode, letters: letters, tier: 11, wordKey: wKey)
                            )
                        }
                    }
                }
            }
            node += chunkLen
        }
        cache.saveWordGraph(locksKey: locksKey, digits: digits, personalVersion: personalVersion, graph: wordGraph)
        return wordGraph
    }

    func phraseTier(_ text: String) -> Int {
        guard (2...5).contains(text.count) else { return 0 }
        var key: UInt64 = 0
        for ch in text {
            guard let id = byChar[ch]?.id else { return 0 }
            key = (key << 12) | UInt64(id)
        }
        return data.withUnsafeBytes { bytes in
            phraseTier(key, in: bytes.bindMemory(to: UInt64.self))
        }
    }

    struct SentenceFinalParticleRule {
        let preferred: Character
        let accepted: Set<Character>
    }

    private static let sentenceFinalParticles: [String: SentenceFinalParticleRule] = [
        "ba": SentenceFinalParticleRule(preferred: "吧", accepted: ["吧"]),
        "ya": SentenceFinalParticleRule(preferred: "呀", accepted: ["呀"]),
        "ma": SentenceFinalParticleRule(preferred: "吗", accepted: ["吗", "嘛"]),
        "ne": SentenceFinalParticleRule(preferred: "呢", accepted: ["呢"]),
        "la": SentenceFinalParticleRule(preferred: "啦", accepted: ["啦"]),
        "a":  SentenceFinalParticleRule(preferred: "啊", accepted: ["啊"]),
        "wa": SentenceFinalParticleRule(preferred: "哇", accepted: ["哇"]),
        "o":  SentenceFinalParticleRule(preferred: "哦", accepted: ["哦", "噢", "喔"]),
        "yo": SentenceFinalParticleRule(preferred: "哟", accepted: ["哟", "唷"]),
        "lo": SentenceFinalParticleRule(preferred: "咯", accepted: ["咯", "啰"]),
    ]

    /// Returns the highest phrase tier (0 if none) of any 2..4 char word formed by `prefix + lastID`.
    private func compoundEndingTier(
        prefix: [Letter],
        lastID: Int,
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        let pCount = prefix.count
        guard pCount >= 1 else { return 0 }
        var best = 0
        let prev1 = prefix[pCount - 1].id
        let key2 = (UInt64(prev1) << 12) | UInt64(lastID)
        let tier2 = phraseTier(key2, in: words)
        if tier2 >= 6 || (tier2 >= 5 && transition(table, 0, prev1, lastID) >= 14) {
            best = max(best, tier2)
        }
        if pCount >= 2 {
            let prev2 = prefix[pCount - 2].id
            let key3 = (UInt64(prev2) << 24) | key2
            let tier3 = phraseTier(key3, in: words)
            if tier3 >= 5 {
                best = max(best, tier3 + 1)
            }
            if pCount >= 3 {
                let prev3 = prefix[pCount - 3].id
                let key4 = (UInt64(prev3) << 36) | key3
                let tier4 = phraseTier(key4, in: words)
                if tier4 >= 4 {
                    best = max(best, tier4 + 2)
                }
            }
        }
        return best
    }

    /// Checks whether any common non-particle character with reading `tailPinyin` forms
    /// a high-frequency 2..4 char word with `prefix` that is at least as strong as the
    /// modal-particle combination (e.g. 爸爸, 一把, 烤鸭, 血压, 二维码, 麻辣, 青蛙,
    /// while still allowing 去吧 > 去把 and 好吗 > 好马).
    private func hasFrequentNonParticleCompoundEnding(
        prefix: [Letter],
        tailPinyin: String,
        rule: SentenceFinalParticleRule,
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> Bool {
        guard !prefix.isEmpty, let choices = byPinyin[tailPinyin] else { return false }
        let particleTier: Int = {
            guard let pLetter = byChar[rule.preferred] else { return 0 }
            return compoundEndingTier(prefix: prefix, lastID: pLetter.id, table: table, words: words)
        }()
        for alt in choices {
            guard !rule.accepted.contains(alt.char) else { continue }
            guard alt.prior >= -70 else { continue }
            let altTier = compoundEndingTier(prefix: prefix, lastID: alt.id, table: table, words: words)
            if altTier > 0 && altTier >= particleTier {
                return true
            }
        }
        return false
    }

    /// Rewards sentence-final modal particles (ba/ya/ma/ne/la/a/wa/o/yo/lo -> 吧/呀/吗/呢/啦/啊/哇/哦/哟/咯)
    /// when the trailing syllable cannot combine with preceding characters into a stronger high-frequency word.
    private func sentenceFinalParticleBonus(
        letters: [Letter],
        contextLetters: [Letter],
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        guard letters.count >= 2, let last = letters.last,
              let rule = Self.sentenceFinalParticles[last.pinyin],
              last.char == rule.preferred else { return 0 }
        let prefix = Array((contextLetters + letters.dropLast()).suffix(3))
        guard !prefix.isEmpty else { return 0 }
        if hasFrequentNonParticleCompoundEnding(
            prefix: prefix,
            tailPinyin: last.pinyin,
            rule: rule,
            table: table,
            words: words
        ) {
            return 0
        }
        return 22
    }

    /// Resolves `CompositionState` trailing syllable for 26-key / double-pinyin modes:
    /// when the sentence ends with a modal-particle syllable (ba/ya/ma/...) and cannot form
    /// a high-frequency word with preceding characters, prefers the modal particle as the final char.
    func preferringSentenceFinalParticle(
        in state: CompositionState,
        precedingContext: String = ""
    ) -> CompositionState {
        guard state.committedText == nil,
              let first = state.candidates.first,
              first.text.count >= 2,
              first.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              !first.isMixedEnglish, !first.isURLCandidate, !first.isContactLexicon, !first.isSentenceFinalParticle,
              let lastChar = first.text.last else { return state }

        let tailPinyin: String? = {
            if let comment = first.comment {
                let parts = comment.split(separator: " ")
                if parts.count == first.text.count, let last = parts.last {
                    return last.lowercased()
                }
            }
            let preeditParts = state.preedit.split(separator: " ")
            if preeditParts.count == first.text.count, let last = preeditParts.last {
                return last.lowercased()
            }
            return nil
        }()
        guard let tailPinyin,
              let rule = Self.sentenceFinalParticles[tailPinyin],
              !rule.accepted.contains(lastChar) else { return state }

        let ctx = context(from: precedingContext)
        let prefixLetters = first.text.dropLast().compactMap { byChar[$0] }
        guard prefixLetters.count == first.text.count - 1 else { return state }
        let combinedPrefix = Array((ctx.letters + prefixLetters).suffix(3))
        guard !combinedPrefix.isEmpty else { return state }

        let hasFrequentCompound = data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            let particleTier: Int = {
                guard let pLetter = byChar[rule.preferred] else { return 0 }
                return compoundEndingTier(prefix: combinedPrefix, lastID: pLetter.id, table: table, words: words)
            }()
            if let currentLast = byChar[lastChar] {
                let currentTier = compoundEndingTier(prefix: combinedPrefix, lastID: currentLast.id, table: table, words: words)
                if currentTier > 0 && currentTier >= particleTier {
                    return true
                }
            }
            return hasFrequentNonParticleCompoundEnding(
                prefix: combinedPrefix,
                tailPinyin: tailPinyin,
                rule: rule,
                table: table,
                words: words
            )
        }
        guard !hasFrequentCompound else { return state }

        let expectedText = String(first.text.dropLast()) + String(rule.preferred)
        var items = state.candidates
        if let existingIdx = items.firstIndex(where: { $0.text == expectedText }) {
            guard existingIdx > 0 else { return state }
            let promoted = items.remove(at: existingIdx)
            items.insert(promoted, at: 0)
        } else {
            let synth = Candidate(
                index: Candidate.sentenceFinalParticleIndex,
                text: expectedText,
                comment: first.comment
            )
            items.insert(synth, at: 0)
        }
        return CompositionState(
            preedit: state.preedit,
            committedText: state.committedText,
            candidates: items,
            hasMoreCandidates: state.hasMoreCandidates
        )
    }

    private func knownPhrase(_ letters: ArraySlice<Letter>) -> Bool {
        guard (3...5).contains(letters.count) else { return false }
        let key = letters.reduce(UInt64(0)) { ($0 << 12) | UInt64($1.id) }
        return data.withUnsafeBytes { bytes in
            phraseTier(key, in: bytes.bindMemory(to: UInt64.self)) >= 4
        }
    }

    struct Context {
        let older: Int
        let last: Int
        let letters: [Letter]

        static let sentenceStart = Context(older: 0, last: 1, letters: [])
        var hasPrecedingText: Bool { last != 1 }
    }

    func context(from precedingContext: String) -> Context {
        guard !precedingContext.isEmpty else { return .sentenceStart }
        var trailing: [Character] = []
        for ch in precedingContext.reversed() {
            guard ch.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { break }
            trailing.append(ch)
            if trailing.count == 4 { break }
        }
        guard !trailing.isEmpty else { return .sentenceStart }
        var mappedReversed: [Letter] = []
        for ch in trailing {
            guard let letter = byChar[ch] else { break }
            mappedReversed.append(letter)
        }
        guard !mappedReversed.isEmpty else { return .sentenceStart }
        let letters = Array(mappedReversed.reversed())
        let last = letters[letters.count - 1].id
        let older = letters.count >= 2 ? letters[letters.count - 2].id : 0
        return Context(older: older, last: last, letters: letters)
    }

    /// Word-lattice bonus when the newly appended character completes a known 3–5 char dictionary word.
    /// 2-char compounds are already handled by bigram PMI (`compoundBoost`); limiting lattice bonus
    /// to 3–5 char words avoids false boosts on cross-boundary 2-char pairs (e.g. `你很` in `难你很可爱`).
    private func phraseLatticeBonus(
        context: [Letter],
        prefix: [Letter],
        nextID: Int,
        words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        let total = context.count + prefix.count
        guard total >= 2 else { return 0 }
        func idFromEnd(_ offset: Int) -> Int {
            if offset <= prefix.count {
                return prefix[prefix.count - offset].id
            }
            return context[context.count - (offset - prefix.count)].id
        }
        var best = 0
        let key2 = (UInt64(idFromEnd(1)) << 12) | UInt64(nextID)

        // 3-char word bonus (high-frequency 3-char words only)
        let key3 = (UInt64(idFromEnd(2)) << 24) | key2
        let tier3 = phraseTier(key3, in: words)
        if tier3 >= 6 {
            best = max(best, tier3 - 3)
        }

        // 4-char word bonus
        if total >= 3 {
            let key4 = (UInt64(idFromEnd(3)) << 36) | key3
            let tier4 = phraseTier(key4, in: words)
            if tier4 >= 4 {
                best = max(best, tier4)
            }

            // 5-char word bonus
            if total >= 4 {
                let key5 = (UInt64(idFromEnd(4)) << 48) | key4
                let tier5 = phraseTier(key5, in: words)
                if tier5 >= 3 {
                    best = max(best, tier5 + 1)
                }
            }
        }
        return best
    }

    // An edge consumes a complete syllable (or a penalized 1-digit initial in mixed-abbrev mode).
    // No edge crosses a manual split.
    internal struct Edge {
        let end: Int
        let choices: [Letter]
        let penalty: Int
        let isInitial: Bool
    }

    internal func edges(locks: [T9LockedSegment], digits: String, allowInitials: Bool = false, exactPinyin: Bool = false) -> [[Edge]] {
        var graph = [[Edge]]()
        for lock in locks {
            guard let choices = byPinyin[lock.pinyin] else { return [] }
            graph.append([Edge(end: graph.count + 1, choices: choices, penalty: 0, isInitial: false)])
        }
        for chunk in digits.split(separator: "'") {
            for i in chunk.indices {
                var edges = [Edge]()
                let tail = chunk[i...]
                for length in 1...min(6, tail.count) {
                    let key = String(tail.prefix(length))
                    if let choices = exactPinyin ? byPinyin[key] : byDigits[key] {
                        edges.append(Edge(end: graph.count + length, choices: choices, penalty: 0, isInitial: false))
                    }
                }
                if allowInitials, let digit = tail.first, let initials = byInitialDigit[digit] {
                    edges.append(Edge(end: graph.count + 1, choices: initials, penalty: tuning.initialPenalty, isInitial: true))
                }
                graph.append(edges)
            }
        }
        // Avoid scoring paths whose remaining keys cannot form valid syllables.
        for i in graph.indices.reversed() {
            graph[i] = graph[i].filter { $0.end == graph.count || !graph[$0.end].isEmpty }
        }
        return graph
    }

    // All scores use eighths of a log unit. A bucket contains (older character,
    // next character, signed adjustment) sorted by the first two fields.
    private func transition(_ table: UnsafeBufferPointer<UInt32>, _ older: Int, _ prev: Int, _ next: Int) -> Int {
        let key = UInt32(older << 12 | next)
        var low = records + offsets[prev]
        let end = records + offsets[prev + 1]
        var high = end
        while low < high {
            let mid = (low + high) / 2
            if table[mid] >> 8 < key { low = mid + 1 } else { high = mid }
        }
        if low < end && table[low] >> 8 == key {
            return Int(Int8(truncatingIfNeeded: table[low]))
        }
        return older != 0 ? 0 : (next == 2 ? -26 : -7)
    }

    struct Path {
        var fScore = 0
        var score = 0
        var older = 0
        var last = 1 // start of sentence
        var lastWordKey: UInt64 = 0
        var initialCount = 0
        var totalPenalty = 0
        var letters = [Letter]()
    }

    // Exact backward bigram DP: for each (pos, prevID) returns the optimal bigram suffix
    // score to END. Ranking forward beam states by g(path) + h(pos, last) prevents pruning
    // compounds whose first character has a low unigram prior (e.g. 键 in 键盘, 钥 in 钥匙).
    private func backwardHeuristic(
        _ graph: [[Edge]],
        table: UnsafeBufferPointer<UInt32>,
        choiceLimit: Int,
        budgetLimit: Int = 80_000,
        isCancelled: () -> Bool = { false }
    ) -> ([[Int: Int]], [Int])? {
        let n = graph.count
        var hMap = Array(repeating: [Int: Int](), count: n + 1)
        var defaultH = Array(repeating: Int.min / 4, count: n + 1)
        defaultH[n] = -26

        var incoming = Array(repeating: Set<Int>(), count: n + 1)
        for i in 0..<n {
            for edge in graph[i] {
                for letter in edge.choices.prefix(choiceLimit) {
                    incoming[edge.end].insert(letter.id)
                }
            }
        }
        for cid in incoming[n] {
            hMap[n][cid] = transition(table, 0, cid, 2)
        }

        var budget = budgetLimit
        for i in stride(from: n - 1, through: 1, by: -1) {
            if isCancelled() { return nil }
            var nextItems = [(base: Int, id: Int)]()
            for edge in graph[i] {
                let endMap = hMap[edge.end]
                let endDefault = defaultH[edge.end]
                for letter in edge.choices.prefix(choiceLimit) {
                    let base = letter.prior + tuning.charBonus + edge.penalty + (endMap[letter.id] ?? endDefault)
                    nextItems.append((base, letter.id))
                }
            }
            guard !nextItems.isEmpty else { continue }
            nextItems.sort { $0.base > $1.base }
            let fallback = nextItems[0].base - 7
            defaultH[i] = fallback

            var map = [Int: Int]()
            map.reserveCapacity(incoming[i].count)
            for prevID in incoming[i] {
                var best = fallback
                for item in nextItems {
                    // Max bigram delta stored in Int8 is 127.
                    if item.base + 127 <= best { break }
                    budget -= 1
                    if budget < 0 { return nil }
                    if (budget & 255) == 0, isCancelled() { return nil }
                    let score = item.base + transition(table, 0, prevID, item.id)
                    if score > best { best = score }
                }
                map[prevID] = best
            }
            hMap[i] = map
        }
        return (hMap, defaultH)
    }

    private func stepGain(
        table: UnsafeBufferPointer<UInt32>,
        older: Int,
        prev: Int,
        next: Int,
        rareReading: Bool = false
    ) -> Int {
        let pair = transition(table, 0, prev, next)
        let raw = older == 0 ? pair : pair + transition(table, older, prev, next)
        // Character-ID n-grams reflect a character's primary reading (e.g. 没=mei, 会=hui).
        // Dampen positive gains when matching a rare secondary reading (e.g. 没=mo, 会=kuai).
        if rareReading && raw > 0 { return raw / 3 }
        // Restore attenuated bigram PMI (build_t9.py scales delta by 0.87) for tightly
        // bonded 2-char compounds (e.g. 猫咪 +71, 电影 +46, 周六 +43, 快递 +35) so they
        // are not overridden by disconnected high-frequency single chars (e.g. 难你, 周就).
        let compoundBoost = (!rareReading && prev != 1 && pair >= tuning.compoundThreshold)
            ? (pair - (tuning.compoundThreshold - 4)) / tuning.compoundDivisor
            : 0
        return raw + compoundBoost
    }

    internal func decode(
        _ graph: [[Edge]],
        wordGraph: [[WordEdge]] = [],
        native: [Letter],
        context: Context = .sentenceStart,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        grammar: WanxiangGrammar? = nil,
        budgetLimit: Int = 96_000,
        heuristicBudgetLimit: Int = 80_000,
        exactPinyinMode: Bool = false,
        isCancelled: () -> Bool = { false },
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> ([Path], Int) {
        let activeGrammar: WanxiangGrammar? = (grammar?.isLoaded == true) ? grammar : nil
        let grammarMissThreshold = (activeGrammar?.configuration.weakCollocationPenalty ?? -24.0) + 0.5
        let hasPersonalWords = freqSnapshot?.hasWordScores == true
        let hasPersonalTransitions = predSnapshot.map { !$0.isEmpty } ?? false
        let personalWordBonus: (String) -> Int = { text in
            freqSnapshot?.wordBonus(for: text) ?? 0
        }
        let personalTransitionBonus: (String, String) -> Int = { prev, next in
            predSnapshot?.transitionBonus(from: prev, to: next) ?? 0
        }
        func sameLetterIDs(_ a: [Letter], _ b: [Letter]) -> Bool {
            guard a.count == b.count else { return false }
            for idx in a.indices where a[idx].id != b[idx].id { return false }
            return true
        }
        func gain(_ path: Path, _ next: Int, rareReading: Bool = false) -> Int {
            stepGain(table: table, older: path.older, prev: path.last, next: next, rareReading: rareReading)
        }
        func append(
            _ path: Path,
            _ letter: Letter,
            _ score: Int,
            _ fScore: Int,
            lastWordKey: UInt64 = 0,
            isInitial: Bool = false,
            penalty: Int = 0
        ) -> Path {
            Path(
                fScore: fScore,
                score: score,
                older: path.last,
                last: letter.id,
                lastWordKey: lastWordKey,
                initialCount: path.initialCount + (isInitial ? 1 : 0),
                totalPenalty: path.totalPenalty + penalty,
                letters: path.letters + [letter]
            )
        }
        func trailingContextString(for path: Path) -> String {
            let need = 4
            var chars: [Character] = []
            chars.reserveCapacity(need)
            let pCount = path.letters.count
            if pCount >= need {
                for idx in (pCount - need)..<pCount {
                    chars.append(path.letters[idx].char)
                }
            } else {
                let fromCtx = min(need - pCount, context.letters.count)
                if fromCtx > 0 {
                    for idx in (context.letters.count - fromCtx)..<context.letters.count {
                        chars.append(context.letters[idx].char)
                    }
                }
                for letter in path.letters {
                    chars.append(letter.char)
                }
            }
            return String(chars)
        }
        // Compare the native reading on the exact same scoring footing as word-lattice paths
        // (including non-overlapping 2-4 char word lexicalBonus + T9C5 1..4-char word-bigram + personal bonuses).
        var contextTrailingWordKey = trailingWordKey(in: context.letters, words: words)
        if contextTrailingWordKey == 0, context.hasPrecedingText, context.last <= 802 {
            contextTrailingWordKey = UInt64(context.last)
        }
        let initialPath = Path(older: context.older, last: context.last, lastWordKey: contextTrailingWordKey)
        var original = initialPath
        for letter in native {
            let phraseBonus = phraseLatticeBonus(context: context.letters, prefix: original.letters, nextID: letter.id, words: words)
            let nextScore = original.score + letter.prior + tuning.charBonus
                + gain(original, letter.id, rareReading: letter.isRareReading) + phraseBonus
            original = append(original, letter, nextScore, nextScore)
        }
        let nativeBonus = nativeLexicalBonus(
            native,
            contextLetters: context.letters,
            contextWordKey: contextTrailingWordKey,
            personalWordBonus: personalWordBonus,
            personalTransitionBonus: personalTransitionBonus,
            table: table,
            words: words
        )
        let nativeEndsInFrequentCompound: Bool = {
            guard native.count >= 2, let last = native.last else { return false }
            let prefix = Array((context.letters + native.dropLast()).suffix(3))
            if let rule = Self.sentenceFinalParticles[last.pinyin] {
                if rule.accepted.contains(last.char) { return false }
                return hasFrequentNonParticleCompoundEnding(
                    prefix: prefix,
                    tailPinyin: last.pinyin,
                    rule: rule,
                    table: table,
                    words: words
                )
            }
            return compoundEndingTier(prefix: prefix, lastID: last.id, table: table, words: words) > 0
        }()
        let nativeParticleBonus = nativeEndsInFrequentCompound ? 0 : sentenceFinalParticleBonus(
            letters: native,
            contextLetters: context.letters,
            table: table,
            words: words
        )
        let baseline = original.score + nativeBonus + nativeParticleBonus + gain(original, 2)
        if isCancelled() { return ([], baseline) }
        let choiceLimit: Int
        let width: Int
        let effectiveBudget: Int
        let effectiveHeuristicBudget: Int
        if exactPinyinMode {
            if activeGrammar != nil {
                choiceLimit = graph.count > 48 ? 12 : (graph.count > 24 ? 14 : 18)
                width = graph.count > 48 ? 8 : (graph.count > 24 ? 10 : 12)
                effectiveBudget = max(budgetLimit, 240_000)
                effectiveHeuristicBudget = max(heuristicBudgetLimit, 160_000)
            } else {
                choiceLimit = 36
                width = 20
                effectiveBudget = max(budgetLimit, 120_000)
                effectiveHeuristicBudget = max(heuristicBudgetLimit, 96_000)
            }
        } else if graph.count <= 28 {
            choiceLimit = 44
            width = 24
            effectiveBudget = budgetLimit
            effectiveHeuristicBudget = heuristicBudgetLimit
        } else if graph.count <= 38 {
            choiceLimit = 32
            width = 14
            effectiveBudget = min(budgetLimit, 52_000)
            effectiveHeuristicBudget = min(heuristicBudgetLimit, 40_000)
        } else {
            choiceLimit = 24
            width = 8
            effectiveBudget = min(budgetLimit, 28_000)
            effectiveHeuristicBudget = min(heuristicBudgetLimit, 24_000)
        }
        let lookahead = backwardHeuristic(
            graph,
            table: table,
            choiceLimit: choiceLimit,
            budgetLimit: effectiveHeuristicBudget,
            isCancelled: isCancelled
        )
        if isCancelled() { return ([], baseline) }
        var beams = Array(repeating: [Path](), count: graph.count + 1)
        beams[0] = [initialPath]
        // Bound main-thread work for pathological runs of ambiguous digits.
        var budget = effectiveBudget
        func runBeamLoop(grammarReader: WanxiangGrammar.Reader?) -> Bool {
            let hasGrammarReader = grammarReader != nil
            for i in graph.indices where !beams[i].isEmpty {
                if isCancelled() { return false }
                let beamContexts: [String] = hasGrammarReader
                    ? beams[i].map { trailingContextString(for: $0) }
                    : []
                // 1. Expand single-character edges.
                for edge in graph[i] {
                    let limit = min(choiceLimit, edge.choices.count)
                    budget -= limit * beams[i].count
                    guard budget >= 0 else { return false }
                    let endMap = lookahead?.0[edge.end]
                    let endDefault = lookahead?.1[edge.end] ?? 0
                    let edgeReachesEnd = edge.end == graph.count
                    var paths = beams[edge.end]
                    for letter in edge.choices.prefix(limit) {
                        let hVal = endMap?[letter.id] ?? endDefault
                        let isFrequentSingleChar = letter.id <= 802
                        let nextSingleWordKey: UInt64 = isFrequentSingleChar ? UInt64(letter.id) : 0
                        let letterText = hasGrammarReader ? String(letter.char) : ""
                        for (beamIdx, path) in beams[i].enumerated() {
                            let matches = path.letters.count < native.count && native[path.letters.count].id == letter.id
                            let phraseBonus = phraseLatticeBonus(context: context.letters, prefix: path.letters, nextID: letter.id, words: words)
                            let stepGain = gain(path, letter.id, rareReading: letter.isRareReading)
                            // Also dampen outgoing bigram if the previous character was a rare polyphone reading.
                            let prevRare = path.letters.last?.isRareReading == true
                            let effectiveGain = (prevRare && stepGain > 0) ? stepGain / 3 : stepGain
                            // T9C5: word (2..4 char) -> high-frequency 1-char transition (e.g. 预约->了, 签收->了).
                            let wordToCharBonus = (isFrequentSingleChar && path.lastWordKey > 4095)
                                ? wordBigramBonus(path.lastWordKey, nextSingleWordKey, in: words)
                                : 0
                            let grammarBonus: Int
                            if let reader = grammarReader {
                                let gs = reader.score(context: beamContexts[beamIdx], word: letterText, isRear: edgeReachesEnd)
                                grammarBonus = gs > grammarMissThreshold ? Int((gs + 1.0) * 4.0) : -8
                            } else {
                                grammarBonus = 0
                            }
                            let score = path.score + letter.prior + tuning.charBonus + edge.penalty
                                + effectiveGain + phraseBonus + wordToCharBonus + grammarBonus - (matches ? 0 : 1)
                            let fScore = score + hVal
                            if paths.count == width && fScore <= paths[width - 1].fScore { continue }
                            let position = paths.firstIndex { $0.fScore < fScore } ?? paths.count
                            paths.insert(
                                append(path, letter, score, fScore, lastWordKey: nextSingleWordKey, isInitial: edge.isInitial, penalty: edge.penalty),
                                at: position
                            )
                            if paths.count > width { paths.removeLast() }
                        }
                    }
                    beams[edge.end] = paths
                }
                // 2. Expand T9C3/T9C4/T9C5 word-lattice edges (multi-char complete words jump directly across syllables,
                //    preventing rare-first-character compounds from being pruned by char-level beams and scoring
                //    1..4 char word-to-word collocations + personal transitions).
                if i < wordGraph.count && !wordGraph[i].isEmpty {
                    for wEdge in wordGraph[i] {
                        guard wEdge.end == graph.count || !graph[wEdge.end].isEmpty else { continue }
                        budget -= beams[i].count
                        guard budget >= 0 else { return false }
                        let endMap = lookahead?.0[wEdge.end]
                        let endDefault = lookahead?.1[wEdge.end] ?? 0
                        let wEdgeReachesEnd = wEdge.end == graph.count
                        let wordText = (hasPersonalWords || hasPersonalTransitions || hasGrammarReader)
                            ? String(wEdge.letters.map(\.char))
                            : ""
                        let userBonus = hasPersonalWords ? personalWordBonus(wordText) : 0
                        let lexicalBonus: Int
                        if exactPinyinMode {
                            lexicalBonus = (wEdge.tier >= 5 ? (wEdge.tier - 3) * 2 : 0) + userBonus
                        } else {
                            lexicalBonus = (wEdge.tier >= 7 ? (wEdge.tier - tuning.lexicalTierBase) : 0) + userBonus
                        }
                        var paths = beams[wEdge.end]
                        for (beamIdx, path) in beams[i].enumerated() {
                            var prevWordKey = path.lastWordKey != 0
                                ? path.lastWordKey
                                : trailingWordKey(in: path.letters, words: words)
                            if prevWordKey == 0, let lastChar = path.letters.last, lastChar.id <= 802 {
                                prevWordKey = UInt64(lastChar.id)
                            }
                            let rawBigramBonus = wordBigramBonus(prevWordKey, wEdge.wordKey, in: words)
                            let bigramBonus = exactPinyinMode ? (rawBigramBonus * 2) : rawBigramBonus
                            let personalTrans: Int
                            if hasPersonalTransitions {
                                let prevCtxText = hasGrammarReader ? beamContexts[beamIdx] : trailingContextString(for: path)
                                personalTrans = prevCtxText.isEmpty ? 0 : personalTransitionBonus(prevCtxText, wordText)
                            } else {
                                personalTrans = 0
                            }
                            let grammarBonus: Int
                            if let reader = grammarReader {
                                let gs = reader.score(context: beamContexts[beamIdx], word: wordText, isRear: wEdgeReachesEnd)
                                grammarBonus = gs > grammarMissThreshold ? Int((gs + 2.0) * 6.0) : -16
                            } else {
                                grammarBonus = 0
                            }
                            var curr = path
                            for (charIdx, letter) in wEdge.letters.enumerated() {
                                let matches = curr.letters.count < native.count && native[curr.letters.count].id == letter.id
                                let phraseBonus = phraseLatticeBonus(context: context.letters, prefix: curr.letters, nextID: letter.id, words: words)
                                let rawGain = gain(curr, letter.id, rareReading: letter.isRareReading)
                                // User-learned personal words (e.g. names/slang) act as cohesive compounds
                                // so OOV proper names are not drowned out by accidental dictionary collisions.
                                let stepGain = (userBonus > 0 && charIdx > 0) ? max(24, rawGain) : rawGain
                                let nextScore = curr.score + letter.prior + tuning.charBonus
                                    + stepGain + phraseBonus - (matches ? 0 : 1)
                                curr = append(curr, letter, nextScore, nextScore)
                            }
                            curr.lastWordKey = wEdge.wordKey
                            curr.score += lexicalBonus + bigramBonus + personalTrans + grammarBonus
                            let hVal = endMap?[curr.last] ?? endDefault
                            curr.fScore = curr.score + hVal
                            if paths.count == width && curr.fScore <= paths[width - 1].fScore { continue }
                            // Deduplicate identical letter sequences already produced by char-level edges.
                            if let dupIdx = paths.firstIndex(where: { sameLetterIDs($0.letters, curr.letters) }) {
                                if curr.score > paths[dupIdx].score {
                                    paths.remove(at: dupIdx)
                                } else {
                                    continue
                                }
                            }
                            let position = paths.firstIndex { $0.fScore < curr.fScore } ?? paths.count
                            paths.insert(curr, at: position)
                            if paths.count > width { paths.removeLast() }
                        }
                        beams[wEdge.end] = paths
                    }
                }
                beams[i].removeAll()
            }
            return true
        }
        let completed: Bool
        if let g = activeGrammar {
            completed = g.withReader { runBeamLoop(grammarReader: $0) }
        } else {
            completed = runBeamLoop(grammarReader: nil)
        }
        if !completed { return ([], baseline) }
        let final = beams[graph.count].map { path -> Path in
            var result = path
            let particleBonus = nativeEndsInFrequentCompound ? 0 : sentenceFinalParticleBonus(
                letters: path.letters,
                contextLetters: context.letters,
                table: table,
                words: words
            )
            result.score += gain(path, 2) + particleBonus
            return result
        }
        return (final.sorted { $0.score > $1.score }, baseline)
    }

    func phraseScore(_ text: String, context: Context = .sentenceStart) -> Int? {
        let letters = text.compactMap { byChar[$0] }
        guard letters.count == text.count, !letters.isEmpty else { return nil }
        return data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            var score = 0
            var older = context.older
            var last = context.last
            var prefix: [Letter] = []
            for letter in letters {
                let gain: Int
                if context.hasPrecedingText {
                    gain = stepGain(table: table, older: older, prev: last, next: letter.id)
                        + phraseLatticeBonus(context: context.letters, prefix: prefix, nextID: letter.id, words: words)
                } else {
                    let pair = transition(table, 0, last, letter.id)
                    gain = older == 0 ? pair : pair + transition(table, older, last, letter.id)
                }
                score += letter.prior + gain
                older = last
                last = letter.id
                prefix.append(letter)
            }
            let endPair = transition(table, 0, last, 2)
            score += older == 0 ? endPair : endPair + transition(table, older, last, 2)
            return score
        }
    }

    /// Re-ranks 1-char and 2-char same-length Rime candidates using `Mandarin.t9` oral priors/bigrams,
    /// incorporating preceding text context when available while preserving original Rime indices.
    /// Without preceding context, established frequent Rime primaries are preserved so user-dictionary
    /// frequency learning is not overwritten by static priors.
    func rankShort(
        _ candidates: [Candidate],
        context: Context = .sentenceStart,
        precedingText: String = "",
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        matching: (String) -> Bool
    ) -> [Candidate] {
        guard let first = candidates.first,
              (1...2).contains(first.text.count),
              first.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              let firstScore = shortScore(
                first.text,
                context: context,
                precedingText: precedingText,
                freqSnapshot: freqSnapshot,
                predSnapshot: predSnapshot
              ) else { return candidates }

        let targetLength = first.text.count
        if !context.hasPrecedingText {
            // Respect Rime's dynamic userdb ordering when the primary is already a common char/word.
            if targetLength == 1, let ch = first.text.first, let letter = byChar[ch], letter.prior >= -40 {
                return candidates
            }
            if targetLength == 2, phraseTier(first.text) >= 6 {
                let shouldCheckParticle: Bool = {
                    guard let lastChar = first.text.last,
                          let tailPinyin = first.comment?.split(separator: " ").last.map({ $0.lowercased() }),
                          let rule = Self.sentenceFinalParticles[tailPinyin],
                          !rule.accepted.contains(lastChar) else { return false }
                    let prefix = first.text.dropLast().compactMap { byChar[$0] }
                    guard !prefix.isEmpty else { return false }
                    return data.withUnsafeBytes { bytes in
                        !hasFrequentNonParticleCompoundEnding(
                            prefix: prefix,
                            tailPinyin: tailPinyin,
                            rule: rule,
                            table: bytes.bindMemory(to: UInt32.self),
                            words: bytes.bindMemory(to: UInt64.self)
                        )
                    }
                }()
                if !shouldCheckParticle {
                    return candidates
                }
            }
        }
        let margin: Int
        if context.hasPrecedingText {
            margin = targetLength == 1 ? 14 : 12
        } else {
            margin = targetLength == 1 ? 26 : 22
        }
        let limit = min(12, candidates.count)
        var bestIndex = 0
        var bestScore = firstScore

        for idx in 1..<limit {
            let item = candidates[idx]
            guard item.text.count == targetLength,
                  item.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
                  let comment = item.comment, matching(comment),
                  let score = shortScore(
                    item.text,
                    context: context,
                    precedingText: precedingText,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot
                  ) else { continue }
            if score > bestScore {
                bestScore = score
                bestIndex = idx
            }
        }

        guard bestIndex > 0, bestScore >= firstScore + margin else { return candidates }
        var reordered = candidates
        let winner = reordered.remove(at: bestIndex)
        reordered.insert(winner, at: 0)
        return reordered
    }

    internal func shortScore(
        _ text: String,
        context: Context,
        precedingText: String = "",
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil
    ) -> Int? {
        let personalTrans = precedingText.isEmpty ? 0 : (predSnapshot?.transitionBonus(from: precedingText, to: text) ?? 0)
        if text.count == 1, let ch = text.first, let letter = byChar[ch] {
            let personalChar = freqSnapshot?.charBonus(for: ch) ?? 0
            guard context.hasPrecedingText else { return letter.prior + personalChar + personalTrans }
            return data.withUnsafeBytes { bytes in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let gain = stepGain(table: table, older: context.older, prev: context.last, next: letter.id)
                let lattice = phraseLatticeBonus(context: context.letters, prefix: [], nextID: letter.id, words: words)
                let prevKey = trailingWordKey(in: context.letters, words: words)
                let wordToChar = (prevKey > 4095 && letter.id <= 502)
                    ? wordBigramBonus(prevKey, UInt64(letter.id), in: words)
                    : 0
                return letter.prior + gain + lattice + wordToChar + personalChar + personalTrans
            }
        }
        guard let base = phraseScore(text, context: context) else { return nil }
        let tier = phraseTier(text)
        let wordBonus = tier > 0 ? tier * 2 : -8
        let particleBonus: Int = {
            let letters = text.compactMap { byChar[$0] }
            guard letters.count == text.count else { return 0 }
            return data.withUnsafeBytes { bytes in
                sentenceFinalParticleBonus(
                    letters: letters,
                    contextLetters: context.letters,
                    table: bytes.bindMemory(to: UInt32.self),
                    words: bytes.bindMemory(to: UInt64.self)
                )
            }
        }()
        let personalWord = freqSnapshot?.wordBonus(for: text) ?? 0
        return base + wordBonus + particleBonus + personalWord + personalTrans
    }

    func rankMixedAbbreviation(
        _ candidates: [Candidate],
        locks: [T9LockedSegment],
        digits: String,
        context: Context = .sentenceStart,
        hasValidFullPrimary: Bool = false,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        guard !isCancelled() else { return candidates }
        let graph = edges(locks: locks, digits: digits, allowInitials: true)
        guard !graph.isEmpty, !graph[0].isEmpty else { return candidates }
        let (final, _) = data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            let wordGraph = buildWordEdges(
                locks: locks,
                digits: digits,
                charGraph: graph,
                words: words,
                freqSnapshot: freqSnapshot
            )
            return decode(
                graph,
                wordGraph: wordGraph,
                native: [],
                context: context,
                freqSnapshot: freqSnapshot,
                predSnapshot: predSnapshot,
                budgetLimit: 48_000,
                heuristicBudgetLimit: 40_000,
                isCancelled: isCancelled,
                table: table,
                words: words
            )
        }
        guard !isCancelled() else { return candidates }
        guard let best = final.first else { return candidates }
        let nativeScore: Int? = candidates.first.flatMap { cand in
            guard let lm = phraseScore(cand.text, context: context) else { return nil }
            let tier = phraseTier(cand.text)
            return lm + (tier > 0 ? tier * 2 : 0)
        }
        var ranked = candidates
        var added = 0
        for path in final {
            guard added < 2, (2...12).contains(path.letters.count),
                  path.score >= best.score - 16 else { break }
            let text = String(path.letters.map(\.char))
            guard !ranked.contains(where: { $0.text == text }) else { continue }
            let tier = phraseTier(text)
            // Block multi-initial stitched non-words (e.g. "t f zhan" -> "头发展" from 头发+发展)
            // unless the whole span is itself a genuinely frequent dictionary word.
            if path.initialCount >= 2, path.letters.count <= 4, tier < 7 {
                continue
            }
            guard let lmScore = phraseScore(text, context: context) else { continue }
            // Preserve the initial-edge penalty when gating and comparing against native candidates.
            let effectiveScore = lmScore + path.totalPenalty + (tier > 0 ? tier * 2 : 0)
            let minThreshold = -34 * path.letters.count - (path.initialCount > 0 ? 12 : 0)
            guard effectiveScore >= minThreshold else { continue }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            let beatsGarbageFull = nativeScore.map { effectiveScore >= $0 + 28 } ?? true
            let canPromote = !hasValidFullPrimary || tier >= 8 || beatsGarbageFull
            let promote = added == 0 && canPromote && (nativeScore == nil || effectiveScore >= (nativeScore ?? Int.min) + 18)
            ranked.insert(
                Candidate(index: Candidate.abbreviationIndex - added, text: text, comment: reading),
                at: promote ? 0 : min(1 + added, ranked.count)
            )
            added += 1
        }
        return ranked
    }

    /// Pure-local `full_syllable(s) + trailing_initial` abbreviation lookup directly against
    /// `Mandarin.t9` (zero Rime `replaceComposition` round-trips).
    func mergingLocalTrailingInitials(
        digits: String,
        into candidates: [Candidate],
        context: Context = .sentenceStart,
        personalWordBonus: (String) -> Int = { _ in 0 }
    ) -> [Candidate] {
        guard let entries = abbreviationIndexes().trailing[digits], !entries.isEmpty else { return candidates }
        let existing = Set(candidates.map(\.text))
        let primary = candidates.first
        let primaryScore = primary.flatMap { phraseScore($0.text, context: context) }
        let primaryIsFrequentWord = primary.map { phraseTier($0.text) >= 7 } ?? false
        let primaryIsSingleChar = primary?.text.count == 1

        var scored: [(entry: ShortInitialEntry, score: Int)] = []
        for entry in entries {
            guard !existing.contains(entry.text),
                  let lm = phraseScore(entry.text, context: context) else { continue }
            scored.append((entry, lm + entry.priority / 8 + personalWordBonus(entry.text)))
        }
        guard !scored.isEmpty else { return candidates }
        scored.sort { $0.score > $1.score }

        var result = candidates
        var added = 0
        for item in scored {
            guard added < 3 else { break }
            let expectedLen = item.entry.text.count
            let primaryIsSameLength = primary?.text.count == expectedLen
            if let pScore = primaryScore, primaryIsSameLength, item.score < pScore - 16 { continue }
            if primaryScore == nil, item.score < -105 { continue }

            let promoteMargin = primaryIsFrequentWord ? 28 : 16
            let promote: Bool
            if added == 0, !primaryIsSingleChar {
                if primaryIsSameLength, let pScore = primaryScore {
                    promote = item.score >= pScore + promoteMargin
                } else if primary == nil || (primary?.text.count ?? 0) > expectedLen {
                    promote = item.entry.priority >= 80
                } else {
                    promote = false
                }
            } else {
                promote = false
            }
            let synth = Candidate(
                index: Candidate.abbreviationIndex - added,
                text: item.entry.text,
                comment: item.entry.reading
            )
            result.insert(synth, at: promote ? 0 : min(1 + added, result.count))
            added += 1
        }
        return result
    }


    /// Merges 2-, 3-, and 4-key pure-initial high-frequency chat words & idioms (e.g. `59` -> `可以`,
    /// `99` -> `微信`, `97` -> `一起`, `64` -> `你好`, `976` -> `为什么`, `2497` -> `不好意思`, `7755` -> `生日快乐`).
    /// Preserves genuine full-pinyin primary hits (where `digits(for: primary.comment) == digits`)
    /// while promoting curated chat staples over Rime's low-relevance abbrev collisions (e.g. `戒指` for `59`).
    func mergingShortInitials(
        digits: String,
        into candidates: [Candidate],
        context: Context = .sentenceStart,
        personalWordBonus: (String) -> Int = { _ in 0 }
    ) -> [Candidate] {
        let entries = lookupExactAbbrevs(digits: digits)
        guard !entries.isEmpty else { return candidates }
        let hasExactFullSyllable = (byDigits[digits]?.isEmpty == false)
        let primaryIsExactFullPinyin: Bool = {
            guard let first = candidates.first, let comment = first.comment else { return false }
            return T9PinyinSession.digits(for: comment) == digits
        }()

        let scored: [(entry: ShortInitialEntry, total: Int)] = entries.map { entry in
            let ctxGain: Int
            if context.hasPrecedingText, let lm = phraseScore(entry.text, context: context) {
                ctxGain = max(-20, min(30, lm / 6))
            } else {
                ctxGain = 0
            }
            let userBonus = personalWordBonus(entry.text)
            return (entry, entry.priority + ctxGain + userBonus)
        }.sorted { $0.total > $1.total }

        guard !scored.isEmpty else { return candidates }
        var result = candidates
        let canPromoteTop = !hasExactFullSyllable && !primaryIsExactFullPinyin
        var insertedVirtual = 0
        var placed = 0
        let maxInsert = digits.count == 2 ? 2 : 3
        for item in scored.prefix(maxInsert) {
            let targetIndex: Int
            let minPromotePriority = digits.count == 4 ? 124 : 120
            if placed == 0 && canPromoteTop && item.entry.priority >= minPromotePriority {
                targetIndex = 0
            } else {
                targetIndex = min(1 + placed, result.count)
            }
            if let existingIdx = result.firstIndex(where: { $0.text == item.entry.text }) {
                // Already in Rime's list: promote in-place while preserving its real Rime index!
                if existingIdx > targetIndex {
                    let existing = result.remove(at: existingIdx)
                    result.insert(existing, at: min(targetIndex, result.count))
                }
            } else {
                let synth = Candidate(
                    index: Candidate.abbreviationIndex - 3 - insertedVirtual,
                    text: item.entry.text,
                    comment: item.entry.reading
                )
                result.insert(synth, at: min(targetIndex, result.count))
                insertedVirtual += 1
            }
            placed += 1
        }
        return result
    }

    // MARK: - Lightweight T9 Key-Error Tolerance (Adjacent / Extra / Missing Digit)

    private struct T9Neighbor {
        let digit: Character
        let dx: Int
        let dy: Int
        let isOrthogonal: Bool
    }

    private static let t9AllDigits: [Character] = ["2", "3", "4", "5", "6", "7", "8", "9"]

    // 3x3 T9 keypad coordinates matching LayoutDefinitions.t9Cells:
    // Row 0: [punc]   2(1,0)  3(2,0)
    // Row 1: 4(0,1)   5(1,1)  6(2,1)
    // Row 2: 7(0,2)   8(1,2)  9(2,2)
    private static let t9GridPos: [Character: (x: Int, y: Int)] = [
        "2": (1, 0), "3": (2, 0),
        "4": (0, 1), "5": (1, 1), "6": (2, 1),
        "7": (0, 2), "8": (1, 2), "9": (2, 2),
    ]

    private static let t9Neighbors: [Character: [T9Neighbor]] = {
        var map: [Character: [T9Neighbor]] = [:]
        for a in t9AllDigits {
            guard let pa = t9GridPos[a] else { continue }
            var list: [T9Neighbor] = []
            for b in t9AllDigits where b != a {
                guard let pb = t9GridPos[b] else { continue }
                let dx = pb.x - pa.x
                let dy = pb.y - pa.y
                let chebyshev = max(abs(dx), abs(dy))
                guard chebyshev == 1 else { continue }
                let isOrtho = (abs(dx) + abs(dy)) == 1
                list.append(T9Neighbor(digit: b, dx: dx, dy: dy, isOrthogonal: isOrtho))
            }
            // Orthogonal neighbors first.
            map[a] = list.sorted { lhs, rhs in
                if lhs.isOrthogonal != rhs.isOrthogonal { return lhs.isOrthogonal }
                return lhs.digit < rhs.digit
            }
        }
        return map
    }()

    private static func areT9Adjacent(_ a: Character, _ b: Character) -> Bool {
        guard let pa = t9GridPos[a], let pb = t9GridPos[b] else { return false }
        return max(abs(pa.x - pb.x), abs(pa.y - pb.y)) == 1
    }

    private static func touchAdjustment(for touch: LetterTouch?, dx: Int, dy: Int) -> Int {
        guard let touch else { return 0 }
        let denom = Double(dx * dx + dy * dy)
        guard denom > 0 else { return 0 }
        let proj = (touch.x * Double(dx) + touch.y * Double(dy)) / denom
        let scaled = min(1.0, max(-1.0, proj * 2.0))
        if scaled > 0 { return Int((scaled * 14.0).rounded()) }
        if scaled < -0.35 { return Int((scaled * 10.0).rounded()) }
        return 0
    }

    private func phraseScoreLocked(
        _ letters: [Letter],
        context: Context,
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        var score = 0
        var older = context.older
        var last = context.last
        var prefix: [Letter] = []
        prefix.reserveCapacity(letters.count)
        for letter in letters {
            let gain: Int
            if context.hasPrecedingText {
                gain = stepGain(table: table, older: older, prev: last, next: letter.id)
                    + phraseLatticeBonus(context: context.letters, prefix: prefix, nextID: letter.id, words: words)
            } else {
                let pair = transition(table, 0, last, letter.id)
                gain = older == 0 ? pair : pair + transition(table, older, last, letter.id)
            }
            score += letter.prior + gain
            older = last
            last = letter.id
            prefix.append(letter)
        }
        let endPair = transition(table, 0, last, 2)
        score += older == 0 ? endPair : endPair + transition(table, older, last, 2)
        return score
    }

    /// Fast O(n) syllable-reachability DP returning the minimum number of full Mandarin syllables
    /// that completely cover `digits`, or `nil` if unsegmentable.
    private func minSyllableCount(for digits: String) -> Int? {
        let chars = Array(digits)
        let n = chars.count
        guard n > 0 else { return nil }
        let inf = Int.max / 4
        var dp = Array(repeating: inf, count: n + 1)
        dp[0] = 0
        for i in 0..<n where dp[i] < inf {
            let maxLen = min(6, n - i)
            for len in 1...maxLen {
                let sub = String(chars[i..<(i + len)])
                if byDigits[sub] != nil {
                    let cand = dp[i] + 1
                    if cand < dp[i + len] {
                        dp[i + len] = cand
                    }
                }
            }
        }
        return dp[n] < inf ? dp[n] : nil
    }

    private func buildWordEdgesUncached(
        locks: [T9LockedSegment],
        digits: String,
        charGraph: [[Edge]],
        words: UnsafeBufferPointer<UInt64>
    ) -> [[WordEdge]] {
        let totalNodes = charGraph.count
        var wordGraph = Array(repeating: [WordEdge](), count: totalNodes)
        guard latticeCount > 0 else { return wordGraph }
        let node = locks.count
        let indices = Array(digits.indices)
        let chunkLen = indices.count
        for localStart in 0..<chunkLen {
            let maxSpan = min(19, chunkLen - localStart)
            guard maxSpan >= 3 else { continue }
            for span in 3...maxSpan {
                let endNode = node + localStart + span
                guard endNode == totalNodes || !charGraph[endNode].isEmpty else { continue }
                let startIdx = indices[localStart]
                let endIdx = localStart + span < chunkLen ? indices[localStart + span] : digits.endIndex
                let slice = digits[startIdx..<endIdx]
                guard let key = Self.encodeDigitKey(slice) else { continue }
                let matches = lookupWordLattice(key, digitsSlice: slice, in: words, limit: 5)
                for match in matches {
                    let wKey = Self.packWordKey(match.letters)
                    wordGraph[node + localStart].append(
                        WordEdge(end: endNode, letters: match.letters, tier: match.tier, wordKey: wKey)
                    )
                }
            }
        }
        return wordGraph
    }

    func mergingTypoCorrections(
        locks: [T9LockedSegment],
        digits: String,
        touches: [LetterTouch?],
        into candidates: [Candidate],
        exactCoversAll: Bool,
        strength: CorrectionStrength,
        context: Context = .sentenceStart,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        let personalWordBonus: (String) -> Int = { freqSnapshot?.wordBonus(for: $0) ?? 0 }
        let primary = candidates.first
        var exactTier = 0
        var exactLM: Int?
        if exactCoversAll, let first = primary {
            if strength == .conservative { return candidates }
            if first.text.count == 1, let ch = first.text.first, let letter = byChar[ch], letter.prior >= -32 {
                return candidates
            }
            exactTier = phraseTier(first.text)
            if strength == .standard && exactTier >= 6 { return candidates }
            if strength == .enhanced && exactTier >= 8 { return candidates }
            exactLM = phraseScore(first.text, context: context)
            if let lm = exactLM, first.text.count >= 2 {
                let safeFloor = (strength == .enhanced ? -18 : -22) * first.text.count
                if lm >= safeFloor { return candidates }
            }
        }

        let chars = Array(digits)
        let n = chars.count
        let alignedTouches = touches.count == n ? touches : []
        let existing = Set(candidates.map(\.text))

        struct TypoHit {
            let text: String
            let reading: String
            let score: Int
            let tier: Int
            let charCount: Int
        }

        var bestByText: [String: TypoHit] = [:]
        func record(_ hit: TypoHit) {
            if let prev = bestByText[hit.text], prev.score >= hit.score { return }
            bestByText[hit.text] = hit
        }

        data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)

            // Stage 1: Fast direct word-lattice 1-edit lookup (2-4 char dictionary words, ~0.05 ms).
            if locks.isEmpty && latticeCount > 0 {
                func considerWordLattice(_ variant: String, editPenalty: Int, minTier: Int) {
                    guard let key = Self.encodeDigitKey(variant[...]) else { return }
                    let hits = lookupWordLattice(key, digitsSlice: variant[...], in: words, limit: 4)
                    for hit in hits where hit.tier >= minTier {
                        let text = String(hit.letters.map(\.char))
                        guard !existing.contains(text) else { continue }
                        let lm = phraseScoreLocked(hit.letters, context: context, table: table, words: words)
                        let total = lm + hit.tier * 3 + personalWordBonus(text) + editPenalty
                        let reading = hit.letters.map(\.pinyin).joined(separator: " ")
                        record(TypoHit(text: text, reading: reading, score: total, tier: hit.tier, charCount: hit.letters.count))
                    }
                }

                // 1a. Adjacent-key substitution (邻键误触)
                var buf = chars
                for i in 0..<n {
                    let orig = chars[i]
                    let touch = i < alignedTouches.count ? alignedTouches[i] : nil
                    for nb in Self.t9Neighbors[orig] ?? [] {
                        buf[i] = nb.digit
                        let basePenalty = nb.isOrthogonal ? -14 : -24
                        let touchBonus = Self.touchAdjustment(for: touch, dx: nb.dx, dy: nb.dy)
                        considerWordLattice(
                            String(buf),
                            editPenalty: basePenalty + touchBonus,
                            minTier: nb.isOrthogonal ? 6 : 7
                        )
                    }
                    buf[i] = orig
                }

                // 1b. Extra single digit (多按一位: double-tap or neighbor bounce)
                if n >= 4 {
                    for i in 0..<n {
                        if i > 0 && chars[i] == chars[i - 1] { continue }
                        let isDuplicate = (i + 1 < n && chars[i] == chars[i + 1])
                        let isNeighborBounce = (i > 0 && Self.areT9Adjacent(chars[i], chars[i - 1]))
                            || (i + 1 < n && Self.areT9Adjacent(chars[i], chars[i + 1]))
                        let delPenalty = isDuplicate ? -12 : (isNeighborBounce ? -18 : -26)
                        var reduced = chars
                        reduced.remove(at: i)
                        considerWordLattice(
                            String(reduced),
                            editPenalty: delPenalty,
                            minTier: delPenalty >= -18 ? 6 : 7
                        )
                    }
                }

                // 1c. Missing single digit (少按一位)
                if n <= 15 {
                    let minInsertTier = (strength == .conservative) ? 8 : 7
                    for i in 0...n {
                        for d in Self.t9AllDigits {
                            if i < n && chars[i] == d { continue }
                            var expanded = chars
                            expanded.insert(d, at: i)
                            considerWordLattice(
                                String(expanded),
                                editPenalty: -22,
                                minTier: minInsertTier
                            )
                        }
                    }
                }
            }

            // Stage 2: Full-sentence 1-edit recovery for multi-word inputs or locked-prefix inputs.
            let bestStage1 = bestByText.values.max(by: { $0.score < $1.score })
            let needsSentenceRecovery = !locks.isEmpty || bestStage1 == nil || (n >= 8 && (bestStage1?.charCount ?? 0) < 3)
            if needsSentenceRecovery && (n >= 6 || !locks.isEmpty) {
                struct VariantCandidate {
                    let digits: String
                    let editPenalty: Int
                    let priority: Int
                }
                var variants: [VariantCandidate] = []
                var seenVariants = Set<String>([digits])

                // 2a. Adjacent-key substitutions
                var buf = chars
                for i in 0..<n {
                    let orig = chars[i]
                    let touch = i < alignedTouches.count ? alignedTouches[i] : nil
                    for nb in Self.t9Neighbors[orig] ?? [] {
                        let touchBonus = Self.touchAdjustment(for: touch, dx: nb.dx, dy: nb.dy)
                        if !nb.isOrthogonal && touchBonus <= 0 && n > 10 { continue }
                        buf[i] = nb.digit
                        let v = String(buf)
                        guard seenVariants.insert(v).inserted, let minSyl = minSyllableCount(for: v) else { continue }
                        let penalty = (nb.isOrthogonal ? -14 : -24) + touchBonus
                        variants.append(VariantCandidate(digits: v, editPenalty: penalty, priority: penalty - minSyl * 6))
                    }
                    buf[i] = orig
                }

                // 2b. Extra single digit (deletions)
                for i in 0..<n {
                    if i > 0 && chars[i] == chars[i - 1] { continue }
                    var reduced = chars
                    reduced.remove(at: i)
                    let v = String(reduced)
                    guard v.count >= 3, seenVariants.insert(v).inserted, let minSyl = minSyllableCount(for: v) else { continue }
                    let isDuplicate = (i + 1 < n && chars[i] == chars[i + 1])
                    let isNeighborBounce = (i > 0 && Self.areT9Adjacent(chars[i], chars[i - 1]))
                        || (i + 1 < n && Self.areT9Adjacent(chars[i], chars[i + 1]))
                    let penalty = isDuplicate ? -12 : (isNeighborBounce ? -18 : -26)
                    variants.append(VariantCandidate(digits: v, editPenalty: penalty, priority: penalty - minSyl * 6))
                }

                // 2c. Missing single digit (insertions) when substitutions + deletions found few paths.
                if n <= 14 && variants.count < 3 {
                    for i in 0...n {
                        for d in Self.t9AllDigits {
                            if i < n && chars[i] == d { continue }
                            var expanded = chars
                            expanded.insert(d, at: i)
                            let v = String(expanded)
                            guard seenVariants.insert(v).inserted, let minSyl = minSyllableCount(for: v),
                                  minSyl <= (n + 2) / 2 else { continue }
                            let penalty = -22
                            variants.append(VariantCandidate(digits: v, editPenalty: penalty, priority: penalty - minSyl * 6))
                        }
                    }
                }

                variants.sort { $0.priority > $1.priority }
                for variant in variants.prefix(4) {
                    if isCancelled() { return }
                    let graph = edges(locks: locks, digits: variant.digits)
                    guard !graph.isEmpty, !graph[0].isEmpty else { continue }
                    let wordGraph = buildWordEdgesUncached(locks: locks, digits: variant.digits, charGraph: graph, words: words)
                    let (paths, _) = decode(
                        graph,
                        wordGraph: wordGraph,
                        native: [],
                        context: context,
                        freqSnapshot: freqSnapshot,
                        budgetLimit: 48_000,
                        heuristicBudgetLimit: 40_000,
                        isCancelled: isCancelled,
                        table: table,
                        words: words
                    )
                    guard let topPath = paths.first, (2...20).contains(topPath.letters.count) else { continue }
                    let text = String(topPath.letters.map(\.char))
                    guard !existing.contains(text) else { continue }
                    let effective = topPath.score + variant.editPenalty
                    let minBar = -30 * topPath.letters.count - 20
                    guard effective >= minBar else { continue }
                    let reading = topPath.letters.map(\.pinyin).joined(separator: " ")
                    let tier = phraseTier(text)
                    record(TypoHit(text: text, reading: reading, score: effective, tier: tier, charCount: topPath.letters.count))
                }
            }
        }

        let ordered = bestByText.values.sorted { $0.score > $1.score }
        guard let best = ordered.first else { return candidates }

        let exactEffectiveScore: Int? = exactCoversAll
            ? exactLM.map { $0 + exactTier * 3 }
            : (primary?.isT9Abbreviation == true
                ? primary.flatMap { cand in
                    phraseScore(cand.text, context: context).map { $0 + phraseTier(cand.text) * 3 - 18 }
                }
                : nil)

        var result = candidates
        var added = 0
        var promotedFirst = false
        for hit in ordered {
            guard added < 2 else { break }
            if hit.score < best.score - 22 { break }
            if hit.tier < 6 && hit.score < -32 * hit.charCount - 18 { continue }

            let promote: Bool
            if exactCoversAll, let exactScore = exactEffectiveScore {
                let promoteMargin = (strength == .enhanced) ? 18 : 26
                let secondaryMargin = (strength == .enhanced) ? 4 : 8
                if added == 0 && hit.score >= exactScore + promoteMargin {
                    promote = true
                } else if hit.score >= exactScore + secondaryMargin {
                    promote = false
                } else {
                    continue
                }
            } else if primary?.isT9Abbreviation == true, let abbrevScore = exactEffectiveScore {
                if added == 0 && strength != .conservative && hit.score >= abbrevScore + 6 {
                    promote = true
                } else if hit.score >= abbrevScore - 10 {
                    promote = false
                } else {
                    continue
                }
            } else {
                // Exact typed digits could not form a full-coverage reading.
                if added == 0 {
                    if strength == .conservative {
                        promote = candidates.isEmpty || (primary?.text.count ?? 0) < hit.charCount
                    } else {
                        promote = true
                    }
                } else {
                    promote = false
                }
            }

            let synth = Candidate(
                index: Candidate.typoCorrectionIndex - added,
                text: hit.text,
                comment: hit.reading
            )
            let insertAt: Int
            if promote {
                insertAt = 0
                promotedFirst = true
            } else if promotedFirst {
                insertAt = min(added, result.count)
            } else {
                insertAt = min(1 + added, result.count)
            }
            result.insert(synth, at: insertAt)
            added += 1
        }
        return result
    }

    func rank(
        _ candidates: [Candidate],
        locks: [T9LockedSegment],
        digits: String,
        context: Context = .sentenceStart,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        isCancelled: () -> Bool = { false },
        onFullPaths: (([Candidate]) -> Void)?
    ) -> [Candidate] {
        guard !isCancelled() else { return candidates }
        let first = candidates[0]
        let native = first.text.compactMap { byChar[$0] }
        let nativeIsKnownPhrase = knownPhrase(native[...])
        let nativeAllowsParticleUpgrade: Bool = {
            guard nativeIsKnownPhrase, native.count >= 2, let last = native.last,
                  let rule = Self.sentenceFinalParticles[last.pinyin],
                  !rule.accepted.contains(last.char) else { return false }
            let prefix = Array((context.letters + native.dropLast()).suffix(3))
            return data.withUnsafeBytes { bytes in
                !hasFrequentNonParticleCompoundEnding(
                    prefix: prefix,
                    tailPinyin: last.pinyin,
                    rule: rule,
                    table: bytes.bindMemory(to: UInt32.self),
                    words: bytes.bindMemory(to: UInt64.self)
                )
            }
        }()
        guard native.count == first.text.count, !nativeIsKnownPhrase || nativeAllowsParticleUpgrade else { return candidates }
        let locksKey = locks.map(\.pinyin).joined(separator: "'")
        let contextKey = (context.older << 13) ^ context.last
        let personalVersion = (freqSnapshot?.version ?? 0) &* 31 &+ (predSnapshot?.version ?? 0)
        let cacheKey = T9DecodeCache.DecodeKey(
            locksKey: locksKey,
            digits: digits,
            contextKey: contextKey,
            nativeText: first.text,
            personalVersion: personalVersion
        )

        let final: [Path]
        let baseline: Int
        if let cached = cache.lookup(cacheKey) {
            final = cached.paths
            baseline = cached.baseline
        } else {
            let graph = edges(locks: locks, digits: digits)
            guard !graph.isEmpty, !graph[0].isEmpty else { return candidates }
            let computed = data.withUnsafeBytes { bytes in
                let table = bytes.bindMemory(to: UInt32.self)
                let words = bytes.bindMemory(to: UInt64.self)
                let wordGraph = buildWordEdges(
                    locks: locks,
                    digits: digits,
                    charGraph: graph,
                    words: words,
                    freqSnapshot: freqSnapshot
                )
                return decode(
                    graph,
                    wordGraph: wordGraph,
                    native: native,
                    context: context,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot,
                    isCancelled: isCancelled,
                    table: table,
                    words: words
                )
            }
            guard !isCancelled() else { return candidates }
            final = computed.0
            baseline = computed.1
            cache.store(cacheKey, value: (final, baseline))
        }

        onFullPaths?(sentencePaths(final))
        guard let best = final.first else { return candidates }
        var ranked = candidates
        var added = 0
        var topSynthesizedPath: Path?
        for path in final {
            guard added < 3, path.score >= max(best.score, baseline) - 20 else { break }
            guard (3...24).contains(path.letters.count) else { continue }
            let text = String(path.letters.map(\.char))
            guard !ranked.contains(where: { $0.text == text }) else { continue }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            // Keep close calls and established multi-character phrases in Rime's order.
            let brokenStrong2 = breaksStrongTwoCharWord(native, replacement: text)
            let lengthSlack = max(0, native.count - 5) * tuning.lengthSlackPerChar
            let margin: Int
            if !nativeAllowsParticleUpgrade && breaksPhrase(native, replacement: text) {
                margin = tuning.marginPhrase + lengthSlack
            } else if !nativeAllowsParticleUpgrade && brokenStrong2 {
                margin = tuning.marginStrong2 + lengthSlack
            } else {
                margin = tuning.marginPlain + lengthSlack
            }
            let promote = added == 0 && path.score >= baseline + margin
            ranked.insert(Candidate(index: Candidate.sentenceIndex - added, text: text, comment: reading),
                          at: promote ? 0 : min(1 + added, ranked.count))
            if added == 0 && promote {
                topSynthesizedPath = path
            }
            added += 1
        }

        // Attach natural 2..4 char prefix partial-commit candidates derived from the winning sentence
        // so users can commit the front phrase of a long T9 sentence and continue decoding the rest.
        if let topPath = topSynthesizedPath, topPath.letters.count >= 4 {
            let prefixes = sentencePrefixCandidates(from: topPath, minPrefixLen: max(2, locks.count), existing: ranked)
            if !prefixes.isEmpty {
                let insertBase = min(1 + added, ranked.count)
                for (offset, pref) in prefixes.enumerated() {
                    ranked.insert(pref, at: min(insertBase + offset, ranked.count))
                }
            }
        }
        return ranked
    }

    private func sentencePrefixCandidates(from path: Path, minPrefixLen: Int, existing: [Candidate]) -> [Candidate] {
        let letters = path.letters
        let existingTexts = Set(existing.map(\.text))
        var candidates: [(text: String, reading: String, tier: Int, len: Int)] = []
        let maxPrefix = min(4, letters.count - 1)
        let lowerBound = max(2, minPrefixLen)
        guard maxPrefix >= lowerBound else { return [] }
        for len in lowerBound...maxPrefix {
            let slice = letters[0..<len]
            let text = String(slice.map(\.char))
            guard !existingTexts.contains(text) else { continue }
            let tier = phraseTier(text)
            guard tier >= 5 else { continue }
            let reading = slice.map(\.pinyin).joined(separator: " ")
            candidates.append((text, reading, tier, len))
        }
        // Prefer natural 2-3 char lead words with high frequency.
        candidates.sort { a, b in
            let scoreA = a.tier + (a.len == 2 ? 2 : (a.len == 3 ? 1 : 0))
            let scoreB = b.tier + (b.len == 2 ? 2 : (b.len == 3 ? 1 : 0))
            return scoreA > scoreB
        }
        return candidates.prefix(2).enumerated().map { idx, item in
            Candidate(index: Candidate.sentencePrefixIndex - idx, text: item.text, comment: item.reading)
        }
    }

    /// Selects up to 12 paths for SentenceRecall (on-device Transformer reranking),
    /// keeping Top-3 by score and then prioritizing structurally diverse hypotheses.
    private func sentencePaths(_ paths: [Path]) -> [Candidate] {
        var seen = Set<String>()
        var chosen: [(text: String, chars: [Character], reading: String)] = []
        var deferred: [(text: String, chars: [Character], reading: String)] = []

        for path in paths where (2...24).contains(path.letters.count) {
            let chars = path.letters.map(\.char)
            let text = String(chars)
            guard seen.insert(text).inserted else { continue }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            if chosen.count < 3 {
                chosen.append((text, chars, reading))
            } else {
                // Prefer paths that differ by at least 2 characters or length from already chosen paths.
                let isDiverse = chosen.allSatisfy { prev in
                    if prev.chars.count != chars.count { return true }
                    var diffs = 0
                    for (a, b) in zip(prev.chars, chars) where a != b {
                        diffs += 1
                        if diffs >= 2 { return true }
                    }
                    return false
                }
                if isDiverse && chosen.count < 12 {
                    chosen.append((text, chars, reading))
                } else {
                    deferred.append((text, chars, reading))
                }
            }
        }
        for item in deferred where chosen.count < 12 {
            chosen.append(item)
        }
        return chosen.enumerated().map { idx, item in
            Candidate(index: -9100 - idx, text: item.text, comment: item.reading)
        }
    }

    // Reuse the mobile lexicon and search budget. A matching T9 digit key alone
    // is insufficient for QWERTY, including for multi-character word edges.
    func singleMatches(_ text: String, code: String) -> Bool {
        text.count == 1 && byPinyin[code]?.contains(where: { $0.char == text.first }) == true
    }

    func exactPaths(_ code: String, first: Candidate, context: String) -> [Candidate] {
        let graph = edges(locks: [], digits: code, exactPinyin: true)
        guard graph.first?.isEmpty == false else { return [] }
        let raw = Array(code.utf8)
        let digits = T9PinyinSession.digits(for: code)
        guard digits.utf8.count == raw.count else { return [] }
        let native = first.text.compactMap { byChar[$0] }
        let history = self.context(from: context)
        return data.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt64.self)
            var wordGraph = buildWordEdges(locks: [], digits: digits, charGraph: graph, words: words)
            for i in graph.indices {
                wordGraph[i].removeAll { edge in
                    !edge.letters.map(\.pinyin).joined().utf8.elementsEqual(raw[i..<edge.end])
                }
            }
            let (paths, _) = decode(graph, wordGraph: wordGraph, native: native, context: history,
                                     table: bytes.bindMemory(to: UInt32.self), words: words)
            return sentencePaths(paths)
        }
    }

    private func nativeLexicalBonus(
        _ native: [Letter],
        contextLetters: [Letter] = [],
        contextWordKey: UInt64 = 0,
        personalWordBonus: (String) -> Int,
        personalTransitionBonus: (String, String) -> Int = { _, _ in 0 },
        table: UnsafeBufferPointer<UInt32>,
        words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        let n = native.count
        guard n >= 2 else { return 0 }
        var dp = Array(repeating: 0, count: n + 1)
        var dpWordKey = Array(repeating: UInt64(0), count: n + 1)
        dpWordKey[0] = contextWordKey
        for i in 0..<n {
            let singleID = native[i].id
            let singleWordBonus = (singleID <= 502 && dpWordKey[i] > 4095)
                ? wordBigramBonus(dpWordKey[i], UInt64(singleID), in: words)
                : 0
            if dp[i] + singleWordBonus >= dp[i + 1] {
                dp[i + 1] = dp[i] + singleWordBonus
                dpWordKey[i + 1] = singleID <= 502 ? UInt64(singleID) : 0
            }
            let maxLen = min(4, n - i)
            if maxLen >= 2 {
                var key = UInt64(native[i].id)
                for len in 2...maxLen {
                    key = (key << 12) | UInt64(native[i + len - 1].id)
                    let tier = phraseTier(key, in: words)
                    let wordText = String(native[i..<(i + len)].map(\.char))
                    let pWordBonus = personalWordBonus(wordText)
                    if tier >= 5 || pWordBonus > 0 {
                        // For 2-char spans, require real bigram cohesion (PMI >= 14) so cross-boundary
                        // function-char pairs (e.g. "你很" in "难你很可爱") don't inflate native baseline.
                        if len == 2, pWordBonus == 0, transition(table, 0, native[i].id, native[i + 1].id) < 14 {
                            continue
                        }
                        let lexical = (tier >= 7 ? (tier - tuning.lexicalTierBase) : 0) + pWordBonus
                        let bigram = wordBigramBonus(dpWordKey[i], key, in: words)
                        let prevText: String
                        if i > 0 {
                            prevText = String(native[max(0, i - 4)..<i].map(\.char))
                        } else {
                            prevText = String(contextLetters.suffix(4).map(\.char))
                        }
                        let pTrans = prevText.isEmpty ? 0 : personalTransitionBonus(prevText, wordText)
                        let total = dp[i] + lexical + bigram + pTrans
                        if total > dp[i + len] {
                            dp[i + len] = total
                            dpWordKey[i + len] = key
                        }
                    }
                }
            }
        }
        return dp[n]
    }

    private func breaksStrongTwoCharWord(_ native: [Letter], replacement: String) -> Bool {
        guard native.count >= 2 else { return false }
        return data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            for start in 0..<(native.count - 1) {
                let a = native[start]
                let b = native[start + 1]
                let key = (UInt64(a.id) << 12) | UInt64(b.id)
                if phraseTier(key, in: words) >= 8,
                   transition(table, 0, a.id, b.id) >= 16 {
                    let pair = String([a.char, b.char])
                    if !replacement.contains(pair) { return true }
                }
            }
            return false
        }
    }

    private func breaksPhrase(_ native: [Letter], replacement: String) -> Bool {
        for length in 3...min(5, native.count) {
            for start in 0...(native.count - length) {
                let slice = native[start..<(start + length)]
                if knownPhrase(slice), !replacement.contains(String(slice.map(\.char))) { return true }
            }
        }
        return false
    }
}


public extension Candidate {
    var isRecalledSentence: Bool { (-9111 ... -9100).contains(index) }
}

/// Only the winner may enter the visible menu. Keep the original objects for
/// selectable Rime entries (including their real indices and selection semantics).
public enum SentenceRecall {
    static func merge(_ visible: [Candidate], paths: [Candidate], covers: (Candidate) -> Bool) -> [Candidate] {
        guard let first = visible.first, !first.isT9Learned, !first.isT9Abbreviation, !first.isT9TypoCorrection,
              first.index >= 0 || first.isT9Sentence,
              covers(first) || paths.contains(where: { $0.text == first.text }) else { return [] }
        var result = [Candidate]()
        var seen = Set<String>()
        for item in [first] + paths + visible where (1...24).contains(item.text.unicodeScalars.count) {
            guard item.text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
                  !seen.contains(item.text), item == first || item.isRecalledSentence || covers(item) else { continue }
            seen.insert(item.text)
            if let existing = visible.first(where: { $0.text == item.text }) {
                // Never replace a partial Rime selection with a synthetic direct commit.
                guard existing == first || covers(existing) else { continue }
                result.append(existing)
            } else {
                result.append(item)
            }
            if result.count == 12 { break }
        }
        return result.first == first ? result : []
    }

    public static func pinyin(_ input: String, visible: [Candidate], context: String = "") -> [Candidate] {
        let code = input.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "ü", with: "v")
        guard let first = visible.first, first.index >= 0, (1...64).contains(code.utf8.count),
              code.utf8.allSatisfy({ (97...122).contains($0) }),
              let model = T9SentenceDecoder.shared else { return [] }
        let paths = first.text.count >= 2 ? model.exactPaths(code, first: first, context: context) : []
        return merge(visible, paths: paths) { item in
            guard item.index >= 0 else { return false }
            // Standard typo correction can change a syllable. Keep its original
            // first choice as a comparison baseline only, never as a challenger.
            if item == first, let length = paths.first?.text.count, item.text.count >= length { return true }
            if model.singleMatches(item.text, code: code) { return true }
            if paths.contains(where: { $0.text == item.text }) { return true }
            guard let comment = item.comment else { return false }
            return comment.split(separator: " ").count == item.text.count &&
                comment.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "ü", with: "v") == code
        }
    }
}

public extension T9PinyinSession {
    func sentencePool(visible: [Candidate], paths: [Candidate]) -> [Candidate] {
        guard !isEmpty, unlockedInput.last != "'" else { return [] }
        let chunks = unlockedInput.split(separator: "'")
        func covers(_ item: Candidate) -> Bool {
            guard let reading = item.comment, reading.split(separator: " ").count == item.text.count else { return false }
            return matchingReading(reading, for: chunks) != nil
        }
        return SentenceRecall.merge(visible, paths: paths.filter(covers), covers: covers)
    }
}
