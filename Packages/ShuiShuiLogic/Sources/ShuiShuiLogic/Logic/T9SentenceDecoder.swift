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
    public var initialPenalty: Int = -22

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

    var isT9Sentence: Bool { source == .t9Sentence }
    var isT9Abbreviation: Bool { source == .t9Abbreviation }
    var isT9SentencePrefix: Bool { source == .t9SentencePrefix }
    var isT9StandaloneFull: Bool { source == .t9StandaloneFull }
    var isT9FullSentence: Bool { source == .t9Sentence || source == .t9StandaloneFull }
    var isT9EmojiCandidate: Bool { source == .t9Emoji }
    var isT9TypoCorrection: Bool { source == .t9TypoCorrection }
    var isSentenceFinalParticle: Bool { source == .sentenceFinalParticle }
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
        decodingProfile: DecodingProfile = .daily,
        trailingInitialOnly: Bool = false,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        guard !isCancelled(),
              !candidates.isEmpty,
              unlockedInput.last != "'",
              lockedSegments.count <= 20,
              (3...76).contains(unlockedInput.utf8.count),
              candidates.first?.isT9Abbreviation != true,
              let model = T9SentenceDecoder.shared else { return candidates }
        let chunks = unlockedInput.split(separator: "'")
        // If the unlocked input is itself a valid full Mandarin syllable (e.g. `542` = jia/lia,
        // `5426` = jian/lian), never run mixed-initial decoding on top of it.
        if lockedSegments.isEmpty, chunks.count == 1, model.hasExactFullSyllable(for: unlockedInput) {
            return candidates
        }
        let context = model.context(from: precedingContext)
        // If the primary candidate is already a valid full-syllable reading, protect full-pinyin
        // users from mixed-initial hijacking unless the primary is genuinely fragmented gibberish.
        var hasValidFullPrimary = false
        if let first = candidates.first, let hint = first.comment,
           matchingReading(hint, for: chunks) != nil {
            hasValidFullPrimary = true
            if first.text.count == 1 || model.phraseTier(first.text) >= 1 {
                return candidates
            }
            if let score = model.phraseScore(first.text, context: context) {
                if score >= -38 * first.text.count {
                    return candidates
                }
                if first.text.count >= 4, score >= -48 * first.text.count,
                   model.wordCoverageRatio(of: first.text) >= 0.40 {
                    return candidates
                }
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
            decodingProfile: decodingProfile,
            trailingInitialOnly: trailingInitialOnly,
            isCancelled: isCancelled
        )
    }


    /// Pure-local replacement for Rime-probed `full_syllable + trailing_initial` abbreviations
    /// (e.g. `64648` -> `明天`, `5468` -> `今天`, `74366` -> `什么`, `966` -> `我们`, `34264` -> `电话`).
    /// Runs directly against `Mandarin.t9` with zero extra Rime `replaceComposition` round-trips.
    func mergingLocalAbbreviationCandidates(
        into candidates: [Candidate],
        precedingContext: String = "",
        personalFrequency: T9PersonalFrequencyStore? = nil,
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        decodingProfile: DecodingProfile = .daily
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
            decodingProfile: decodingProfile,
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
        personalFreqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        decodingProfile: DecodingProfile = .daily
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
            decodingProfile: decodingProfile,
            personalWordBonus: { freqSnap?.wordBonus(for: $0) ?? 0 }
        )
    }

    /// Lightweight T9 key-error tolerance covering adjacent-key mistaps (邻键误触)
    /// and adjacent digit transpositions (相邻键位错序).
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
              (4...76).contains(unlockedInput.count),
              unlockedInput.allSatisfy({ ("2"..."9").contains($0) }),
              lockedSegments.count <= 20,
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

internal final class T9DecodeCache: @unchecked Sendable {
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

    struct BeamCacheKey: Hashable {
        let locksKey: String
        let contextKey: Int
        let personalVersion: Int
        let width: Int
        let choiceLimit: Int
    }

    // Incremental word-graph prefix cache (4-slot LRU) for consecutive typing across exact & fuzzy modes.
    private struct WordGraphSlot {
        let locksKey: String
        let personalVersion: Int
        var digits: String
        var graph: [[T9SentenceDecoder.WordEdge]]
    }
    private var wordGraphSlots: [WordGraphSlot] = []
    private let maxWordGraphSlots = 4

    // Incremental Beam DP layer snapshot cache (4-slot LRU) for consecutive T9, 26-key & fuzzy DAG typing.
    private struct BeamSlot {
        let key: BeamCacheKey
        var digits: String
        var layers: [[T9SentenceDecoder.Path]]
    }
    private var beamSlots: [BeamSlot] = []
    private let maxBeamSlots = 4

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
        guard !digits.contains("'") else { return nil }
        for slot in wordGraphSlots {
            guard slot.locksKey == locksKey, slot.personalVersion == personalVersion,
                  !slot.digits.isEmpty, !slot.digits.contains("'"),
                  digits.hasPrefix(slot.digits) || slot.digits.hasPrefix(digits) else { continue }
            let shared = min(digits.count, slot.digits.count)
            if shared >= 4 {
                return (shared, slot.graph)
            }
        }
        return nil
    }

    func saveWordGraph(locksKey: String, digits: String, personalVersion: Int, graph: [[T9SentenceDecoder.WordEdge]]) {
        lock.lock()
        defer { lock.unlock() }
        guard !digits.contains("'") else { return }
        if let idx = wordGraphSlots.firstIndex(where: { $0.locksKey == locksKey && $0.personalVersion == personalVersion }) {
            wordGraphSlots.remove(at: idx)
        }
        wordGraphSlots.append(WordGraphSlot(locksKey: locksKey, personalVersion: personalVersion, digits: digits, graph: graph))
        if wordGraphSlots.count > maxWordGraphSlots {
            wordGraphSlots.removeFirst()
        }
    }

    func reusableBeamPrefix(
        key: BeamCacheKey,
        digits: String
    ) -> (sharedDigitsCount: Int, layers: [[T9SentenceDecoder.Path]])? {
        lock.lock()
        defer { lock.unlock() }
        guard !digits.contains("'") else { return nil }
        for slot in beamSlots where slot.key == key {
            guard !slot.digits.isEmpty, !slot.digits.contains("'"),
                  digits.count > slot.digits.count,
                  digits.hasPrefix(slot.digits),
                  slot.digits.count >= 8 else { continue }
            return (slot.digits.count, slot.layers)
        }
        return nil
    }

    func saveBeamLayers(
        key: BeamCacheKey,
        digits: String,
        layers: [[T9SentenceDecoder.Path]]
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard !digits.contains("'"), digits.count >= 6 else { return }
        if let idx = beamSlots.firstIndex(where: { $0.key == key }) {
            beamSlots.remove(at: idx)
        }
        beamSlots.append(BeamSlot(key: key, digits: digits, layers: layers))
        if beamSlots.count > maxBeamSlots {
            beamSlots.removeFirst()
        }
    }
}

private final class T9DecoderBox: @unchecked Sendable {
    private static let disableBundledGrammarEnv: Bool =
        ProcessInfo.processInfo.environment["SHUISHUI_DISABLE_BUNDLED_GRAMMAR"] == "1"
    private static let bundledMandarinURL: URL? =
        Bundle.logicResources.url(forResource: "Mandarin", withExtension: "t9")
    private static let bundledLiteGrammarURL: URL? =
        Bundle.logicResources.url(forResource: "WanxiangLite", withExtension: "gram")

    private let lock = NSLock()
    private var cached: T9SentenceDecoder?
    private var cachedSourceKey: String?
    private var cachedIsFull: Bool = false
    private var cachedTier: OfflineLexiconTier?
    private var cachedGen: Int = -1
    private var customMandarinURL: URL?
    private var cachedGrammar: WanxiangGrammar?
    private var cachedGrammarURL: URL?
    private var cachedGrammarSourceKey: String?
    private var cachedGrammarTier: OfflineLexiconTier?
    private var cachedGrammarGen: Int = -1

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
            cachedTier = nil
            cachedGen = -1
        }
        if cachedGrammarURL != grammarURL {
            cachedGrammar?.releaseMemory()
            cachedGrammar = nil
            cachedGrammarURL = grammarURL
            cachedGrammarSourceKey = nil
            cachedGrammarTier = nil
            cachedGrammarGen = -1
        }
        lock.unlock()

        if let grammarURL {
            let loaded = WanxiangGrammar(fileURL: grammarURL)
            lock.lock()
            if cachedGrammarURL == grammarURL {
                cachedGrammar = loaded
                cachedGrammarSourceKey = "custom:\(grammarURL.path)"
            }
            lock.unlock()
        }
    }

    func getGrammar() -> WanxiangGrammar? {
        lock.lock()
        if let overrideURL = cachedGrammarURL {
            let expectedKey = "custom:\(overrideURL.path)"
            if cachedGrammarSourceKey == expectedKey {
                let g = cachedGrammar
                lock.unlock()
                return (g?.isLoaded == true) ? g : nil
            }
            lock.unlock()
            let reloaded = WanxiangGrammar(fileURL: overrideURL)
            lock.lock()
            if cachedGrammarURL == overrideURL {
                cachedGrammar?.releaseMemory()
                cachedGrammar = reloaded
                cachedGrammarSourceKey = expectedKey
                lock.unlock()
                return (reloaded?.isLoaded == true) ? reloaded : nil
            }
            let current = cachedGrammar
            lock.unlock()
            return (current?.isLoaded == true) ? current : nil
        }
        let existingGrammar = cachedGrammar
        let existingSourceKey = cachedGrammarSourceKey
        let existingTier = cachedGrammarTier
        let existingGen = cachedGrammarGen
        lock.unlock()

        let prefs = PreferencesStore()
        let tier = prefs.offlineLexiconTier
        let gen = prefs.lexiconPackGeneration

        // Fast path: tier & generation unchanged -> return cached grammar with zero FileManager/Bundle syscalls.
        if existingSourceKey != nil && existingTier == tier && existingGen == gen {
            return (existingGrammar?.isLoaded == true) ? existingGrammar : nil
        }
        if existingSourceKey == "none" && existingTier == tier && existingGen == gen {
            return nil
        }

        let targetURL: URL?
        let sourceKey: String
        if tier == .full, let installedURL = OfflineLexiconPackLayout.installedWanxiangGrammarURL() {
            targetURL = installedURL
            sourceKey = "full:g\(gen):\(installedURL.path)"
        } else if !Self.disableBundledGrammarEnv, let bundledLiteURL = Self.bundledLiteGrammarURL {
            targetURL = bundledLiteURL
            sourceKey = "lite:bundled:\(bundledLiteURL.path)"
        } else {
            targetURL = nil
            sourceKey = "none"
        }

        lock.lock()
        if sourceKey == "none" {
            cachedGrammar?.releaseMemory()
            cachedGrammar = nil
            cachedGrammarSourceKey = "none"
            cachedGrammarTier = tier
            cachedGrammarGen = gen
            lock.unlock()
            return nil
        }
        if cachedGrammarSourceKey == sourceKey {
            cachedGrammarTier = tier
            cachedGrammarGen = gen
            let g = cachedGrammar
            lock.unlock()
            return (g?.isLoaded == true) ? g : nil
        }
        lock.unlock()

        guard let url = targetURL else { return nil }
        let reloaded = WanxiangGrammar(fileURL: url)
        lock.lock()
        if cachedGrammarURL == nil {
            cachedGrammar?.releaseMemory()
            cachedGrammar = reloaded
            cachedGrammarSourceKey = sourceKey
            cachedGrammarTier = tier
            cachedGrammarGen = gen
            lock.unlock()
            return (reloaded?.isLoaded == true) ? reloaded : nil
        }
        let current = cachedGrammar
        lock.unlock()
        return (current?.isLoaded == true) ? current : nil
    }

    func getOrLoad() -> T9SentenceDecoder? {
        lock.lock()
        if let overrideURL = customMandarinURL {
            let expectedKey = "custom:\(overrideURL.path)"
            if let cached, cachedSourceKey == expectedKey {
                lock.unlock()
                return cached
            }
            lock.unlock()
            guard let data = try? Data(contentsOf: overrideURL, options: .alwaysMapped),
                  let decoded = T9SentenceDecoder(data) else {
                return nil
            }
            lock.lock()
            defer { lock.unlock() }
            if customMandarinURL == overrideURL {
                cached = decoded
                cachedSourceKey = expectedKey
                cachedIsFull = true
            }
            return decoded
        }
        let existing = cached
        let existingTier = cachedTier
        let existingGen = cachedGen
        lock.unlock()

        let prefs = PreferencesStore()
        let tier = prefs.offlineLexiconTier
        let gen = prefs.lexiconPackGeneration

        // Fast path: tier & generation unchanged -> return cached decoder with zero FileManager/Bundle syscalls.
        if let existing, existingTier == tier && existingGen == gen {
            return existing
        }

        let targetURL: URL?
        let isFull: Bool
        let sourceKey: String
        let fullURL = (tier == .full) ? OfflineLexiconPackLayout.installedMandarinFullURL() : nil
        if let fullURL {
            targetURL = fullURL
            isFull = true
        } else {
            targetURL = Self.bundledMandarinURL
            isFull = false
        }
        guard let url = targetURL else { return nil }
        sourceKey = "\(isFull ? "full" : "lite"):g\(gen):\(url.path)"

        lock.lock()
        if let cached, cachedSourceKey == sourceKey {
            cachedTier = tier
            cachedGen = gen
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
              let decoded = T9SentenceDecoder(data) else {
            // Fall back to bundled lite Mandarin.t9 if the downloaded full file is unreadable.
            if isFull,
               let fallbackURL = Self.bundledMandarinURL,
               let fallbackData = try? Data(contentsOf: fallbackURL, options: .alwaysMapped),
               let fallbackDecoded = T9SentenceDecoder(fallbackData) {
                lock.lock()
                defer { lock.unlock() }
                cached = fallbackDecoded
                cachedSourceKey = "lite:fallback:\(fallbackURL.path)"
                cachedIsFull = false
                cachedTier = tier
                cachedGen = gen
                return fallbackDecoded
            }
            return nil
        }

        lock.lock()
        defer { lock.unlock() }
        cached = decoded
        cachedSourceKey = sourceKey
        cachedIsFull = isFull
        cachedTier = tier
        cachedGen = gen
        return decoded
    }

    func release() {
        lock.lock()
        cached = nil
        cachedSourceKey = nil
        cachedIsFull = false
        cachedTier = nil
        cachedGen = -1
        cachedGrammar?.releaseMemory()
        cachedGrammar = nil
        cachedGrammarSourceKey = nil
        cachedGrammarTier = nil
        cachedGrammarGen = -1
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
        releaseFuzzyTables()
    }

    static func releaseFuzzyTables() {
        T9FuzzyTables.releaseMemory()
        releasePinyin26FuzzyTables()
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

    private final class InitialLetterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: [String: [Letter]]?

        func getOrBuild(_ builder: () -> [String: [Letter]]) -> [String: [Letter]] {
            lock.lock()
            if let existing = cached {
                lock.unlock()
                return existing
            }
            lock.unlock()
            let built = builder()
            lock.lock()
            if let existing = cached {
                lock.unlock()
                return existing
            }
            cached = built
            lock.unlock()
            return built
        }
    }

    internal let data: Data
    private let tuning = T9DecoderTuning.default
    internal let cache = T9DecodeCache()
    private let abbrevIndexBox = AbbreviationIndexBox()
    private let initialLetterBox = InitialLetterBox()
    private let isWeightedPhrases: Bool
    private let phraseStartU64: Int
    private let phraseCount: Int
    private let latticeStartU64: Int
    internal let latticeCount: Int
    private let wordBigramStartU64: Int
    private let wordBigramCount: Int
    private let abbrevStartU64: Int
    private let abbrevCount: Int
    private let p26AbbrevStartU64: Int
    internal let p26AbbrevCount: Int
    private let offsets: [Int]
    private let bigramEndOffsets: [Int]
    private let phrase2Offsets: [Int32]
    private let phrase3Offsets: [Int32]
    private let phrase4Offsets: [Int32]
    private let phrase5Offsets: [Int32]
    private let records: Int
    internal var byIDAndDigits: [[(digits: String, letter: Letter)]]
    internal var byIDAllPinyins: [[Letter]]
    internal var byChar = [Character: Letter]()
    internal var byID: [Letter?]
    internal var byDigits = [String: [Letter]]()
    internal var digitSyllableCount = [String: Int]()
    internal var byPinyin = [String: [Letter]]()
    internal var byInitialDigit = [Character: [Letter]]()
    internal var byInitialLetter: [String: [Letter]] {
        initialLetterBox.getOrBuild {
            var initialLetterBest = [String: [Int: Letter]]()
            initialLetterBest.reserveCapacity(30)
            for (py, list) in byPinyin {
                guard let firstChar = py.first else { continue }
                let keys: [String]
                if py.hasPrefix("zh") {
                    keys = ["z", "zh"]
                } else if py.hasPrefix("ch") {
                    keys = ["c", "ch"]
                } else if py.hasPrefix("sh") {
                    keys = ["s", "sh"]
                } else {
                    keys = [String(firstChar)]
                }
                for k in keys {
                    var bucket = initialLetterBest[k] ?? [:]
                    for letter in list.prefix(12) {
                        if let existing = bucket[letter.id] {
                            if letter.prior > existing.prior { bucket[letter.id] = letter }
                        } else {
                            bucket[letter.id] = letter
                        }
                    }
                    initialLetterBest[k] = bucket
                }
            }
            var result = [String: [Letter]]()
            result.reserveCapacity(initialLetterBest.count)
            for (k, bucket) in initialLetterBest {
                result[k] = Array(bucket.values.sorted { $0.prior > $1.prior }.prefix(32))
            }
            return result
        }
    }

    // Scripts/build_t9.py writes little-endian records (T9C6 p26-native-abbrev, T9C5 exact-abbrev+word-bigram, T9C4 word-bigram, T9C3 word-lattice, T9C2 weighted phrases, or legacy T9C1).
    fileprivate init?(_ data: Data) {
        let isV6 = data.count >= 32 && data.prefix(4).elementsEqual("T9C6".utf8)
        let isV5 = data.count >= 32 && data.prefix(4).elementsEqual("T9C5".utf8)
        let isV4 = data.count >= 24 && data.prefix(4).elementsEqual("T9C4".utf8)
        let isV3 = data.count >= 24 && data.prefix(4).elementsEqual("T9C3".utf8)
        let isV2 = data.count >= 16 && data.prefix(4).elementsEqual("T9C2".utf8)
        let isV1 = data.count >= 16 && data.prefix(4).elementsEqual("T9C1".utf8)
        guard isV6 || isV5 || isV4 || isV3 || isV2 || isV1 else { return nil }
        isWeightedPhrases = isV6 || isV5 || isV4 || isV3 || isV2
        let hasExtendedHeader = isV6 || isV5 || isV4 || isV3
        let headerBytes = (isV6 || isV5) ? 32 : (hasExtendedHeader ? 24 : 16)
        let header = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self).prefix(headerBytes / 4)) }
        phraseStartU64 = headerBytes / 8
        phraseCount = Int(header[1])
        let recordCount = Int(header[2])
        let textLen = Int(header[3])
        let latticeEntries = hasExtendedHeader ? Int(header[4]) : 0
        let bigramEntries = (isV6 || isV5 || isV4) ? Int(header[5]) : 0
        let abbrevEntries = (isV6 || isV5) ? Int(header[6]) : 0
        let p26AbbrevEntries = isV6 ? Int(header[7]) : 0
        let start = headerBytes + 8 * phraseCount
        let end = start + 4097 * 4
        let alphabet = end + recordCount * 4
        let textEnd = alphabet + textLen
        let paddedTextEnd = hasExtendedHeader ? ((textEnd + 7) & ~7) : textEnd
        let expectedSize = paddedTextEnd + latticeEntries * 16 + bigramEntries * 8 + abbrevEntries * 16 + p26AbbrevEntries * 16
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
        self.p26AbbrevStartU64 = self.abbrevStartU64 + abbrevEntries * 2
        self.p26AbbrevCount = p26AbbrevEntries
        offsets = bounds
        records = end / 4

        // Precompute per-char bigram/trigram split offset (older == 0 vs older > 0) in ~0.15ms,
        // shrinking bigram searches by ~3.4x (5-15x on high-frequency characters).
        var biEnds = [Int](repeating: 0, count: 4096)
        data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let recBase = end / 4
            for prev in 0..<4096 {
                var lo = bounds[prev]
                var hi = bounds[prev + 1]
                while lo < hi {
                    let mid = (lo &+ hi) >> 1
                    if (table[recBase &+ mid] >> 20) == 0 {
                        lo = mid &+ 1
                    } else {
                        hi = mid
                    }
                }
                biEnds[prev] = lo
            }
        }
        bigramEndOffsets = biEnds

        // Precompute 4 compact first-char offset tables (4 * 4097 * 4B = 64 KB) for O(1)-bucket
        // phraseTier lookups (shrinks binary search from 246k entries to ~18 entries in 1-2 cache lines).
        var p2 = [Int32](repeating: Int32(phraseStartU64), count: 4097)
        var p3 = [Int32](repeating: Int32(phraseStartU64), count: 4097)
        var p4 = [Int32](repeating: Int32(phraseStartU64), count: 4097)
        var p5 = [Int32](repeating: Int32(phraseStartU64), count: 4097)
        let pStart = phraseStartU64
        let pCount = phraseCount
        let pEnd = pStart + pCount
        let weighted = isWeightedPhrases
        data.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt64.self)
            guard let base = words.baseAddress, pCount > 0 else { return }
            @inline(__always)
            func phraseKey(_ idx: Int) -> UInt64 {
                weighted ? (base[idx] >> 4) : base[idx]
            }
            func lowerBound(_ threshold: UInt64) -> Int {
                var lo = pStart, hi = pEnd
                while lo < hi {
                    let mid = (lo &+ hi) >> 1
                    if phraseKey(mid) < threshold { lo = mid &+ 1 } else { hi = mid }
                }
                return lo
            }
            let s3 = lowerBound(UInt64(1) << 24)
            let s4 = lowerBound(UInt64(1) << 36)
            let s5 = lowerBound(UInt64(1) << 48)
            func fillBuckets(_ arr: inout [Int32], start: Int, end: Int, shift: Int) {
                var cur = start
                for c in 0..<4096 {
                    arr[c] = Int32(cur)
                    while cur < end && Int((phraseKey(cur) >> shift) & 0xFFF) <= c {
                        cur &+= 1
                    }
                }
                arr[4096] = Int32(end)
            }
            fillBuckets(&p2, start: pStart, end: s3, shift: 12)
            fillBuckets(&p3, start: s3, end: s4, shift: 24)
            fillBuckets(&p4, start: s4, end: s5, shift: 36)
            fillBuckets(&p5, start: s5, end: pEnd, shift: 48)
        }
        phrase2Offsets = p2
        phrase3Offsets = p3
        phrase4Offsets = p4
        phrase5Offsets = p5

        byChar.reserveCapacity(4096)
        byID = Array(repeating: nil, count: 4096)
        byIDAndDigits = Array(repeating: [], count: 4096)
        byIDAllPinyins = Array(repeating: [], count: 4096)
        byDigits.reserveCapacity(260)
        byPinyin.reserveCapacity(440)
        byInitialDigit.reserveCapacity(8)

        let asciiDigitMap: [Character?] = [
            "2","2","2", "3","3","3", "4","4","4", "5","5","5", "6","6","6",
            "7","7","7","7", "8","8","8", "9","9","9","9"
        ]
        var pinyinToDigitsCache = [String: String]()
        pinyinToDigitsCache.reserveCapacity(440)

        let parseOK: Bool = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var pos = alphabet
            while pos < textEnd {
                // Skip empty lines if any
                if base[pos] == 10 { pos += 1; continue }
                // 1. Parse id (ASCII digits)
                var id = 0
                var idDigits = 0
                while pos < textEnd {
                    let b = base[pos]
                    if b >= 48 && b <= 57 {
                        id = id &* 10 &+ Int(b - 48)
                        idDigits += 1
                        pos += 1
                    } else {
                        break
                    }
                }
                guard idDigits > 0, (3..<4096).contains(id), pos < textEnd, base[pos] == 32 else { return false }
                pos += 1

                // 2. Parse single UTF-8 character up to next space
                let charStart = pos
                while pos < textEnd && base[pos] != 32 { pos += 1 }
                guard pos > charStart, pos < textEnd, base[pos] == 32 else { return false }
                let charSlice = UnsafeBufferPointer(start: base + charStart, count: pos - charStart)
                guard let char = String(decoding: charSlice, as: UTF8.self).first else { return false }
                pos += 1

                // 3. Parse ASCII pinyin up to next space
                let pyStart = pos
                while pos < textEnd && base[pos] != 32 { pos += 1 }
                guard pos > pyStart, pos < textEnd, base[pos] == 32 else { return false }
                let pySlice = UnsafeBufferPointer(start: base + pyStart, count: pos - pyStart)
                let pinyin = String(decoding: pySlice, as: UTF8.self)
                let firstByte = base[pyStart]
                pos += 1

                // 4. Parse signed integer prior up to '\n' or end
                var neg = false
                if pos < textEnd && base[pos] == 45 {
                    neg = true
                    pos += 1
                }
                var prior = 0
                var priorDigits = 0
                while pos < textEnd {
                    let b = base[pos]
                    if b >= 48 && b <= 57 {
                        prior = prior &* 10 &+ Int(b - 48)
                        priorDigits += 1
                        pos += 1
                    } else {
                        break
                    }
                }
                guard priorDigits > 0 else { return false }
                if neg { prior = -prior }
                if pos < textEnd {
                    guard base[pos] == 10 else { return false }
                    pos += 1
                }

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
                if let existingIdx = byIDAndDigits[id].firstIndex(where: { $0.digits == d }) {
                    if prior > byIDAndDigits[id][existingIdx].letter.prior {
                        byIDAndDigits[id][existingIdx].letter = letter
                    }
                } else {
                    byIDAndDigits[id].append((d, letter))
                }
                byDigits[d, default: []].append(letter)
                byPinyin[pinyin, default: []].append(letter)
                byIDAllPinyins[id].append(letter)
                if firstByte >= 97 && firstByte <= 122,
                   let digit = asciiDigitMap[Int(firstByte - 97)] {
                    byInitialDigit[digit, default: []].append(letter)
                }
            }
            return true
        }
        guard parseOK else { return nil }

        for id in 3..<4096 where byIDAllPinyins[id].count > 1 {
            byIDAllPinyins[id].sort { $0.prior > $1.prior }
        }
        for key in byDigits.keys {
            if var list = byDigits[key] {
                for idx in list.indices {
                    if let primary = byID[list[idx].id], list[idx].prior <= primary.prior - 10 {
                        list[idx].isRareReading = true
                    }
                }
                list.sort { $0.prior > $1.prior }
                byDigits[key] = list
                var distinctSyllables = Set<String>()
                for item in list {
                    distinctSyllables.insert(item.pinyin)
                }
                digitSyllableCount[key] = max(1, distinctSyllables.count)
            }
        }
        for key in byPinyin.keys {
            if var list = byPinyin[key] {
                for idx in list.indices {
                    if let primary = byID[list[idx].id], list[idx].prior <= primary.prior - 10 {
                        list[idx].isRareReading = true
                    }
                }
                list.sort { $0.prior > $1.prior }
                byPinyin[key] = list
            }
        }
        for key in byInitialDigit.keys {
            if var list = byInitialDigit[key] {
                for idx in list.indices {
                    if let primary = byID[list[idx].id], list[idx].prior <= primary.prior - 10 {
                        list[idx].isRareReading = true
                    }
                }
                list.sort { $0.prior > $1.prior }
                if list.count > 36 {
                    list.removeSubrange(36..<list.count)
                }
                byInitialDigit[key] = list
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

    /// Interpolation + clamped-window binary search on the mmap'd T9C4 word-bigram table for (prevWordKey, nextWordKey).
    /// Because `targetHash` is a uniformly distributed 58-bit splitmix64 hash, 1-step interpolation lands
    /// within ±2048 entries >99.98% of the time, cutting L3-miss probes nearly in half with zero extra RAM.
    @inline(__always)
    internal func wordBigramBonus(
        _ prevWordKey: UInt64,
        _ nextWordKey: UInt64,
        in words: UnsafeBufferPointer<UInt64>
    ) -> Int {
        guard wordBigramCount > 0, prevWordKey != 0, nextWordKey != 0, tuning.wordBigramScale > 0,
              let base = words.baseAddress else { return 0 }
        let targetHash = Self.hashWordPair58(prevWordKey, nextWordKey)
        let start = wordBigramStartU64
        let count = wordBigramCount
        let (hiMul, loMul) = targetHash.multipliedFullWidth(by: UInt64(count))
        var est = Int((hiMul << 6) | (loMul >> 58))
        if est >= count { est = count &- 1 }
        let estEntry = base[start &+ est]
        let estHash = estEntry >> 6
        if estHash == targetHash {
            let rawBonus = Int(estEntry & 0x3F)
            return (rawBonus * tuning.wordBigramScale) / 16
        }
        var low: Int
        var high: Int
        if estHash < targetHash {
            low = est &+ 1
            let bound = est &+ 2048
            if bound < count && (base[start &+ bound] >> 6) >= targetHash {
                high = bound &+ 1
            } else {
                high = count
            }
        } else {
            high = est
            let bound = est &- 2048
            if bound > 0 && (base[start &+ bound] >> 6) <= targetHash {
                low = bound
            } else {
                low = 0
            }
        }
        while low < high {
            let mid = (low &+ high) >> 1
            if (base[start &+ mid] >> 6) < targetHash {
                low = mid &+ 1
            } else {
                high = mid
            }
        }
        if low < count {
            let entry = base[start &+ low]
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
    /// Uses precomputed 4096-bucket first-character offsets to shrink search to ~1–2 cache lines.
    @inline(__always)
    private func phraseTier(_ key: UInt64, in words: UnsafeBufferPointer<UInt64>) -> Int {
        guard let base = words.baseAddress else { return 0 }
        let lowIdx: Int
        let highIdx: Int
        if key < (UInt64(1) << 24) {
            let c = Int((key >> 12) & 0xFFF)
            lowIdx = Int(phrase2Offsets[c])
            highIdx = Int(phrase2Offsets[c &+ 1])
        } else if key < (UInt64(1) << 36) {
            let c = Int((key >> 24) & 0xFFF)
            lowIdx = Int(phrase3Offsets[c])
            highIdx = Int(phrase3Offsets[c &+ 1])
        } else if key < (UInt64(1) << 48) {
            let c = Int((key >> 36) & 0xFFF)
            lowIdx = Int(phrase4Offsets[c])
            highIdx = Int(phrase4Offsets[c &+ 1])
        } else {
            let c = Int((key >> 48) & 0xFFF)
            lowIdx = Int(phrase5Offsets[c])
            highIdx = Int(phrase5Offsets[c &+ 1])
        }
        if lowIdx >= highIdx { return 0 }
        var low = lowIdx
        var high = highIdx
        if isWeightedPhrases {
            while low < high {
                let mid = (low &+ high) >> 1
                if (base[mid] >> 4) < key { low = mid &+ 1 } else { high = mid }
            }
            if low < highIdx {
                let entry = base[low]
                if (entry >> 4) == key {
                    return Int(entry & 0xF)
                }
            }
            return 0
        }
        while low < high {
            let mid = (low &+ high) >> 1
            if base[mid] < key { low = mid &+ 1 } else { high = mid }
        }
        return (low < highIdx && base[low] == key) ? 6 : 0
    }

    struct WordEdge {
        let end: Int
        let letters: [Letter]
        let tier: Int
        let wordKey: UInt64
        var freq16: UInt16 = 0
        var penalty: Int = 0
        var initialCount: Int = 0
        var editCount: Int = 0
    }

    internal struct P26AbbrevRawEntry {
        let ids: [Int]
        let priority: Int
    }

    @inline(__always)
    internal static func encodeP26InitialKey(_ initials: [UInt8]) -> UInt64? {
        let n = initials.count
        guard (2...4).contains(n) else { return nil }
        var packed: UInt64 = 0
        for b in initials {
            guard b >= 97 && b <= 122 else { return nil }
            packed = (packed << 5) | UInt64(b - 97)
        }
        return (UInt64(n) << 60) | packed
    }

    /// Binary-searches the mmap'd T9C6 26-key collision-free initial-keyed word index (2..4 chars).
    /// Returns raw char ID arrays and priorities ordered by frequency descending.
    internal func lookupP26NativeAbbrevs(
        initials: [UInt8],
        in words: UnsafeBufferPointer<UInt64>,
        limit: Int = 32
    ) -> [P26AbbrevRawEntry] {
        guard p26AbbrevCount > 0, let p26Key = Self.encodeP26InitialKey(initials) else { return [] }
        let expectedCount = initials.count
        var low = 0, high = p26AbbrevCount
        while low < high {
            let mid = (low + high) / 2
            if words[p26AbbrevStartU64 + mid * 2] < p26Key {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var results: [P26AbbrevRawEntry] = []
        var idx = low
        while idx < p26AbbrevCount && results.count < limit {
            let base = p26AbbrevStartU64 + idx * 2
            guard words[base] == p26Key else { break }
            let payload = words[base + 1]
            let priority = Int(payload & 0xFF)
            let charCount = Int((payload >> 8) & 0xFF)
            if charCount == expectedCount {
                var key = payload >> 16
                var ids = Array(repeating: 0, count: charCount)
                for pos in stride(from: charCount - 1, through: 0, by: -1) {
                    ids[pos] = Int(key & 0xFFF)
                    key >>= 12
                }
                results.append(P26AbbrevRawEntry(ids: ids, priority: priority))
            }
            idx += 1
        }
        return results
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
                        let readings = byIDAndDigits[cid]
                        if !readings.isEmpty {
                            var bestPrior = Int.min
                            for (d, letter) in readings {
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

    /// Encodes a lowercase ASCII pinyin substring directly into the 3-bit-per-letter lattice bucket key
    /// without allocating an intermediate T9 digit string.
    internal static func encodePinyinKey(_ slice: Substring, minLen: Int = 3) -> UInt64? {
        let count = slice.utf8.count
        guard (minLen...19).contains(count) else { return nil }
        var packed: UInt64 = 0
        for byte in slice.utf8 {
            let d: UInt64
            switch byte {
            case 97...99: d = 0    // a b c
            case 100...102: d = 1  // d e f
            case 103...105: d = 2  // g h i
            case 106...108: d = 3  // j k l
            case 109...111: d = 4  // m n o
            case 112...115: d = 5  // p q r s
            case 116...118: d = 6  // t u v
            case 119...122: d = 7  // w x y z
            default: return nil
            }
            packed = (packed << 3) | d
        }
        return (UInt64(count) << 57) | packed
    }

    /// Fast byte-level ASCII prefix check for pinyin/digit matching (bypasses Unicode NFC normalization).
    @inline(__always)
    private static func utf8StartsWith(_ haystack: Substring.UTF8View, _ needle: String.UTF8View) -> Substring.UTF8View.Index? {
        var hIdx = haystack.startIndex
        let hEnd = haystack.endIndex
        for b in needle {
            if hIdx == hEnd || haystack[hIdx] != b { return nil }
            haystack.formIndex(after: &hIdx)
        }
        return hIdx
    }

    /// Resolves exact per-character `Letter` readings for up to 4 char IDs so their concatenated T9 digits
    /// match `targetDigits` byte-for-byte without allocating an intermediate `[Int]` array.
    private func matchLetters(
        _ id0: Int, _ id1: Int, _ id2: Int, _ id3: Int,
        count: Int,
        targetDigits: Substring
    ) -> [Letter]? {
        var resolved: [Letter] = []
        resolved.reserveCapacity(count)
        let utf8 = targetDigits.utf8
        @inline(__always)
        func charID(_ i: Int) -> Int {
            switch i {
            case 0: return id0
            case 1: return id1
            case 2: return id2
            default: return id3
            }
        }
        func dfs(_ idx: Int, _ start: Substring.UTF8View.Index, _ remBytes: Int) -> Bool {
            if idx == count { return remBytes == 0 }
            let readings = byIDAndDigits[charID(idx)]
            guard !readings.isEmpty else { return false }
            let remainingChars = count - idx - 1
            for (d, letter) in readings {
                let dLen = d.utf8.count
                guard dLen > 0, remBytes - dLen >= remainingChars,
                      let nextStart = Self.utf8StartsWith(utf8[start...], d.utf8) else { continue }
                resolved.append(letter)
                if dfs(idx + 1, nextStart, remBytes - dLen) {
                    return true
                }
                resolved.removeLast()
            }
            return false
        }
        return dfs(0, utf8.startIndex, utf8.count) ? resolved : nil
    }

    private func matchLetters(ids: [Int], targetDigits: Substring) -> [Letter]? {
        var resolved: [Letter] = []
        resolved.reserveCapacity(ids.count)
        let utf8 = targetDigits.utf8
        func dfs(_ idx: Int, _ start: Substring.UTF8View.Index, _ remBytes: Int) -> Bool {
            if idx == ids.count { return remBytes == 0 }
            let readings = byIDAndDigits[ids[idx]]
            guard !readings.isEmpty else { return false }
            let remainingChars = ids.count - idx - 1
            for (d, letter) in readings {
                let dLen = d.utf8.count
                guard dLen > 0, remBytes - dLen >= remainingChars,
                      let nextStart = Self.utf8StartsWith(utf8[start...], d.utf8) else { continue }
                resolved.append(letter)
                if dfs(idx + 1, nextStart, remBytes - dLen) {
                    return true
                }
                resolved.removeLast()
            }
            return false
        }
        return dfs(0, utf8.startIndex, utf8.count) ? resolved : nil
    }

    /// Resolves exact per-character `Letter` readings for up to 4 char IDs so their concatenated exact pinyin
    /// matches `targetPinyin` byte-for-byte without allocating intermediate strings or `[Int]` arrays.
    private func matchExactPinyin(
        _ id0: Int, _ id1: Int, _ id2: Int, _ id3: Int,
        count: Int,
        targetPinyin: Substring
    ) -> [Letter]? {
        var resolved: [Letter] = []
        resolved.reserveCapacity(count)
        let utf8 = targetPinyin.utf8
        @inline(__always)
        func charID(_ i: Int) -> Int {
            switch i {
            case 0: return id0
            case 1: return id1
            case 2: return id2
            default: return id3
            }
        }
        func dfs(_ idx: Int, _ start: Substring.UTF8View.Index, _ remBytes: Int) -> Bool {
            if idx == count { return remBytes == 0 }
            let readings = byIDAllPinyins[charID(idx)]
            guard !readings.isEmpty else { return false }
            let remainingChars = count - idx - 1
            for letter in readings {
                let pyUTF8 = letter.pinyin.utf8
                let pyLen = pyUTF8.count
                guard pyLen > 0, remBytes - pyLen >= remainingChars,
                      let nextStart = Self.utf8StartsWith(utf8[start...], pyUTF8) else { continue }
                resolved.append(letter)
                if dfs(idx + 1, nextStart, remBytes - pyLen) {
                    return true
                }
                resolved.removeLast()
            }
            return false
        }
        return dfs(0, utf8.startIndex, utf8.count) ? resolved : nil
    }

    /// Binary-searches the mmap'd T9C3 word-lattice index for multi-character words matching `digitKey`,
    /// scanning the full T9 collision bucket and returning only words whose exact pinyin matches `exactPinyin`.
    /// Prevents 26-key exact words from being truncated by unrelated T9 homographs.
    internal func lookupExactPinyinWordLattice(
        _ digitKey: UInt64,
        exactPinyin: Substring,
        in words: UnsafeBufferPointer<UInt64>,
        limit: Int = 12
    ) -> [(letters: [Letter], tier: Int)] {
        guard latticeCount > 0, let base = words.baseAddress else { return [] }
        let start = latticeStartU64
        var low = 0, high = latticeCount
        while low < high {
            let mid = (low &+ high) >> 1
            if base[start &+ (mid &* 2)] < digitKey {
                low = mid &+ 1
            } else {
                high = mid
            }
        }
        var results: [(letters: [Letter], tier: Int)] = []
        results.reserveCapacity(min(limit, 8))
        var idx = low
        while idx < latticeCount && results.count < limit {
            let entryOff = start &+ (idx &* 2)
            guard base[entryOff] == digitKey else { break }
            let payload = base[entryOff &+ 1]
            let tier = Int(payload & 0xFF)
            let charCount = Int((payload >> 8) & 0xFF)
            if (2...4).contains(charCount) {
                let key = payload >> 16
                let id0: Int, id1: Int, id2: Int, id3: Int
                switch charCount {
                case 2:
                    id0 = Int((key >> 12) & 0xFFF)
                    id1 = Int(key & 0xFFF)
                    id2 = 0; id3 = 0
                case 3:
                    id0 = Int((key >> 24) & 0xFFF)
                    id1 = Int((key >> 12) & 0xFFF)
                    id2 = Int(key & 0xFFF)
                    id3 = 0
                default:
                    id0 = Int((key >> 36) & 0xFFF)
                    id1 = Int((key >> 24) & 0xFFF)
                    id2 = Int((key >> 12) & 0xFFF)
                    id3 = Int(key & 0xFFF)
                }
                if let letters = matchExactPinyin(id0, id1, id2, id3, count: charCount, targetPinyin: exactPinyin) {
                    results.append((letters, tier))
                }
            }
            idx &+= 1
        }
        return results
    }

    /// Binary-searches the mmap'd T9C3 word-lattice index for multi-character words matching `digitKey`.
    internal func lookupWordLattice(
        _ digitKey: UInt64,
        digitsSlice: Substring,
        in words: UnsafeBufferPointer<UInt64>,
        limit: Int = 6
    ) -> [(letters: [Letter], tier: Int)] {
        guard latticeCount > 0, let base = words.baseAddress else { return [] }
        let start = latticeStartU64
        var low = 0, high = latticeCount
        while low < high {
            let mid = (low &+ high) >> 1
            if base[start &+ (mid &* 2)] < digitKey {
                low = mid &+ 1
            } else {
                high = mid
            }
        }
        var results: [(letters: [Letter], tier: Int)] = []
        var idx = low
        while idx < latticeCount && results.count < limit {
            let entryOff = start &+ (idx &* 2)
            guard base[entryOff] == digitKey else { break }
            let payload = base[entryOff &+ 1]
            let tier = Int(payload & 0xFF)
            let charCount = Int((payload >> 8) & 0xFF)
            if (2...4).contains(charCount) {
                let key = payload >> 16
                let id0: Int, id1: Int, id2: Int, id3: Int
                switch charCount {
                case 2:
                    id0 = Int((key >> 12) & 0xFFF)
                    id1 = Int(key & 0xFFF)
                    id2 = 0; id3 = 0
                case 3:
                    id0 = Int((key >> 24) & 0xFFF)
                    id1 = Int((key >> 12) & 0xFFF)
                    id2 = Int(key & 0xFFF)
                    id3 = 0
                default:
                    id0 = Int((key >> 36) & 0xFFF)
                    id1 = Int((key >> 24) & 0xFFF)
                    id2 = Int((key >> 12) & 0xFFF)
                    id3 = Int(key & 0xFFF)
                }
                if let letters = matchLetters(id0, id1, id2, id3, count: charCount, targetDigits: digitsSlice) {
                    results.append((letters, tier))
                }
            }
            idx &+= 1
        }
        return results
    }

    /// Decodes a packed T9 lattice key back into its ASCII digit string (`2-9`).
    internal static func decodeDigitKey(_ key: UInt64) -> String {
        let count = Int(key >> 57)
        guard (1...19).contains(count) else { return "" }
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for k in 0..<count {
            let shift = (count - 1 - k) * 3
            let d = UInt8((key >> shift) & 0x7)
            bytes.append(50 &+ d) // '2'...'9'
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Word-level trailing-prefix completion lookup against the mmap'd T9C3 word-lattice index.
    /// Searches strictly longer keys (`prefixLen + 1 ... min(19, prefixLen + 4)`) that start with
    /// `prefixDigits`, used for word-level completion without letting trailing prefixes hijack
    /// exact full-syllable sentence decoding.
    internal func lookupWordLatticePrefix(
        prefixDigits: Substring,
        in words: UnsafeBufferPointer<UInt64>,
        minTier: Int = 5,
        limit: Int = 6
    ) -> [(letters: [Letter], tier: Int, fullDigitLength: Int)] {
        let prefixLen = prefixDigits.utf8.count
        guard latticeCount > 0, let base = words.baseAddress,
              (3...15).contains(prefixLen), limit > 0 else { return [] }
        var prefixPacked: UInt64 = 0
        for byte in prefixDigits.utf8 {
            guard byte >= 50 && byte <= 57 else { return [] }
            prefixPacked = (prefixPacked << 3) | UInt64(byte - 50)
        }
        let start = latticeStartU64
        let maxTargetLen = min(19, prefixLen + 4)
        var candidates: [(letters: [Letter], tier: Int, fullDigitLength: Int)] = []
        candidates.reserveCapacity(limit * 2)
        var seen = Set<String>()

        for targetLen in (prefixLen + 1)...maxTargetLen {
            let shift = (targetLen - prefixLen) * 3
            let lowKey = (UInt64(targetLen) << 57) | (prefixPacked << shift)
            let highKey = (UInt64(targetLen) << 57) | ((prefixPacked &+ 1) << shift)
            var low = 0, high = latticeCount
            while low < high {
                let mid = (low &+ high) >> 1
                if base[start &+ (mid &* 2)] < lowKey {
                    low = mid &+ 1
                } else {
                    high = mid
                }
            }
            var idx = low
            var scanned = 0
            while idx < latticeCount && scanned < 64 {
                let entryOff = start &+ (idx &* 2)
                let entryKey = base[entryOff]
                guard entryKey < highKey else { break }
                scanned += 1
                let payload = base[entryOff &+ 1]
                let tier = Int(payload & 0xFF)
                let charCount = Int((payload >> 8) & 0xFF)
                if tier >= minTier, (2...4).contains(charCount) {
                    let key = payload >> 16
                    let id0: Int, id1: Int, id2: Int, id3: Int
                    switch charCount {
                    case 2:
                        id0 = Int((key >> 12) & 0xFFF)
                        id1 = Int(key & 0xFFF)
                        id2 = 0; id3 = 0
                    case 3:
                        id0 = Int((key >> 24) & 0xFFF)
                        id1 = Int((key >> 12) & 0xFFF)
                        id2 = Int(key & 0xFFF)
                        id3 = 0
                    default:
                        id0 = Int((key >> 36) & 0xFFF)
                        id1 = Int((key >> 24) & 0xFFF)
                        id2 = Int((key >> 12) & 0xFFF)
                        id3 = Int(key & 0xFFF)
                    }
                    let fullDigits = Self.decodeDigitKey(entryKey)
                    if let letters = matchLetters(id0, id1, id2, id3, count: charCount, targetDigits: fullDigits[...]) {
                        let text = String(letters.map(\.char))
                        if seen.insert(text).inserted {
                            candidates.append((letters, tier, targetLen))
                        }
                    }
                }
                idx &+= 1
            }
        }
        candidates.sort { a, b in
            if a.tier != b.tier { return a.tier > b.tier }
            return a.fullDigitLength < b.fullDigitLength
        }
        if candidates.count > limit {
            candidates.removeSubrange(limit..<candidates.count)
        }
        return candidates
    }
    /// characters outside `Mandarin.t9`'s 4,093-char table via sentinel `id = 0`.
    internal func resolveExtLexiconLetters(word: String, syllables: [String]) -> (letters: [Letter], wordKey: UInt64)? {
        guard word.count == syllables.count, !syllables.isEmpty else { return nil }
        var letters: [Letter] = []
        letters.reserveCapacity(syllables.count)
        var allInMain = true
        for (ch, syl) in zip(word, syllables) {
            if let primary = byChar[ch] {
                if let exact = byIDAllPinyins[primary.id].first(where: { $0.pinyin == syl }) {
                    letters.append(exact)
                } else {
                    letters.append(Letter(id: primary.id, char: ch, pinyin: syl, prior: primary.prior, isRareReading: false))
                }
            } else {
                allInMain = false
                letters.append(Letter(id: 0, char: ch, pinyin: syl, prior: -46, isRareReading: false))
            }
        }
        let wKey: UInt64 = allInMain ? Self.packWordKey(letters) : 0
        return (letters, wKey)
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

        let extLex = ModernExtLexicon.shared
        var seenHashes: [UInt64] = []
        seenHashes.reserveCapacity(36)
        var node = locks.count
        for chunk in digits.split(separator: "'") {
            let indices = Array(chunk.indices)
            let chunkLen = indices.count
            let reusableShared = reusable?.sharedDigitsCount ?? 0
            let reusableEndNode = node + reusableShared
            for localStart in 0..<chunkLen {
                let maxLatticeSpan = min(19, chunkLen - localStart)
                let maxSpan = extLex != nil ? min(28, chunkLen - localStart) : maxLatticeSpan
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
                    seenHashes.removeAll(keepingCapacity: true)
                    if let extLex, extLex.isFullPrimary {
                        // Unified uncapped primary mmap lexicon (Shui::ExtLex/3): bypasses Mandarin.t9's
                        // 18-word per-T9-key truncation and returns words pre-sorted by 16-bit freq16.
                        let t9Limit = span <= 8 ? 36 : 24
                        let extHits = extLex.lookupT9(slice, limit: t9Limit)
                        var addedTwoChar = 0
                        for entry in extHits {
                            let isTwoChar = entry.syllables.count == 2
                            let minTier = isTwoChar ? (addedTwoChar < 18 ? 4 : 5) : 3
                            guard entry.tier >= minTier else { continue }
                            let h = Self.hashString(entry.word)
                            guard !seenHashes.contains(h),
                                  let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                continue
                            }
                            seenHashes.append(h)
                            if isTwoChar { addedTwoChar += 1 }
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
                        var primaryMatchCount = 0
                        if span <= maxLatticeSpan, latticeCount > 0, let key = Self.encodeDigitKey(slice) {
                            let latticeLimit = span <= 8 ? 28 : 20
                            let matches = lookupWordLattice(key, digitsSlice: slice, in: words, limit: latticeLimit)
                            primaryMatchCount = matches.count
                            let needHashDedup = hasPersonalWords || (extLex != nil && (span >= 4 || primaryMatchCount < 6))
                            for match in matches {
                                let wKey = Self.packWordKey(match.letters)
                                if needHashDedup {
                                    seenHashes.append(Self.hashLetters(match.letters))
                                }
                                wordGraph[node + localStart].append(
                                    WordEdge(end: endNode, letters: match.letters, tier: match.tier, wordKey: wKey)
                                )
                            }
                        }
                        // Legacy v2 supplement path when ExtLex is not a full primary lexicon.
                        if let extLex, (span >= 4 || primaryMatchCount < 6) {
                            let extHits = extLex.lookupT9(slice, limit: 4)
                            let minTwoCharTier = primaryMatchCount < 4 ? 5 : 6
                            for entry in extHits {
                                let minTier = entry.syllables.count >= 3 ? 4 : minTwoCharTier
                                guard entry.tier >= minTier else { continue }
                                let h = Self.hashString(entry.word)
                                guard !seenHashes.contains(h),
                                      let resolved = resolveExtLexiconLetters(word: entry.word, syllables: entry.syllables) else {
                                    continue
                                }
                                seenHashes.append(h)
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
                    // Dynamically inject user-learned 2..5 char words (names, slang, custom phrases)
                    // as first-class lattice hyperedges so personal vocabulary wins inside new sentences.
                    if hasPersonalWords, let learned = freqSnapshot?.learnedWordEdges(forDigits: String(slice)),
                       !learned.isEmpty {
                        for entry in learned {
                            let h = Self.hashString(entry.text)
                            guard !seenHashes.contains(h) else { continue }
                            let ids = entry.text.compactMap { byChar[$0]?.id }
                            guard ids.count == entry.text.count,
                                  let letters = matchLetters(ids: ids, targetDigits: slice) else { continue }
                            let wKey = Self.packWordKey(letters)
                            seenHashes.append(h)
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

    /// Fraction of characters in `text` covered by known 2..4-char dictionary words (`tier >= 4`).
    func wordCoverageRatio(of text: String) -> Double {
        let chars = Array(text)
        let n = chars.count
        guard n >= 2 else { return 0.0 }
        var covered = 0
        var i = 0
        while i < n {
            var matched = 0
            let maxLen = min(4, n - i)
            if maxLen >= 2 {
                for len in stride(from: maxLen, through: 2, by: -1) {
                    let sub = String(chars[i..<(i + len)])
                    if phraseTier(sub) >= 4 {
                        matched = len
                        break
                    }
                }
            }
            if matched > 0 {
                covered += matched
                i += matched
            } else {
                i += 1
            }
        }
        return Double(covered) / Double(n)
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

    @inline(__always)
    private static func hashLetters(_ letters: [Letter]) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for l in letters {
            for scalar in l.char.unicodeScalars {
                h ^= UInt64(scalar.value)
                h &*= 1099511628211
            }
        }
        return h
    }

    @inline(__always)
    private static func hashString(_ s: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for scalar in s.unicodeScalars {
            h ^= UInt64(scalar.value)
            h &*= 1099511628211
        }
        return h
    }

    private static let chineseNumeralSuffixes: Set<Character> = Set("一二两三四五六七八九十百千万亿几第半每")

    private static let numericMeasureChars: Set<Character> = Set(
        "个项笔次件条本张台辆套份名位人年月日天号点分秒元块毛角米斤克岁楼层巷版期集步倍折成比家间座栋架艘棵朵只头匹群排行列组批轮场局届回遍趟番度级档类种款样篇首句段章节页碗杯瓶盒袋包箱吨寸尺里亩户所站路线"
    )

    private static let numericMeasureTwoCharWords: Set<String> = [
        "小时", "分钟", "块钱", "平米", "公里", "厘米", "毫米", "公斤", "千克",
        "万元", "亿元", "个人", "周年", "季度", "月份", "年代", "世纪", "字节",
    ]

    /// Context-aware bonus for measure words / units immediately following a numeric prefix
    /// (e.g. `3` + `个`/`项`/`笔`/`比`, `216` + `巷`, `第2` + `版`).
    internal static func numericMeasureBonus(forLeadingChar ch: Character, twoCharWord: String? = nil) -> Int {
        if let twoCharWord, numericMeasureTwoCharWords.contains(twoCharWord) {
            return 26
        }
        if numericMeasureChars.contains(ch) {
            return 22
        }
        return 0
    }

    struct Context {
        let older: Int
        let last: Int
        let letters: [Letter]
        let afterNumericPrefix: Bool

        init(older: Int, last: Int, letters: [Letter], afterNumericPrefix: Bool = false) {
            self.older = older
            self.last = last
            self.letters = letters
            self.afterNumericPrefix = afterNumericPrefix
        }

        static let sentenceStart = Context(older: 0, last: 1, letters: [], afterNumericPrefix: false)
        var hasPrecedingText: Bool { last != 1 }
    }

    func context(from precedingContext: String) -> Context {
        guard !precedingContext.isEmpty else { return .sentenceStart }
        let trimmed = precedingContext.trimmingCharacters(in: .whitespaces)
        let afterNumeric: Bool = {
            guard let lastChar = trimmed.last else { return false }
            if let scalar = lastChar.unicodeScalars.first, lastChar.unicodeScalars.count == 1 {
                let v = scalar.value
                if (48...57).contains(v) || (0xFF10...0xFF19).contains(v) {
                    return true
                }
            }
            return Self.chineseNumeralSuffixes.contains(lastChar)
        }()
        var trailing: [Character] = []
        for ch in precedingContext.reversed() {
            guard ch.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { break }
            trailing.append(ch)
            if trailing.count == 4 { break }
        }
        guard !trailing.isEmpty else {
            return Context(older: 0, last: 1, letters: [], afterNumericPrefix: afterNumeric)
        }
        var mappedReversed: [Letter] = []
        for ch in trailing {
            guard let letter = byChar[ch] else { break }
            mappedReversed.append(letter)
        }
        guard !mappedReversed.isEmpty else {
            return Context(older: 0, last: 1, letters: [], afterNumericPrefix: afterNumeric)
        }
        let letters = Array(mappedReversed.reversed())
        let last = letters[letters.count - 1].id
        let older = letters.count >= 2 ? letters[letters.count - 2].id : 0
        return Context(older: older, last: last, letters: letters, afterNumericPrefix: afterNumeric)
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
        var editDelta: Int = 0
        var syllableCount: Int = 1
    }

    /// Scales per-edge candidate quota proportionally to homophone-syllable ambiguity (1x / 1.5x / 2x / 3x)
    /// in T9 mode so high-ambiguity spans (e.g. `7426` = piao/qian/shan/qiao/...) do not crowd out
    /// secondary syllables before Viterbi decoding.
    @inline(__always)
    internal static func expandedChoiceLimit(base: Int, edge: Edge, exactPinyinMode: Bool) -> Int {
        guard !exactPinyinMode, !edge.isInitial, edge.syllableCount >= 2 else {
            return min(base, edge.choices.count)
        }
        let scaled: Int
        switch edge.syllableCount {
        case 2: scaled = (base * 3) / 2
        case 3: scaled = base * 2
        default: scaled = base * 3
        }
        return min(scaled, edge.choices.count)
    }

    internal func edges(
        locks: [T9LockedSegment],
        digits: String,
        allowInitials: Bool = false,
        trailingInitialOnly: Bool = false,
        exactPinyin: Bool = false
    ) -> [[Edge]] {
        var graph = [[Edge]]()
        for lock in locks {
            guard let choices = byPinyin[lock.pinyin] else { return [] }
            graph.append([Edge(end: graph.count + 1, choices: choices, penalty: 0, isInitial: false, syllableCount: 1)])
        }
        let chunks = digits.split(separator: "'")
        for (chunkIdx, chunk) in chunks.enumerated() {
            let isLastChunk = (chunkIdx == chunks.count - 1)
            let lastCharIndex = chunk.isEmpty ? chunk.endIndex : chunk.index(before: chunk.endIndex)
            for i in chunk.indices {
                var edges = [Edge]()
                let tail = chunk[i...]
                for length in 1...min(6, tail.count) {
                    let key = String(tail.prefix(length))
                    if let choices = exactPinyin ? byPinyin[key] : byDigits[key] {
                        let sylCount = exactPinyin ? 1 : (digitSyllableCount[key] ?? 1)
                        edges.append(Edge(end: graph.count + length, choices: choices, penalty: 0, isInitial: false, syllableCount: sylCount))
                    }
                }
                let canAddInitial = allowInitials && (!trailingInitialOnly || (isLastChunk && i == lastCharIndex))
                if canAddInitial, let digit = tail.first, let initials = byInitialDigit[digit] {
                    edges.append(Edge(end: graph.count + 1, choices: initials, penalty: tuning.initialPenalty, isInitial: true, syllableCount: 1))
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
    @inline(__always)
    internal func transition(_ table: UnsafeBufferPointer<UInt32>, _ older: Int, _ prev: Int, _ next: Int) -> Int {
        guard prev > 0 && prev < 4096 && next > 0 && next < 4096 && older >= 0 && older < 4096,
              let base = table.baseAddress else {
            return older != 0 ? 0 : (next == 2 ? -26 : -7)
        }
        let key = UInt32((older << 12) | next)
        var low: Int
        let end: Int
        if older == 0 {
            low = records &+ offsets[prev]
            end = records &+ bigramEndOffsets[prev]
        } else {
            low = records &+ bigramEndOffsets[prev]
            end = records &+ offsets[prev &+ 1]
        }
        var high = end
        while low < high {
            let mid = (low &+ high) >> 1
            if (base[mid] >> 8) < key { low = mid &+ 1 } else { high = mid }
        }
        if low < end {
            let entry = base[low]
            if (entry >> 8) == key {
                return Int(Int8(truncatingIfNeeded: entry))
            }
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
        var editCount = 0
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
        stopAt: Int = 1,
        isCancelled: () -> Bool = { false }
    ) -> ([[Int: Int]], [Int])? {
        let n = graph.count
        let minLayer = max(1, min(stopAt, n))
        let hChoiceLimit = min(choiceLimit, 16)
        var hMap = Array(repeating: [Int: Int](), count: n + 1)
        var defaultH = Array(repeating: Int.min / 4, count: n + 1)
        defaultH[n] = -26

        // Collect unique incoming char IDs per layer using a flat stamp table (zero Set<Int> hashing).
        var incoming = Array(repeating: [Int](), count: n + 1)
        var seenStamp = [Int](repeating: -1, count: 4096)
        let incomingStart = max(0, minLayer - 6)
        // First collect edges grouped by end layer via a quick pass over edges.
        for i in incomingStart..<n {
            for edge in graph[i] where edge.end >= minLayer {
                let end = edge.end
                let cap = Self.expandedChoiceLimit(base: hChoiceLimit, edge: edge, exactPinyinMode: false)
                if incoming[end].isEmpty {
                    incoming[end].reserveCapacity(cap * 2)
                }
                for idx in 0..<cap {
                    incoming[end].append(edge.choices[idx].id)
                }
            }
        }
        // Deduplicate each layer's incoming IDs in O(k) using seenStamp.
        for layer in minLayer...n where !incoming[layer].isEmpty {
            var write = 0
            let list = incoming[layer]
            for cid in list where cid < 4096 {
                if seenStamp[cid] != layer {
                    seenStamp[cid] = layer
                    incoming[layer][write] = cid
                    write += 1
                }
            }
            if write < list.count {
                incoming[layer].removeSubrange(write..<list.count)
            }
        }

        hMap[n].reserveCapacity(incoming[n].count)
        for cid in incoming[n] {
            hMap[n][cid] = transition(table, 0, cid, 2)
        }

        var budget = budgetLimit
        var nextItems = [(base: Int, id: Int)]()
        nextItems.reserveCapacity(64)
        let tableBase = table.baseAddress
        if minLayer <= n - 1 {
            for i in stride(from: n - 1, through: minLayer, by: -1) {
                if isCancelled() { return nil }
                nextItems.removeAll(keepingCapacity: true)
                for edge in graph[i] {
                    let endMap = hMap[edge.end]
                    let endDefault = defaultH[edge.end]
                    let cap = Self.expandedChoiceLimit(base: hChoiceLimit, edge: edge, exactPinyinMode: false)
                    for idx in 0..<cap {
                        let letter = edge.choices[idx]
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
                    if prevID > 0 && prevID < 4096, let basePtr = tableBase {
                        let biStart = records &+ offsets[prevID]
                        let biEnd = records &+ bigramEndOffsets[prevID]
                        if biStart < biEnd {
                            for item in nextItems {
                                // Max bigram delta stored in Int8 is 127.
                                if item.base &+ 127 <= best { break }
                                budget &-= 1
                                if budget < 0 { return nil }
                                if (budget & 255) == 0, isCancelled() { return nil }
                                let nextID = item.id
                                var delta = -7
                                if nextID > 0 && nextID < 4096 {
                                    let key = UInt32(nextID)
                                    var lo = biStart
                                    var hi = biEnd
                                    while lo < hi {
                                        let mid = (lo &+ hi) >> 1
                                        if (basePtr[mid] >> 8) < key { lo = mid &+ 1 } else { hi = mid }
                                    }
                                    if lo < biEnd {
                                        let entry = basePtr[lo]
                                        if (entry >> 8) == key {
                                            delta = Int(Int8(truncatingIfNeeded: entry))
                                        }
                                    }
                                }
                                let score = item.base &+ delta
                                if score > best { best = score }
                            }
                        }
                    }
                    map[prevID] = best
                }
                hMap[i] = map
            }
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
        beamWidthOverride: Int? = nil,
        decodingProfile: DecodingProfile = .daily,
        incrementalBeamInfo: (locksKey: String, digits: String, personalVersion: Int)? = nil,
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
            penalty: Int = 0,
            editDelta: Int = 0
        ) -> Path {
            Path(
                fScore: fScore,
                score: score,
                older: path.last,
                last: letter.id,
                lastWordKey: lastWordKey,
                initialCount: path.initialCount + (isInitial ? 1 : 0),
                editCount: path.editCount + editDelta,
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
        let isSentenceProfile = decodingProfile == .sentence
        let hasFullGrammar = (activeGrammar != nil && activeGrammar?.isLite == false)
        if exactPinyinMode {
            if isSentenceProfile || hasFullGrammar {
                choiceLimit = graph.count > 48 ? 22 : 28
                width = beamWidthOverride ?? (graph.count > 48 ? 22 : 26)
                effectiveBudget = max(budgetLimit, 190_000)
                effectiveHeuristicBudget = max(heuristicBudgetLimit, 110_000)
            } else {
                // Keep width & choiceLimit stable across 1..48 letters so incremental 26-key beam
                // prefix cache is never invalidated mid-sentence at letter 25.
                choiceLimit = graph.count > 48 ? 18 : 24
                width = beamWidthOverride ?? (graph.count > 48 ? 16 : 18)
                effectiveBudget = max(budgetLimit, 120_000)
                effectiveHeuristicBudget = max(heuristicBudgetLimit, 80_000)
            }
        } else if graph.count <= 48 {
            // Keep width & choiceLimit stable across 1..48 digits so incremental T9 beam prefix cache
            // is never invalidated mid-sentence at digit 29.
            choiceLimit = (isSentenceProfile || hasFullGrammar) ? 28 : 24
            width = beamWidthOverride ?? ((isSentenceProfile || hasFullGrammar) ? 24 : 18)
            effectiveBudget = max(budgetLimit, (isSentenceProfile || hasFullGrammar) ? 230_000 : 160_000)
            effectiveHeuristicBudget = max(heuristicBudgetLimit, (isSentenceProfile || hasFullGrammar) ? 130_000 : 100_000)
        } else {
            choiceLimit = (isSentenceProfile || hasFullGrammar) ? 24 : 20
            width = beamWidthOverride ?? ((isSentenceProfile || hasFullGrammar) ? 20 : 16)
            effectiveBudget = max(budgetLimit, (isSentenceProfile || hasFullGrammar) ? 250_000 : 180_000)
            effectiveHeuristicBudget = max(heuristicBudgetLimit, (isSentenceProfile || hasFullGrammar) ? 130_000 : 100_000)
        }
        let finalBeamWidth = max(width, (isSentenceProfile || hasFullGrammar) ? 36 : (exactPinyinMode ? 32 : 24))
        // Check incremental Beam prefix snapshot for consecutive T9 and 26-key typing (O(1) tail advance).
        var resumeAt = 0
        var restoredLayers: [[Path]]? = nil
        let beamCacheKey: T9DecodeCache.BeamCacheKey? = {
            guard let info = incrementalBeamInfo, native.isEmpty else { return nil }
            let ctxKey = (context.older << 16) ^ context.last ^ (context.afterNumericPrefix ? 0x10000000 : 0)
            return T9DecodeCache.BeamCacheKey(
                locksKey: info.locksKey,
                contextKey: ctxKey,
                personalVersion: info.personalVersion,
                width: width,
                choiceLimit: choiceLimit
            )
        }()
        if let key = beamCacheKey, let info = incrementalBeamInfo,
           let reusable = cache.reusableBeamPrefix(key: key, digits: info.digits) {
            let lockedPrefixNodes = graph.count - info.digits.count
            let backoff = (info.locksKey.hasPrefix("t9fuzzy:") || info.locksKey.hasPrefix("p26f")) ? 8 : 6
            let candidateResume = lockedPrefixNodes + max(0, reusable.sharedDigitsCount - backoff)
            if candidateResume > 0 && candidateResume < graph.count && candidateResume < reusable.layers.count {
                resumeAt = candidateResume
                restoredLayers = reusable.layers
            }
        }

        let lookahead = backwardHeuristic(
            graph,
            table: table,
            choiceLimit: choiceLimit,
            budgetLimit: effectiveHeuristicBudget,
            stopAt: max(1, resumeAt),
            isCancelled: isCancelled
        )
        if isCancelled() { return ([], baseline) }
        // Arena-backed 100% ARC-free POD BeamNode: stores only trivial integer fields (zero String/Character
        // retain/release during beam shifts & memmove) and references `letterPool` via `letterIdx: Int32`.
        struct BeamNode {
            var fScore: Int
            var score: Int
            var older: Int
            var last: Int
            var lastWordKey: UInt64
            var initialCount: Int
            var editCount: Int
            var totalPenalty: Int
            var depth: Int
            var totalChars: Int
            var c1: Int
            var c2: Int
            var c3: Int
            var c4: Int
            var prevRare: Bool
            var textHash: UInt64
            var parent: Int32 // -1 for root
            var letterIdx: Int32 // -1 for root sentinel; index into `letterPool`
        }

        let hasNative = !native.isEmpty

        @inline(__always)
        func hashExtend(_ h: UInt64, char: Character) -> UInt64 {
            var x = h
            for scalar in char.unicodeScalars {
                x ^= UInt64(scalar.value)
                x = x &* 0x0000_0100_0000_01B3
            }
            return x
        }

        @inline(__always)
        func phraseLatticeBonusFast(
            total: Int,
            c1: Int,
            c2: Int,
            c3: Int,
            c4: Int,
            nextID: Int
        ) -> Int {
            guard total >= 2 && nextID > 0 && c1 > 0 && c2 > 0 else { return 0 }
            var best = 0
            let key2 = (UInt64(c1) << 12) | UInt64(nextID)
            let key3 = (UInt64(c2) << 24) | key2
            let tier3 = phraseTier(key3, in: words)
            if tier3 >= 6 {
                best = max(best, tier3 - 3)
            }
            if total >= 3 && c3 > 0 {
                let key4 = (UInt64(c3) << 36) | key3
                let tier4 = phraseTier(key4, in: words)
                if tier4 >= 4 {
                    best = max(best, tier4)
                }
                if total >= 4 && c4 > 0 {
                    let key5 = (UInt64(c4) << 48) | key4
                    let tier5 = phraseTier(key5, in: words)
                    if tier5 >= 3 {
                        best = max(best, tier5 + 1)
                    }
                }
            }
            return best
        }

        let ctxCount = context.letters.count
        let initC1 = ctxCount >= 1 ? context.letters[ctxCount - 1].id : 0
        let initC2 = ctxCount >= 2 ? context.letters[ctxCount - 2].id : 0
        let initC3 = ctxCount >= 3 ? context.letters[ctxCount - 3].id : 0
        let initC4 = ctxCount >= 4 ? context.letters[ctxCount - 4].id : 0
        let rootNode = BeamNode(
            fScore: 0,
            score: 0,
            older: context.older,
            last: context.last,
            lastWordKey: contextTrailingWordKey,
            initialCount: 0,
            editCount: 0,
            totalPenalty: 0,
            depth: 0,
            totalChars: ctxCount,
            c1: initC1,
            c2: initC2,
            c3: initC3,
            c4: initC4,
            prevRare: false,
            textHash: 0xCBF2_9CE4_8422_2325,
            parent: -1,
            letterIdx: -1
        )

        var arena: [BeamNode] = []
        arena.reserveCapacity(max(256, (graph.count + 1) * width))
        var letterPool: [Letter] = []
        letterPool.reserveCapacity(max(256, graph.count * 24))

        func reconstructPath(_ node: BeamNode) -> Path {
            var letters: [Letter] = []
            letters.reserveCapacity(node.depth)
            var cur = node
            while cur.parent >= 0 {
                letters.append(letterPool[Int(cur.letterIdx)])
                cur = arena[Int(cur.parent)]
            }
            letters.reverse()
            return Path(
                fScore: node.fScore,
                score: node.score,
                older: node.older,
                last: node.last,
                lastWordKey: node.lastWordKey,
                initialCount: node.initialCount,
                editCount: node.editCount,
                totalPenalty: node.totalPenalty,
                letters: letters
            )
        }

        func importPath(_ path: Path) -> BeamNode {
            var cur = rootNode
            for letter in path.letters {
                let pIdx = Int32(arena.count)
                arena.append(cur)
                let lIdx = Int32(letterPool.count)
                letterPool.append(letter)
                cur = BeamNode(
                    fScore: path.fScore,
                    score: path.score,
                    older: cur.last,
                    last: letter.id,
                    lastWordKey: path.lastWordKey,
                    initialCount: path.initialCount,
                    editCount: path.editCount,
                    totalPenalty: path.totalPenalty,
                    depth: cur.depth + 1,
                    totalChars: cur.totalChars + 1,
                    c1: letter.id,
                    c2: cur.c1,
                    c3: cur.c2,
                    c4: cur.c3,
                    prevRare: letter.isRareReading,
                    textHash: hashExtend(cur.textHash, char: letter.char),
                    parent: pIdx,
                    letterIdx: lIdx
                )
            }
            cur.fScore = path.fScore
            cur.score = path.score
            cur.older = path.older
            cur.last = path.last
            cur.lastWordKey = path.lastWordKey
            cur.initialCount = path.initialCount
            cur.editCount = path.editCount
            cur.totalPenalty = path.totalPenalty
            return cur
        }

        func trailingContextStringNode(_ node: BeamNode) -> String {
            let need = 4
            var revChars: [Character] = []
            revChars.reserveCapacity(need)
            var cur = node
            while revChars.count < need && cur.parent >= 0 {
                revChars.append(letterPool[Int(cur.letterIdx)].char)
                cur = arena[Int(cur.parent)]
            }
            if revChars.count < need && !context.letters.isEmpty {
                var idx = context.letters.count - 1
                while revChars.count < need && idx >= 0 {
                    revChars.append(context.letters[idx].char)
                    idx -= 1
                }
            }
            revChars.reverse()
            return String(revChars)
        }

        func trailingWordKeyNode(_ node: BeamNode) -> UInt64 {
            guard node.depth >= 2 && node.c1 > 0 && node.c2 > 0 else { return 0 }
            if node.depth >= 4 && node.c3 > 0 && node.c4 > 0 {
                let k4 = (UInt64(node.c4) << 36) | (UInt64(node.c3) << 24) | (UInt64(node.c2) << 12) | UInt64(node.c1)
                if phraseTier(k4, in: words) >= 3 { return k4 }
            }
            if node.depth >= 3 && node.c3 > 0 {
                let k3 = (UInt64(node.c3) << 24) | (UInt64(node.c2) << 12) | UInt64(node.c1)
                if phraseTier(k3, in: words) >= 3 { return k3 }
            }
            let k2 = (UInt64(node.c2) << 12) | UInt64(node.c1)
            if phraseTier(k2, in: words) >= 3 { return k2 }
            return 0
        }

        var beams = Array(repeating: [BeamNode](), count: graph.count + 1)
        let shouldSaveBeamLayers = (beamCacheKey != nil && (incrementalBeamInfo?.digits.count ?? 0) >= 6)
        var savedLayers = shouldSaveBeamLayers ? Array(repeating: [Path](), count: graph.count + 1) : []
        if resumeAt > 0, let prevLayers = restoredLayers {
            let bridgeStart = max(0, resumeAt - 19)
            for j in bridgeStart...resumeAt {
                beams[j] = prevLayers[j].map { importPath($0) }
            }
            if shouldSaveBeamLayers {
                for j in 0..<resumeAt {
                    savedLayers[j] = prevLayers[j]
                }
            }
        } else {
            beams[0] = [rootNode]
        }
        // Bound main-thread work for pathological runs of ambiguous digits.
        var budget = effectiveBudget
        var prevWordKeys: [UInt64] = []
        prevWordKeys.reserveCapacity(finalBeamWidth)
        let compoundThresh = tuning.compoundThreshold
        let compoundBase = compoundThresh - 4
        let compoundDiv = tuning.compoundDivisor
        func runBeamLoop() -> Bool {
            let loopStart = resumeAt > 0 ? max(0, resumeAt - 19) : 0
            for i in loopStart..<graph.count where !beams[i].isEmpty {
                if isCancelled() { return false }
                let isBridgeLayer = (resumeAt > 0 && i < resumeAt)
                let curLayer = beams[i]
                if shouldSaveBeamLayers && !isBridgeLayer {
                    savedLayers[i] = curLayer.map { reconstructPath($0) }
                }
                // Materialize surviving layer nodes into arena once so children only store an Int32 parent index.
                let parentBase = arena.count
                arena.append(contentsOf: curLayer)

                // 1. Expand single-character edges.
                for edge in graph[i] {
                    if isBridgeLayer && edge.end <= resumeAt { continue }
                    let limit = Self.expandedChoiceLimit(base: choiceLimit, edge: edge, exactPinyinMode: exactPinyinMode)
                    budget -= limit * curLayer.count
                    guard budget >= 0 else { return false }
                    let endMap = lookahead?.0[edge.end]
                    let endDefault = lookahead?.1[edge.end] ?? 0
                    let edgeReachesEnd = edge.end == graph.count
                    let targetWidth = edgeReachesEnd ? finalBeamWidth : width
                    var paths = beams[edge.end]
                    if paths.capacity < targetWidth + 1 {
                        paths.reserveCapacity(targetWidth + 1)
                    }
                    for letter in edge.choices.prefix(limit) {
                        let hVal = endMap?[letter.id] ?? endDefault
                        let isFrequentSingleChar = letter.id > 0 && letter.id <= 802
                        let nextSingleWordKey: UInt64 = isFrequentSingleChar ? UInt64(letter.id) : 0
                        var letterPoolIdx: Int32 = -1
                        for (beamIdx, node) in curLayer.enumerated() {
                            let matches = hasNative && node.depth < native.count && native[node.depth].id == letter.id
                            let phraseBonus = phraseLatticeBonusFast(
                                total: node.totalChars,
                                c1: node.c1,
                                c2: node.c2,
                                c3: node.c3,
                                c4: node.c4,
                                nextID: letter.id
                            )
                            let stepGainVal = stepGain(table: table, older: node.older, prev: node.last, next: letter.id, rareReading: letter.isRareReading)
                            // Also dampen outgoing bigram if the previous character was a rare polyphone reading.
                            let effectiveGain = (node.prevRare && stepGainVal > 0) ? stepGainVal / 3 : stepGainVal
                            // T9C5: word (2..4 char) -> high-frequency 1-char transition (e.g. 预约->了, 签收->了).
                            let wordToCharBonus = (isFrequentSingleChar && node.lastWordKey > 4095)
                                ? wordBigramBonus(node.lastWordKey, nextSingleWordKey, in: words)
                                : 0
                            let measureBonus = (i == 0 && context.afterNumericPrefix)
                                ? Self.numericMeasureBonus(forLeadingChar: letter.char)
                                : 0
                            let score = node.score + letter.prior + tuning.charBonus + edge.penalty
                                + effectiveGain + phraseBonus + wordToCharBonus + measureBonus - (matches ? 0 : 1)
                            let fScore = score + hVal
                            if paths.count == targetWidth && fScore <= paths[targetWidth - 1].fScore { continue }
                            let nextHash = hashExtend(node.textHash, char: letter.char)
                            let nextDepth = node.depth + 1
                            // O(1) deduplication by incremental textHash against identical sequences.
                            if let dupIdx = paths.firstIndex(where: { $0.textHash == nextHash && $0.depth == nextDepth }) {
                                if score > paths[dupIdx].score {
                                    paths.remove(at: dupIdx)
                                } else {
                                    continue
                                }
                            }
                            let parentRef = Int32(parentBase + beamIdx)
                            // At the final layer, cap same-prefix single-char homophone variants
                            // so diverse sentence stems survive into Pass 2 grammar reranking.
                            if edgeReachesEnd {
                                let maxSameParent = exactPinyinMode ? 3 : 4
                                var sameParentCount = 0
                                var worstSameParentIdx = -1
                                for pIdx in paths.indices where paths[pIdx].parent == parentRef {
                                    sameParentCount += 1
                                    worstSameParentIdx = pIdx
                                }
                                if sameParentCount >= maxSameParent {
                                    if worstSameParentIdx >= 0 && fScore > paths[worstSameParentIdx].fScore {
                                        paths.remove(at: worstSameParentIdx)
                                    } else {
                                        continue
                                    }
                                }
                            }
                            if letterPoolIdx < 0 {
                                letterPoolIdx = Int32(letterPool.count)
                                letterPool.append(letter)
                            }
                            let child = BeamNode(
                                fScore: fScore,
                                score: score,
                                older: node.last,
                                last: letter.id,
                                lastWordKey: nextSingleWordKey,
                                initialCount: node.initialCount + (edge.isInitial ? 1 : 0),
                                editCount: node.editCount + edge.editDelta,
                                totalPenalty: node.totalPenalty + edge.penalty,
                                depth: nextDepth,
                                totalChars: node.totalChars + 1,
                                c1: letter.id,
                                c2: node.c1,
                                c3: node.c2,
                                c4: node.c3,
                                prevRare: letter.isRareReading,
                                textHash: nextHash,
                                parent: parentRef,
                                letterIdx: letterPoolIdx
                            )
                            let position = paths.firstIndex { $0.fScore < fScore } ?? paths.count
                            paths.insert(child, at: position)
                            if paths.count > targetWidth { paths.removeLast() }
                        }
                    }
                    beams[edge.end] = paths
                }
                // 2. Expand T9C3/T9C4/T9C5 word-lattice edges (multi-char complete words jump directly across syllables,
                //    preventing rare-first-character compounds from being pruned by char-level beams and scoring
                //    1..4 char word-to-word collocations + personal transitions).
                if i < wordGraph.count && !wordGraph[i].isEmpty {
                    prevWordKeys.removeAll(keepingCapacity: true)
                    for wEdge in wordGraph[i] {
                        if isBridgeLayer && wEdge.end <= resumeAt { continue }
                        guard wEdge.end == graph.count || !graph[wEdge.end].isEmpty else { continue }
                        budget -= curLayer.count
                        guard budget >= 0 else { return false }
                        if prevWordKeys.isEmpty {
                            for node in curLayer {
                                var pwk = node.lastWordKey != 0 ? node.lastWordKey : trailingWordKeyNode(node)
                                if pwk == 0 && node.last > 0 && node.last <= 802 {
                                    pwk = UInt64(node.last)
                                }
                                prevWordKeys.append(pwk)
                            }
                        }
                        let wLetters = wEdge.letters
                        let wLen = wLetters.count
                        let endMap = lookahead?.0[wEdge.end]
                        let endDefault = lookahead?.1[wEdge.end] ?? 0
                        let wEdgeHVal = endMap?[wLetters[wLen - 1].id] ?? endDefault
                        let wEdgeReachesEnd = wEdge.end == graph.count
                        let targetWordWidth = wEdgeReachesEnd ? finalBeamWidth : width
                        let wordText = (hasPersonalWords || hasPersonalTransitions)
                            ? String(wLetters.map(\.char))
                            : ""
                        let userBonus = hasPersonalWords ? personalWordBonus(wordText) : 0
                        let freqResidual: Int
                        if wEdge.freq16 > 0 {
                            let expected = wEdge.tier * 2250 + 17000
                            freqResidual = max(-2, min(4, (Int(wEdge.freq16) - expected) / 700))
                        } else {
                            freqResidual = 0
                        }
                        let lexicalBonus: Int
                        if exactPinyinMode {
                            let longCohesion: Int
                            if wLen >= 4 && wEdge.tier >= 5 {
                                longCohesion = (wLen - 2) * 14
                            } else if wLen >= 3 && wEdge.tier >= 5 {
                                longCohesion = (wLen - 2) * 8
                            } else if wLen >= 3 && wEdge.tier == 4 {
                                longCohesion = (wLen - 2) * 5
                            } else {
                                longCohesion = 0
                            }
                            let tierBonus = wEdge.tier >= 5 ? (wEdge.tier - 3) * 2 : (wEdge.tier == 4 ? 2 : 0)
                            lexicalBonus = tierBonus + freqResidual + longCohesion + userBonus
                        } else {
                            let longWordBoost: Int
                            if wLen >= 4 && wEdge.tier >= 5 {
                                longWordBoost = (wLen - 2) * 16
                            } else if wLen >= 3 && wEdge.tier >= 6 {
                                longWordBoost = (wLen - 2) * 8
                            } else if wLen >= 3 && wEdge.tier == 5 {
                                longWordBoost = (wLen - 2) * 7
                            } else if wLen >= 3 && wEdge.tier == 4 {
                                longWordBoost = (wLen - 2) * 4
                            } else {
                                longWordBoost = 0
                            }
                            lexicalBonus = (wEdge.tier >= 6 ? (wEdge.tier - tuning.lexicalTierBase + 1) : 0) + freqResidual + longWordBoost + userBonus
                        }
                        let hasExtChar = wLetters.contains { $0.id == 0 }
                        // Modern high-frequency & 3..6-char domain words (e.g. 花呗, 借呗, 光刻机, 碳中和, 血小板, 认罪认罚)
                        // may contain characters that are rare in isolation or absent from the legacy Cassotis
                        // char-bigram table. Floor their per-char prior and internal cohesion by dictionary tier
                        // so real multi-char compounds beat ad-hoc char+word or 2+2 splits before Pass 2 grammar scoring.
                        let wordPriorFloor: Int?
                        if wLen >= 4 && wEdge.tier >= 5 {
                            wordPriorFloor = max(-68, -74 + min(8, max(0, wEdge.tier - 6) * 2))
                        } else if wEdge.tier >= 6 {
                            wordPriorFloor = -74 + min(8, (wEdge.tier - 6) * 2)
                        } else if wLen >= 3 && wEdge.tier == 5 {
                            wordPriorFloor = -74
                        } else {
                            wordPriorFloor = nil
                        }
                        let wordInternalGainFloor: Int
                        if wLen >= 4 && wEdge.tier >= 5 {
                            wordInternalGainFloor = 14
                        } else if wEdge.tier >= 6 {
                            wordInternalGainFloor = min(14, (wEdge.tier - 5) * 3)
                        } else if wLen >= 3 && wEdge.tier == 5 {
                            wordInternalGainFloor = 10
                        } else {
                            wordInternalGainFloor = 0
                        }
                        let internalFloor: Int = userBonus > 0 ? 24 : (hasExtChar ? 12 : wordInternalGainFloor)

                        // Hoist wEdge-invariant priors & internal transitions ONCE per wEdge (not 24x per beam node!):
                        // - charIdx == 0: depends on (node.older, node.last) -> computed per node
                        // - charIdx == 1: bigram(L0, L1) is constant; only trigram(node.last, L0, L1) varies per node
                        // - charIdx >= 2: both bigram & trigram depend ONLY on wLetters -> constant across all beam nodes!
                        var staticInternalScore = lexicalBonus + wEdge.penalty
                        if i == 0 && context.afterNumericPrefix && wLen >= 1 {
                            let twoChar: String? = wLen == 2 ? String([wLetters[0].char, wLetters[1].char]) : nil
                            staticInternalScore &+= Self.numericMeasureBonus(forLeadingChar: wLetters[0].char, twoCharWord: twoChar)
                        }
                        for idx in 0..<wLen {
                            let p = wordPriorFloor.map { max(wLetters[idx].prior, $0) } ?? wLetters[idx].prior
                            staticInternalScore &+= p &+ tuning.charBonus
                        }
                        let bi1 = wLen >= 2 ? transition(table, 0, wLetters[0].id, wLetters[1].id) : 0
                        let bi1Boost = (wLen >= 2 && wLetters[0].id != 1 && bi1 >= compoundThresh)
                            ? (bi1 - compoundBase) / compoundDiv
                            : 0
                        if wLen >= 3 {
                            for idx in 2..<wLen {
                                let rawG = stepGain(table: table, older: wLetters[idx - 2].id, prev: wLetters[idx - 1].id, next: wLetters[idx].id, rareReading: false)
                                staticInternalScore &+= internalFloor > 0 ? max(internalFloor, rawG) : rawG
                            }
                        }

                        var paths = beams[wEdge.end]
                        if paths.capacity < targetWordWidth + 1 {
                            paths.reserveCapacity(targetWordWidth + 1)
                        }
                        var wEdgeLetterBase: Int32 = -1
                        for (beamIdx, node) in curLayer.enumerated() {
                            let prevWordKey = prevWordKeys[beamIdx]
                            let rawBigramBonus = (prevWordKey != 0 && wEdge.wordKey != 0)
                                ? wordBigramBonus(prevWordKey, wEdge.wordKey, in: words)
                                : 0
                            let bigramBonus = exactPinyinMode ? (rawBigramBonus * 2) : ((rawBigramBonus * 3) / 2)
                            let personalTrans: Int
                            if hasPersonalTransitions {
                                let prevCtxText = trailingContextStringNode(node)
                                personalTrans = prevCtxText.isEmpty ? 0 : personalTransitionBonus(prevCtxText, wordText)
                            } else {
                                personalTrans = 0
                            }
                            // Fast scalar forward pass over wLetters using hoisted staticInternalScore.
                            var sScore = node.score &+ staticInternalScore &+ bigramBonus &+ personalTrans
                            // charIdx == 0 transition from (node.older, node.last) -> L0
                            sScore &+= stepGain(table: table, older: node.older, prev: node.last, next: wLetters[0].id, rareReading: false)
                            // charIdx == 1 transition from (node.last, L0) -> L1 (bigram hoisted!)
                            if wLen >= 2 {
                                let tri1 = node.last == 0 ? 0 : transition(table, node.last, wLetters[0].id, wLetters[1].id)
                                let rawG1 = bi1 &+ tri1 &+ bi1Boost
                                sScore &+= internalFloor > 0 ? max(internalFloor, rawG1) : rawG1
                            }
                            var sTotal = node.totalChars
                            var sDepth = node.depth
                            var sc1 = node.c1
                            var sc2 = node.c2
                            var sc3 = node.c3
                            var sc4 = node.c4
                            var sHash = node.textHash
                            for letter in wLetters {
                                let matches = hasNative && sDepth < native.count && native[sDepth].id == letter.id
                                let phraseBonus = phraseLatticeBonusFast(
                                    total: sTotal,
                                    c1: sc1,
                                    c2: sc2,
                                    c3: sc3,
                                    c4: sc4,
                                    nextID: letter.id
                                )
                                sScore &+= phraseBonus &- (matches ? 0 : 1)
                                sTotal &+= 1
                                sDepth &+= 1
                                sc4 = sc3
                                sc3 = sc2
                                sc2 = sc1
                                sc1 = letter.id
                                sHash = hashExtend(sHash, char: letter.char)
                            }
                            let baseWordScore = sScore
                            let fScore = baseWordScore &+ wEdgeHVal
                            if paths.count == targetWordWidth && fScore <= paths[targetWordWidth - 1].fScore { continue }
                            // O(1) deduplication by incremental textHash against identical sequences already produced.
                            if let dupIdx = paths.firstIndex(where: { $0.textHash == sHash && $0.depth == sDepth }) {
                                if baseWordScore > paths[dupIdx].score {
                                    paths.remove(at: dupIdx)
                                } else {
                                    continue
                                }
                            }
                            // Only now commit intermediate word letters into the arena.
                            if wEdgeLetterBase < 0 {
                                wEdgeLetterBase = Int32(letterPool.count)
                                letterPool.append(contentsOf: wLetters)
                            }
                            var parentIdx = Int32(parentBase + beamIdx)
                            for charIdx in 0..<(wLen - 1) {
                                let letter = wLetters[charIdx]
                                let midNode = BeamNode(
                                    fScore: baseWordScore,
                                    score: baseWordScore,
                                    older: 0,
                                    last: letter.id,
                                    lastWordKey: 0,
                                    initialCount: 0,
                                    editCount: 0,
                                    totalPenalty: 0,
                                    depth: node.depth + charIdx + 1,
                                    totalChars: node.totalChars + charIdx + 1,
                                    c1: letter.id,
                                    c2: 0,
                                    c3: 0,
                                    c4: 0,
                                    prevRare: false,
                                    textHash: 0,
                                    parent: parentIdx,
                                    letterIdx: wEdgeLetterBase + Int32(charIdx)
                                )
                                parentIdx = Int32(arena.count)
                                arena.append(midNode)
                            }
                            let lastLetter = wLetters[wLen - 1]
                            let finalOlder = wLen >= 2 ? wLetters[wLen - 2].id : node.last
                            let finalNode = BeamNode(
                                fScore: fScore,
                                score: baseWordScore,
                                older: finalOlder,
                                last: lastLetter.id,
                                lastWordKey: wEdge.wordKey,
                                initialCount: node.initialCount + wEdge.initialCount,
                                editCount: node.editCount + wEdge.editCount,
                                totalPenalty: node.totalPenalty + wEdge.penalty,
                                depth: sDepth,
                                totalChars: sTotal,
                                c1: sc1,
                                c2: sc2,
                                c3: sc3,
                                c4: sc4,
                                prevRare: lastLetter.isRareReading,
                                textHash: sHash,
                                parent: parentIdx,
                                letterIdx: wEdgeLetterBase + Int32(wLen - 1)
                            )
                            let position = paths.firstIndex { $0.fScore < fScore } ?? paths.count
                            paths.insert(finalNode, at: position)
                            if paths.count > targetWordWidth { paths.removeLast() }
                        }
                        beams[wEdge.end] = paths
                    }
                }
                beams[i].removeAll()
            }
            return true
        }
        // Pass 1: Blazing-fast Beam Search using compact Mandarin.t9 (zero 366MB mmap lookups in hot loop).
        let completed = runBeamLoop()
        if !completed { return ([], baseline) }
        let finalPathsRaw = beams[graph.count].map { reconstructPath($0) }
        if shouldSaveBeamLayers, let key = beamCacheKey, let info = incrementalBeamInfo {
            savedLayers[graph.count] = finalPathsRaw
            cache.saveBeamLayers(key: key, digits: info.digits, layers: savedLayers)
        }

        var final = finalPathsRaw.map { path -> Path in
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

        // Pass 2: Two-Pass WanxiangGrammar N-Best Rerank over surviving complete paths.
        // - Full 366 MB grammar: applies exact-pinyin collocation scoring and length-normalized T9 scoring.
        // - Pruned iOS WanxiangLite.gram (`isLite == true`): uses hit-reward / soft-miss calibration so
        //   pruned entries are treated as neutral (never penalizing rare valid words) while matched
        //   word-level collocations still boost fluent sentences cleanly.
        if let g = activeGrammar, final.count > 1,
           (!g.isLite || exactPinyinMode || (final.first?.letters.count ?? 0) >= 3) {
            let isLiteGram = g.isLite
            // Sort Pass 1 paths first so Pass 2 reranks the top survivors
            // while deduplicating shared prefix lookups against the mmap grammar.
            final.sort { $0.score > $1.score }
            let rerankLimit: Int
            if exactPinyinMode {
                rerankLimit = min(final.count, (isSentenceProfile || !isLiteGram) ? 28 : 20)
            } else {
                rerankLimit = min(final.count, (isSentenceProfile || !isLiteGram) ? 24 : 12)
            }
            struct Pass2GramKey: Hashable {
                let ctx: String
                let word: String
                let isRear: Bool
            }
            let leadingCtxChars = Array(context.letters.suffix(4).map(\.char))
            let refLen = Double(final.first?.letters.count ?? 1)
            g.withReader { maybeReader in
                guard let reader = maybeReader else { return }
                var gramCache = [Pass2GramKey: Double]()
                gramCache.reserveCapacity(rerankLimit * 8)
                for idx in 0..<rerankLimit {
                    let pathLetters = final[idx].letters
                    let n = pathLetters.count
                    guard n > 0 else { continue }
                    var gramSum = 0.0
                    var gramTotal = 0
                    var pos = 0
                    var history = leadingCtxChars
                    while pos < n {
                        // Greedy longest known dictionary word (2..4 chars) using zero-alloc packed IDs.
                        var segLen = 1
                        let maxTry = min(4, n - pos)
                        if maxTry >= 2 {
                            for len in stride(from: maxTry, through: 2, by: -1) {
                                var key: UInt64 = 0
                                var allValid = true
                                for j in pos..<(pos + len) {
                                    let cid = pathLetters[j].id
                                    if cid <= 0 {
                                        allValid = false
                                        break
                                    }
                                    key = (key << 12) | UInt64(cid)
                                }
                                if allValid && phraseTier(key, in: words) >= 4 {
                                    segLen = len
                                    break
                                }
                            }
                        }
                        let segWord: String
                        if segLen == 1 {
                            segWord = String(pathLetters[pos].char)
                        } else {
                            var segChars: [Character] = []
                            segChars.reserveCapacity(segLen)
                            for j in pos..<(pos + segLen) {
                                segChars.append(pathLetters[j].char)
                            }
                            segWord = String(segChars)
                        }
                        let isRear = (pos + segLen == n)
                        let ctxStr = history.isEmpty ? "" : String(history.suffix(4))
                        let key = Pass2GramKey(ctx: ctxStr, word: segWord, isRear: isRear)
                        let gs: Double
                        if let cachedScore = gramCache[key] {
                            gs = cachedScore
                        } else {
                            let computed = reader.score(context: ctxStr, word: segWord, isRear: isRear)
                            gramCache[key] = computed
                            gs = computed
                        }
                        if isLiteGram {
                            // Pruned grammar (26.9 MB / 3.49M word collocations): reward matched
                            // word-level collocations cleanly while keeping pruned misses neutral.
                            // Use stronger word-collocation weight on clean exact-pinyin paths (same
                            // char count), and keep conservative weight on fuzzy/initial paths so
                            // longer multi-word splits never overpower shorter exact/typo targets.
                            if exactPinyinMode {
                                if gs > grammarMissThreshold {
                                    let isCleanExact = (final[idx].initialCount == 0 && final[idx].editCount == 0)
                                    if segLen == 1 {
                                        gramTotal += max(0, Int((gs + 9.5) * (isCleanExact ? 1.4 : 1.2)))
                                    } else {
                                        let baseScale = isCleanExact ? 2.5 : 2.0
                                        let stepScale = isCleanExact ? 1.2 : 1.0
                                        let scale = baseScale + Double(segLen - 2) * stepScale
                                        gramTotal += max(0, Int((gs + 10.5) * scale))
                                    }
                                }
                            } else {
                                if gs > grammarMissThreshold {
                                    let val = max(0.0, min(6.0, gs + 10.0))
                                    gramSum += val * Double(segLen)
                                }
                            }
                        } else if exactPinyinMode {
                            if segLen == 1 {
                                gramTotal += gs > grammarMissThreshold ? max(-7, Int((gs + 1.0) * 4.0)) : -8
                            } else {
                                let scale = 6.0 + Double(segLen - 2) * 3.0
                                let miss = -14 - (segLen - 2) * 4
                                gramTotal += gs > grammarMissThreshold ? max(miss + 1, Int((gs + 2.0) * scale)) : miss
                            }
                        } else {
                            let val: Double = gs > grammarMissThreshold ? max(-11.0, min(8.0, gs + 4.5)) : -12.0
                            let lenWeight = segLen >= 2 ? Double(segLen) * 1.15 : 1.0
                            gramSum += val * lenWeight
                        }
                        for j in pos..<(pos + segLen) {
                            history.append(pathLetters[j].char)
                        }
                        pos += segLen
                    }
                    if exactPinyinMode {
                        final[idx].score += gramTotal
                    } else {
                        let avgPerChar = gramSum / Double(n)
                        let multiplier: Double
                        if isLiteGram {
                            multiplier = refLen >= 5.0 ? 1.4 : 1.05
                        } else {
                            multiplier = 4.2
                        }
                        final[idx].score += Int((avgPerChar * refLen * multiplier).rounded())
                    }
                }
            }
            if rerankLimit < final.count {
                final = Array(final.prefix(rerankLimit))
            }
        }
        final.sort { $0.score > $1.score }

        // Pass 2b: Low-confidence Top-8 holistic sliding-window collocation reranker (segmentation-agnostic).
        // Only triggers when Top-1 and Top-2 are close so strong DAG winners incur zero overhead,
        // while close ties across word boundaries get broken by holistic 2..=5 char collocation density.
        if let g = activeGrammar, final.count >= 2, final[0].letters.count >= 4 {
            let marginThreshold = exactPinyinMode ? (g.isLite ? 52 : 64) : (g.isLite ? 28 : 60)
            if final[0].score - final[1].score <= marginThreshold {
                let k = min(final.count, 8)
                let ctxPrefix = String(context.letters.suffix(2).map(\.char))
                let ctxLen = ctxPrefix.unicodeScalars.count
                var gramSums = [Double](repeating: 0.0, count: k)
                var maxGram = -Double.infinity
                g.withReader { maybeReader in
                    guard let reader = maybeReader else { return }
                    for i in 0..<k {
                        let text = ctxPrefix + String(final[i].letters.map(\.char))
                        let scalars = text.unicodeScalars
                        var bounds: [String.UnicodeScalarView.Index] = []
                        bounds.reserveCapacity(scalars.count + 1)
                        var idx = scalars.startIndex
                        while idx < scalars.endIndex {
                            bounds.append(idx)
                            idx = scalars.index(after: idx)
                        }
                        bounds.append(scalars.endIndex)
                        let totalC = bounds.count - 1
                        var gSum = 0.0
                        for start in 0..<totalC {
                            let maxL = min(5, totalC - start)
                            guard maxL >= 2 else { continue }
                            for len in 2...maxL {
                                let end = start + len
                                if end <= ctxLen { continue }
                                let sub = text[bounds[start]..<bounds[end]].unicodeScalars
                                if let raw = reader.rawValue(for: sub) {
                                    let v = Double(raw) / WanxiangGrammar.valueScale
                                    let base: Double
                                    let w: Double
                                    switch len {
                                    case 2: base = 10.0; w = 0.20
                                    case 3: base = 14.2; w = 0.55
                                    case 4: base = 17.5; w = 0.95
                                    default: base = 20.5; w = 1.25
                                    }
                                    gSum += (0.35 + max(0.0, v - base) * 0.30) * w
                                }
                            }
                        }
                        gramSums[i] = gSum
                        if gSum > maxGram { maxGram = gSum }
                    }
                }
                if maxGram.isFinite {
                    let scale = exactPinyinMode ? 4.8 : 3.5
                    let maxPenalty = exactPinyinMode ? 22.0 : 14.0
                    for i in 0..<k {
                        let delta = max(-maxPenalty, min(0.0, (gramSums[i] - maxGram) * scale))
                        final[i].score += Int(delta.rounded())
                    }
                    final[0..<k].sort { $0.score > $1.score }
                }
            }
        }
        return (final, baseline)
    }

    /// Selects up to `maxCount` full-span sentences while suppressing near-duplicate single-char
    /// variants at the same character position (e.g. 点过之/置/知/质/致) so alternative word
    /// segmentations (e.g. 点果汁) can surface within Top-5. Top-1 is always preserved verbatim.
    internal static func selectDiverseTopSentences(
        _ paths: [Path],
        maxCount: Int,
        scoreFloor: Int,
        minGuaranteedFull: Int = 0,
        relaxedFloor: Int? = nil,
        relaxDiversity: Bool = false
    ) -> [Path] {
        guard !paths.isEmpty, maxCount > 0 else { return [] }
        let top = paths[0]
        var selected: [Path] = [top]
        var overflow: [Path] = []
        var singleDiffCounts: [Int: Int] = [:]
        var tailOnlyVariants = 0
        let topChars = top.letters.map(\.char)
        let isLongSentence = topChars.count >= 5
        let maxSingleTweaksAtPos = relaxDiversity
            ? (isLongSentence ? 2 : 3)
            : (isLongSentence ? 1 : 2)
        let maxTailOnlyVariants = relaxDiversity ? 2 : 1
        let hardFloor = relaxedFloor ?? scoreFloor

        for path in paths.dropFirst() {
            guard selected.count < maxCount else { break }
            let withinPrimary = path.score >= scoreFloor
            let withinRelaxed = selected.count < minGuaranteedFull && path.score >= hardFloor
            guard withinPrimary || withinRelaxed else { break }

            let chars = path.letters.map(\.char)
            if chars.count == topChars.count, chars.count >= 2 {
                var diffCount = 0
                var diffPos = -1
                var firstDiffPos = chars.count
                for idx in 0..<chars.count where chars[idx] != topChars[idx] {
                    if diffCount == 0 { firstDiffPos = idx }
                    diffCount += 1
                    diffPos = idx
                    if diffCount > 2 { break }
                }
                if diffCount == 1 {
                    let seenAtPos = singleDiffCounts[diffPos, default: 0]
                    // Allow at most 1 (long) or 2 (short) single-char tweaks at the same slot before deferring to overflow.
                    if seenAtPos >= maxSingleTweaksAtPos {
                        overflow.append(path)
                        continue
                    }
                    singleDiffCounts[diffPos] = seenAtPos + 1
                } else if isLongSentence && diffCount == 2 && firstDiffPos >= chars.count - 2 {
                    // Suppress repetitive 2-char tail homophone tweaks on long sentences (e.g. 吃火锅/吃货过/吃货果).
                    if tailOnlyVariants >= maxTailOnlyVariants {
                        overflow.append(path)
                        continue
                    }
                    tailOnlyVariants += 1
                }
            }
            selected.append(path)
        }

        if selected.count < maxCount && !overflow.isEmpty {
            for path in overflow {
                guard selected.count < maxCount else { break }
                selected.append(path)
            }
        }
        return selected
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

    /// Injects T9 pure-initial (2..4 digits) and trailing-initial (full_syllable + 1 initial digit)
    /// word hyperedges into `wordGraph` so T9 mixed-abbreviation sentences benefit from word collocations
    /// and `WanxiangGrammar`.
    private func appendT9AbbrevWordEdges(
        locksCount: Int,
        digits: String,
        charGraph: [[Edge]],
        into wordGraph: inout [[WordEdge]]
    ) {
        let totalNodes = charGraph.count
        let trailingMap = abbreviationIndexes().trailing
        var shortCache: [String: [ShortInitialEntry]] = [:]
        func cachedShort(_ key: String) -> [ShortInitialEntry] {
            if let hit = shortCache[key] { return hit }
            let entries = lookupExactAbbrevs(digits: key)
            shortCache[key] = entries
            return entries
        }

        var node = locksCount
        for chunk in digits.split(separator: "'") {
            let chunkChars = Array(chunk)
            let chunkLen = chunkChars.count
            for localStart in 0..<chunkLen {
                let startNode = node + localStart
                guard startNode < totalNodes, !charGraph[startNode].isEmpty else { continue }
                var seenAtStart = Set<String>()

                // 1. High-confidence trailing-initial mixed words (e.g. "64648" -> 明天, "5468" -> 今天, len 3..8)
                let maxTrail = min(8, chunkLen - localStart)
                if maxTrail >= 3 {
                    for span in 3...maxTrail {
                        let endNode = startNode + span
                        guard endNode == totalNodes || (endNode < totalNodes && !charGraph[endNode].isEmpty) else { continue }
                        let key = String(chunkChars[localStart..<(localStart + span)])
                        guard let entries = trailingMap[key] else { continue }
                        for entry in entries.prefix(3) where entry.priority >= 80 {
                            guard seenAtStart.insert("\(endNode):\(entry.text)").inserted else { continue }
                            let letters = entry.text.compactMap { byChar[$0] }
                            guard letters.count == entry.text.count else { continue }
                            let wKey = Self.packWordKey(letters)
                            let tier = max(6, min(14, entry.priority / 10))
                            wordGraph[startNode].append(
                                WordEdge(end: endNode, letters: letters, tier: tier, wordKey: wKey, penalty: -14, initialCount: 1)
                            )
                        }
                    }
                }

                // 2. Curated high-frequency 3..4 digit pure-initial words (e.g. "976" -> 为什么, "2497" -> 不好意思)
                let maxPure = min(4, chunkLen - localStart)
                if maxPure >= 3 {
                    for span in 3...maxPure {
                        let endNode = startNode + span
                        guard endNode == totalNodes || (endNode < totalNodes && !charGraph[endNode].isEmpty) else { continue }
                        let key = String(chunkChars[localStart..<(localStart + span)])
                        let entries = cachedShort(key)
                        let penalty = span == 3 ? -26 : -34
                        for entry in entries.prefix(2) where entry.priority >= 115 {
                            guard seenAtStart.insert("\(endNode):\(entry.text)").inserted else { continue }
                            let letters = entry.text.compactMap { byChar[$0] }
                            guard letters.count == entry.text.count else { continue }
                            let wKey = Self.packWordKey(letters)
                            let tier = max(6, min(14, entry.priority / 10))
                            wordGraph[startNode].append(
                                WordEdge(end: endNode, letters: letters, tier: tier, wordKey: wKey, penalty: penalty, initialCount: span)
                            )
                        }
                    }
                }
            }
            node += chunkLen
        }
    }

    func hasExactFullSyllable(for digits: String) -> Bool {
        byDigits[digits]?.isEmpty == false
    }

    func rankMixedAbbreviation(
        _ candidates: [Candidate],
        locks: [T9LockedSegment],
        digits: String,
        context: Context = .sentenceStart,
        hasValidFullPrimary: Bool = false,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot? = nil,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot? = nil,
        decodingProfile: DecodingProfile = .daily,
        trailingInitialOnly: Bool = false,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate] {
        guard !isCancelled() else { return candidates }
        let graph = edges(locks: locks, digits: digits, allowInitials: true, trailingInitialOnly: trailingInitialOnly)
        guard !graph.isEmpty, !graph[0].isEmpty else { return candidates }
        let (final, _) = data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)
            var wordGraph = buildWordEdges(
                locks: locks,
                digits: digits,
                charGraph: graph,
                words: words,
                freqSnapshot: freqSnapshot
            )
            if !trailingInitialOnly {
                appendT9AbbrevWordEdges(
                    locksCount: locks.count,
                    digits: digits,
                    charGraph: graph,
                    into: &wordGraph
                )
            }
            return decode(
                graph,
                wordGraph: wordGraph,
                native: [],
                context: context,
                freqSnapshot: freqSnapshot,
                predSnapshot: predSnapshot,
                grammar: Self.wanxiangGrammar,
                budgetLimit: 240_000,
                heuristicBudgetLimit: 140_000,
                isCancelled: isCancelled,
                table: table,
                words: words
            )
        }
        guard !isCancelled() else { return candidates }
        guard let best = final.first else { return candidates }
        var ranked = candidates
        var added = 0
        let maxAdded = hasValidFullPrimary ? 1 : 2
        for path in final {
            guard added < maxAdded, (2...24).contains(path.letters.count),
                  path.score >= best.score - 24 else { break }
            let text = String(path.letters.map(\.char))
            guard !ranked.contains(where: { $0.text == text }) else { continue }
            let tier = phraseTier(text)
            if path.initialCount >= 2, path.letters.count <= 4, tier < 7 {
                continue
            }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            if !hasValidFullPrimary {
                // Exact T9 digits could not form a valid full-span sentence; mixed-abbrev DAG result
                // is already scored by unified decode() + WanxiangGrammar.
                ranked.insert(
                    Candidate(index: Candidate.abbreviationIndex - added, text: text, comment: reading),
                    at: added == 0 ? 0 : min(1 + added, ranked.count)
                )
                added += 1
                continue
            }
            guard let lmScore = phraseScore(text, context: context) else { continue }
            let effectiveScore = lmScore + path.totalPenalty + (tier > 0 ? tier * 2 : 0)
            let minThreshold = -34 * path.letters.count - (path.initialCount > 0 ? 12 : 0)
            guard effectiveScore >= minThreshold else { continue }
            // When a valid full-pinyin primary already exists, never displace slot 0 or crowd the
            // first screen (slots 0..4) in daily mode; sentence profile surfaces high-confidence
            // abbreviations right behind slot 0.
            let baseSlot = decodingProfile == .sentence ? 1 : 5
            let insertAt = min(baseSlot + added, ranked.count)
            ranked.insert(
                Candidate(index: Candidate.abbreviationIndex - added, text: text, comment: reading),
                at: insertAt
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
        decodingProfile: DecodingProfile = .daily,
        personalWordBonus: (String) -> Int = { _ in 0 }
    ) -> [Candidate] {
        guard let entries = abbreviationIndexes().trailing[digits], !entries.isEmpty else { return candidates }
        let existing = Set(candidates.map(\.text))
        let primary = candidates.first
        let primaryScore = primary.flatMap { phraseScore($0.text, context: context) }
        let primaryIsFrequentWord = primary.map { phraseTier($0.text) >= 7 } ?? false
        let hasExactFullSyllable = (byDigits[digits]?.isEmpty == false)
        let primaryIsExactFullPinyin: Bool = {
            guard let first = primary, let comment = first.comment else { return false }
            return T9PinyinSession.digits(for: comment) == digits
        }()
        let hasFullPinyinMatch = hasExactFullSyllable || primaryIsExactFullPinyin

        var scored: [(entry: ShortInitialEntry, score: Int, userBonus: Int)] = []
        for entry in entries {
            // Skip only if already #1 (or already present when full-pinyin matched); allow
            // promoting a lower-ranked word-level prefix completion (e.g. `是不是` for `744287`).
            if entry.text == primary?.text { continue }
            if hasFullPinyinMatch && existing.contains(entry.text) { continue }
            guard let lm = phraseScore(entry.text, context: context) else { continue }
            let uBonus = personalWordBonus(entry.text)
            if hasFullPinyinMatch && entry.priority < 100 && uBonus <= 0 {
                continue
            }
            scored.append((entry, lm + entry.priority / 8 + uBonus, uBonus))
        }
        guard !scored.isEmpty else { return candidates }
        scored.sort { $0.score > $1.score }

        var result = candidates
        var added = 0
        let maxInsert = hasFullPinyinMatch ? (digits.count == 2 ? 2 : 1) : 2
        for item in scored {
            guard added < maxInsert else { break }
            let expectedLen = item.entry.text.count
            let primaryIsSameLength = primary?.text.count == expectedLen
            if let pScore = primaryScore, primaryIsSameLength, item.score < pScore - 16 { continue }
            if primaryScore == nil, item.score < -105 { continue }

            let promote: Bool
            if added == 0, !hasFullPinyinMatch {
                // `hasFullPinyinMatch == false` means exact typed digits do NOT form a complete
                // full-pinyin reading (e.g. `744287` = `shi bu s` where primary is only a 5-digit
                // prefix `是不`, or `64648` = `ming t` where primary is a 4-digit char `明`).
                // Promote a high-frequency full-coverage trailing-initial word (`是不是` / `明天`)
                // ahead of partial prefixes.
                if primaryIsSameLength, let pScore = primaryScore {
                    let promoteMargin = primaryIsFrequentWord ? 28 : 16
                    promote = item.score >= pScore + promoteMargin
                } else {
                    promote = item.entry.priority >= 70
                }
            } else {
                promote = false
            }
            let synth = Candidate(
                index: Candidate.abbreviationIndex - added,
                text: item.entry.text,
                comment: item.entry.reading
            )
            let insertAt: Int
            if promote {
                insertAt = 0
            } else if hasFullPinyinMatch {
                let baseSlot = (item.userBonus > 0 || decodingProfile == .sentence) ? 2 : 5
                insertAt = min(baseSlot + added, result.count)
            } else {
                insertAt = min(1 + added, result.count)
            }
            if let dupIdx = result.firstIndex(where: { $0.text == item.entry.text }) {
                if dupIdx <= insertAt { continue }
                result.remove(at: dupIdx)
            }
            result.insert(synth, at: min(insertAt, result.count))
            added += 1
        }
        return result
    }


    /// Merges 2-, 3-, and 4-key pure-initial high-frequency chat words & idioms (e.g. `59` -> `可以`,
    /// `99` -> `微信`, `97` -> `一起`, `64` -> `你好`, `976` -> `为什么`, `2497` -> `不好意思`, `7755` -> `生日快乐`).
    /// Preserves genuine full-pinyin candidates on the first screen (slots 0..4) whenever the digits
    /// match a valid full syllable or full-pinyin word; pure-initial abbreviations only surface in
    /// front when no full-pinyin parse exists or the user has explicitly learned them.
    func mergingShortInitials(
        digits: String,
        into candidates: [Candidate],
        context: Context = .sentenceStart,
        decodingProfile: DecodingProfile = .daily,
        personalWordBonus: (String) -> Int = { _ in 0 }
    ) -> [Candidate] {
        let entries = lookupExactAbbrevs(digits: digits)
        guard !entries.isEmpty else { return candidates }
        let hasExactFullSyllable = (byDigits[digits]?.isEmpty == false)
        let primaryIsExactFullPinyin: Bool = {
            guard let first = candidates.first, let comment = first.comment else { return false }
            return T9PinyinSession.digits(for: comment) == digits
        }()
        let hasFullPinyinMatch = hasExactFullSyllable || primaryIsExactFullPinyin

        let minPriorityWhenFullMatch = digits.count == 2 ? 115 : 122
        let scored: [(entry: ShortInitialEntry, total: Int, userBonus: Int)] = entries.compactMap { entry in
            let userBonus = personalWordBonus(entry.text)
            if hasFullPinyinMatch && entry.priority < minPriorityWhenFullMatch && userBonus <= 0 {
                return nil
            }
            let ctxGain: Int
            if context.hasPrecedingText, let lm = phraseScore(entry.text, context: context) {
                ctxGain = max(-20, min(30, lm / 6))
            } else {
                ctxGain = 0
            }
            return (entry, entry.priority + ctxGain + userBonus, userBonus)
        }.sorted { $0.total > $1.total }

        guard !scored.isEmpty else { return candidates }
        var result = candidates
        let canPromoteTop = !hasFullPinyinMatch
        var insertedVirtual = 0
        var placed = 0
        let maxInsert = hasFullPinyinMatch ? (digits.count == 2 ? 2 : 1) : 2
        for item in scored.prefix(maxInsert) {
            if !hasFullPinyinMatch && placed > 0 && item.entry.priority < 110 && item.userBonus <= 0 {
                continue
            }
            let targetIndex: Int
            let minPromotePriority = digits.count == 4 ? 124 : 120
            if placed == 0 && canPromoteTop && item.entry.priority >= minPromotePriority {
                targetIndex = 0
            } else if hasFullPinyinMatch {
                let baseSlot = (item.userBonus > 0 || decodingProfile == .sentence) ? 2 : 5
                targetIndex = min(baseSlot + placed, result.count)
            } else {
                targetIndex = min(1 + placed, result.count)
            }
            if let existingIdx = result.firstIndex(where: { $0.text == item.entry.text }) {
                // Already in candidate list: only promote if it belongs ahead of its current slot.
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
                let matches = lookupWordLattice(key, digitsSlice: slice, in: words, limit: 12)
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

    /// Lazily-built syllable-level T9 fuzzy lookup tables (~260 valid T9 digit syllables, < 1 ms build).
    private final class T9FuzzyTables: @unchecked Sendable {
        let transpositionMap: [String: [String]]
        let neighborInvalidMap: [String: [(target: String, pos: Int, dx: Int, dy: Int, isOrtho: Bool)]]
        let neighborValidMap: [String: [(target: String, pos: Int, dx: Int, dy: Int, isOrtho: Bool)]]

        private static let lock = NSLock()
        private static var cached: T9FuzzyTables?
        private static var cachedCount = 0

        static func shared(for byDigits: [String: [Letter]]) -> T9FuzzyTables {
            lock.lock()
            if let existing = cached, cachedCount == byDigits.count {
                lock.unlock()
                return existing
            }
            lock.unlock()
            let built = T9FuzzyTables(byDigits: byDigits)
            lock.lock()
            cached = built
            cachedCount = byDigits.count
            lock.unlock()
            return built
        }

        static func releaseMemory() {
            lock.lock()
            cached = nil
            cachedCount = 0
            lock.unlock()
        }

        private init(byDigits: [String: [Letter]]) {
            var trans: [String: [String]] = [:]
            var nbInvalid: [String: [(target: String, pos: Int, dx: Int, dy: Int, isOrtho: Bool)]] = [:]
            var nbValid: [String: [(target: String, pos: Int, dx: Int, dy: Int, isOrtho: Bool)]] = [:]

            let ranked = byDigits
                .map { (d: $0.key, topPrior: $0.value.first?.prior ?? -100) }
                .sorted { $0.topPrior > $1.topPrior }

            func insertStr(_ target: String, into map: inout [String: [String]], key: String, limit: Int) {
                var list = map[key] ?? []
                if list.count < limit, !list.contains(target) {
                    list.append(target)
                    map[key] = list
                }
            }

            for item in ranked {
                let d = item.d
                let chars = Array(d)
                let n = chars.count

                // 1. Adjacent digit transposition (len 2..6)
                if n >= 2 {
                    for i in 0..<(n - 1) where chars[i] != chars[i + 1] {
                        var copy = chars
                        copy.swapAt(i, i + 1)
                        let v = String(copy)
                        if byDigits[v] == nil {
                            insertStr(d, into: &trans, key: v, limit: 3)
                        }
                    }
                }

                // 2. Orthogonal T9 neighbor substitution (len 2..6 -> invalid or valid digit string)
                if n >= 2 {
                    for i in 0..<n {
                        guard let nbs = T9SentenceDecoder.t9Neighbors[chars[i]] else { continue }
                        for nb in nbs where nb.isOrthogonal {
                            var copy = chars
                            copy[i] = nb.digit
                            let v = String(copy)
                            if byDigits[v] == nil {
                                var list = nbInvalid[v] ?? []
                                if list.count < 4, !list.contains(where: { $0.target == d }) {
                                    // Note: from typed nb.digit back to target chars[i], vector is (-nb.dx, -nb.dy)
                                    list.append((d, i, -nb.dx, -nb.dy, nb.isOrthogonal))
                                    nbInvalid[v] = list
                                }
                            } else if n <= 5, v != d {
                                var list = nbValid[v] ?? []
                                if list.count < 2, !list.contains(where: { $0.target == d }) {
                                    list.append((d, i, -nb.dx, -nb.dy, nb.isOrthogonal))
                                    nbValid[v] = list
                                }
                            }
                        }
                    }
                }
            }

            self.transpositionMap = trans
            self.neighborInvalidMap = nbInvalid
            self.neighborValidMap = nbValid
        }
    }

    private func mergedT9Letters(forDigitSyllables syls: [String], maxPerSyl: Int, totalLimit: Int) -> [Letter] {
        var bestByID: [Int: Letter] = [:]
        bestByID.reserveCapacity(totalLimit * 2)
        for s in syls {
            guard let list = byDigits[s] else { continue }
            for letter in list.prefix(maxPerSyl) {
                if let existing = bestByID[letter.id] {
                    if letter.prior > existing.prior { bestByID[letter.id] = letter }
                } else {
                    bestByID[letter.id] = letter
                }
            }
        }
        return Array(bestByID.values.sorted { $0.prior > $1.prior }.prefix(totalLimit))
    }

    /// Builds a unified T9 digit DAG supporting exact syllables, syllable-level transposition,
    /// orthogonal neighbor substitution (with optional touch-offset adjustment),
    /// and optional initial edges across arbitrary lengths up to 76 digits.
    private func buildT9UnifiedFuzzyGraph(
        locks: [T9LockedSegment],
        digits: String,
        touches: [LetterTouch?],
        allowInitials: Bool,
        allowTypo: Bool
    ) -> [[Edge]] {
        let tables = allowTypo ? T9FuzzyTables.shared(for: byDigits) : nil
        var graph = [[Edge]]()
        for lock in locks {
            guard let choices = byPinyin[lock.pinyin] else { return [] }
            graph.append([Edge(end: graph.count + 1, choices: choices, penalty: 0, isInitial: false, editDelta: 0)])
        }

        let chars = Array(digits)
        let n = chars.count
        let alignedTouches = touches.count == n ? touches : []
        let baseOffset = graph.count

        for i in 0..<n {
            var nodeEdges: [Edge] = []
            let remaining = n - i

            // 1. Exact T9 syllable edges (len 1..6)
            for len in 1...min(6, remaining) {
                let key = String(chars[i..<(i + len)])
                if let choices = byDigits[key] {
                    nodeEdges.append(Edge(end: baseOffset + i + len, choices: choices, penalty: 0, isInitial: false, editDelta: 0))
                    // 1b. Orthogonal neighbor substitution when mistyped digits accidentally land on another valid T9 syllable
                    if let tables, len >= 2, len <= 5, let nbEntries = tables.neighborValidMap[key] {
                        let targets = nbEntries.map(\.target)
                        let merged = mergedT9Letters(forDigitSyllables: targets, maxPerSyl: 6, totalLimit: 10)
                        if !merged.isEmpty {
                            var bestTouchBonus = 0
                            if !alignedTouches.isEmpty {
                                for nb in nbEntries {
                                    let tIdx = i + nb.pos
                                    if tIdx < alignedTouches.count {
                                        bestTouchBonus = max(bestTouchBonus, Self.touchAdjustment(for: alignedTouches[tIdx], dx: nb.dx, dy: nb.dy))
                                    }
                                }
                            }
                            let pen = min(-12, -20 + bestTouchBonus)
                            nodeEdges.append(Edge(end: baseOffset + i + len, choices: merged, penalty: pen, isInitial: false, editDelta: 1))
                        }
                    }
                } else if let tables, len >= 2 {
                    // 2. Adjacent digit transposition
                    if let transTargets = tables.transpositionMap[key] {
                        let merged = mergedT9Letters(forDigitSyllables: transTargets, maxPerSyl: 10, totalLimit: 14)
                        if !merged.isEmpty {
                            nodeEdges.append(Edge(end: baseOffset + i + len, choices: merged, penalty: -13, isInitial: false, editDelta: 1))
                        }
                    }
                    // 3. Orthogonal neighbor substitution (adjusted by touch offset if present)
                    if let nbEntries = tables.neighborInvalidMap[key] {
                        let targets = nbEntries.map(\.target)
                        let merged = mergedT9Letters(forDigitSyllables: targets, maxPerSyl: 8, totalLimit: 14)
                        if !merged.isEmpty {
                            var bestTouchBonus = 0
                            if !alignedTouches.isEmpty {
                                for nb in nbEntries {
                                    let tIdx = i + nb.pos
                                    if tIdx < alignedTouches.count {
                                        bestTouchBonus = max(bestTouchBonus, Self.touchAdjustment(for: alignedTouches[tIdx], dx: nb.dx, dy: nb.dy))
                                    }
                                }
                            }
                            let pen = min(-8, -16 + bestTouchBonus)
                            nodeEdges.append(Edge(end: baseOffset + i + len, choices: merged, penalty: pen, isInitial: false, editDelta: 1))
                        }
                    }
                }
            }

            // 4. Optional initial digit edges
            if allowInitials, let initials = byInitialDigit[chars[i]] {
                nodeEdges.append(Edge(end: baseOffset + i + 1, choices: initials, penalty: tuning.initialPenalty, isInitial: true, editDelta: 0))
            }

            graph.append(nodeEdges)
        }

        // Prune to nodes/edges that lie on a complete path from 0 to graph.count
        let totalNodes = graph.count
        guard totalNodes > 0, !graph[0].isEmpty else { return [] }
        var fwd = [Bool](repeating: false, count: totalNodes + 1)
        fwd[0] = true
        for i in 0..<totalNodes where fwd[i] {
            for e in graph[i] { fwd[e.end] = true }
        }
        guard fwd[totalNodes] else { return [] }
        var bwd = [Bool](repeating: false, count: totalNodes + 1)
        bwd[totalNodes] = true
        for i in stride(from: totalNodes - 1, through: 0, by: -1) {
            guard fwd[i] else { graph[i] = []; continue }
            var kept: [Edge] = []
            for e in graph[i] where bwd[e.end] {
                kept.append(e)
                bwd[i] = true
            }
            graph[i] = kept
        }
        return graph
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
            if strength == .standard && exactTier >= 5 { return candidates }
            if strength == .enhanced && exactTier >= 7 { return candidates }
            exactLM = phraseScore(first.text, context: context)
            if let lm = exactLM, first.text.count >= 2 {
                let perCharFloor: Int
                if strength == .enhanced {
                    perCharFloor = first.text.count >= 5 ? -28 : -22
                } else {
                    perCharFloor = first.text.count >= 5 ? -34 : -26
                }
                let hasWeakSeam: Bool = {
                    guard first.text.count >= 3 else { return false }
                    let firstLetters = first.text.compactMap { byChar[$0] }
                    guard firstLetters.count == first.text.count else { return false }
                    return data.withUnsafeBytes { bytes -> Bool in
                        let table = bytes.bindMemory(to: UInt32.self)
                        var covered = [Bool](repeating: false, count: firstLetters.count)
                        for idx in 0..<(firstLetters.count - 1) {
                            let two = String([firstLetters[idx].char, firstLetters[idx + 1].char])
                            if phraseTier(two) >= 4 {
                                covered[idx] = true
                                covered[idx + 1] = true
                            }
                        }
                        for idx in 0..<firstLetters.count where !covered[idx] {
                            let cur = firstLetters[idx]
                            let badLeft = idx > 0 && transition(table, 0, firstLetters[idx - 1].id, cur.id) <= -7
                            let badRight = (idx + 1 < firstLetters.count) && transition(table, 0, cur.id, firstLetters[idx + 1].id) <= -7
                            if (badLeft && badRight) || (cur.prior < -22 && (badLeft || badRight)) {
                                return true
                            }
                        }
                        return false
                    }
                }()
                if !hasWeakSeam && lm >= perCharFloor * first.text.count { return candidates }
            }
        }

        // Fast-path for mid-syllable typing on long T9 input: when a long prefix (>= 8 digits)
        // already segments cleanly as exact T9 syllables and the remaining 1..3 digits form a valid
        // prefix of a Mandarin T9 syllable (e.g. typing `ni hao wo jin ti(an)`), the user is
        // mid-syllable rather than making a typo — skip expensive full-span fuzzy DAG work.
        if !exactCoversAll && locks.isEmpty && digits.count >= 10 {
            let dChars = Array(digits)
            let dn = dChars.count
            var reach = [Bool](repeating: false, count: dn + 1)
            reach[0] = true
            var furthest = 0
            for i in 0..<dn where reach[i] {
                let maxL = min(6, dn - i)
                for l in 1...maxL {
                    let sub = String(dChars[i..<(i + l)])
                    if byDigits[sub] != nil {
                        if !reach[i + l] {
                            reach[i + l] = true
                            if i + l > furthest { furthest = i + l }
                        }
                    }
                }
            }
            let tailLen = dn - furthest
            if furthest >= 8 && (1...3).contains(tailLen) {
                let tailStr = String(dChars[furthest..<dn])
                let isValidDigitPrefix = byDigits.keys.contains { $0.hasPrefix(tailStr) }
                if isValidDigitPrefix {
                    return candidates
                }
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
            let editCount: Int
            let fromUnifiedDAG: Bool
        }

        var bestByText: [String: TypoHit] = [:]
        func record(_ hit: TypoHit) {
            if let prev = bestByText[hit.text], prev.score >= hit.score { return }
            bestByText[hit.text] = hit
        }

        var exactUnifiedScore: Int? = nil

        data.withUnsafeBytes { bytes in
            let table = bytes.bindMemory(to: UInt32.self)
            let words = bytes.bindMemory(to: UInt64.self)

            // Unified T9 Fault-Tolerant DAG (handles arbitrary lengths up to 76 digits and multiple edits
            // in one single-pass Beam Search using the exact same WanxiangGrammar + WordEdge scoring).
            let runUnifiedDAG = !exactCoversAll
                || n <= 24
                || (exactLM ?? Int.min) < -36 * max(1, primary?.text.count ?? 1)
            if runUnifiedDAG {
                let unifiedGraph = buildT9UnifiedFuzzyGraph(
                    locks: locks,
                    digits: digits,
                    touches: alignedTouches,
                    allowInitials: false,
                    allowTypo: true
                )
                if !unifiedGraph.isEmpty, !isCancelled() {
                    let wordGraph = buildWordEdgesUncached(locks: locks, digits: digits, charGraph: unifiedGraph, words: words)
                    let dagBudget = exactCoversAll ? 90_000 : 220_000
                    let dagHeuristic = exactCoversAll ? 55_000 : 140_000
                    let dagBeam = exactCoversAll ? (n > 20 ? 10 : 12) : (n > 44 ? 14 : 18)
                    let locksKey = locks.map(\.pinyin).joined(separator: ",")
                    let personalVer = freqSnapshot?.version ?? 0
                    let fuzzyBeamInfo: (locksKey: String, digits: String, personalVersion: Int)? =
                        !digits.contains("'")
                        ? (locksKey: "t9fuzzy:\(locksKey)", digits: digits, personalVersion: personalVer)
                        : nil
                    let (paths, _) = decode(
                        unifiedGraph,
                        wordGraph: wordGraph,
                        native: [],
                        context: context,
                        freqSnapshot: freqSnapshot,
                        grammar: Self.wanxiangGrammar,
                        budgetLimit: dagBudget,
                        heuristicBudgetLimit: dagHeuristic,
                        beamWidthOverride: dagBeam,
                        incrementalBeamInfo: fuzzyBeamInfo,
                        isCancelled: isCancelled,
                        table: table,
                        words: words
                    )
                    // Capture the exact-path unified score from the SAME decoder & scoring system
                    // so exact and edited paths are compared strictly apples-to-apples!
                    for path in paths {
                        let text = String(path.letters.map(\.char))
                        if path.editCount == 0 {
                            if exactUnifiedScore == nil || path.score > exactUnifiedScore! {
                                exactUnifiedScore = path.score
                            }
                            continue
                        }
                        guard (2...24).contains(path.letters.count), !existing.contains(text) else { continue }
                        let reading = path.letters.map(\.pinyin).joined(separator: " ")
                        let tier = phraseTier(text)
                        record(TypoHit(
                            text: text,
                            reading: reading,
                            score: path.score,
                            tier: tier,
                            charCount: path.letters.count,
                            editCount: path.editCount,
                            fromUnifiedDAG: true
                        ))
                    }
                }
            }

            // If exactCoversAll was true and the unified beam didn't retain a zero-edit path,
            // explicitly compute the exact path's unified score so we NEVER compare against raw phraseScore.
            if exactCoversAll && exactUnifiedScore == nil {
                let exactGraph = edges(locks: locks, digits: digits)
                if !exactGraph.isEmpty, !exactGraph[0].isEmpty {
                    let exactWG = buildWordEdgesUncached(locks: locks, digits: digits, charGraph: exactGraph, words: words)
                    let (exactPaths, _) = decode(
                        exactGraph,
                        wordGraph: exactWG,
                        native: [],
                        context: context,
                        freqSnapshot: freqSnapshot,
                        grammar: Self.wanxiangGrammar,
                        budgetLimit: 120_000,
                        heuristicBudgetLimit: 80_000,
                        beamWidthOverride: 12,
                        isCancelled: isCancelled,
                        table: table,
                        words: words
                    )
                    exactUnifiedScore = exactPaths.first?.score
                }
            }

            // Stage 1: Fast direct word-lattice 1-edit lookup for short 2-4 char words (~0.05 ms).
            // Runs when exact digits did not cover all, when top exact candidate is not a known word
            // (`exactTier < 5`), or when unified DAG found nothing.
            let runStage1All = (!exactCoversAll || bestByText.isEmpty)
            let runStage1Neighbors = runStage1All || exactTier < 5
            if runStage1Neighbors && locks.isEmpty && latticeCount > 0 && n <= 15 {
                func considerWordLattice(_ variant: String, editPenalty: Int, minTier: Int) {
                    guard let key = Self.encodeDigitKey(variant[...]) else { return }
                    let hits = lookupWordLattice(key, digitsSlice: variant[...], in: words, limit: 4)
                    for hit in hits where hit.tier >= minTier {
                        let text = String(hit.letters.map(\.char))
                        guard !existing.contains(text) else { continue }
                        let lm = phraseScoreLocked(hit.letters, context: context, table: table, words: words)
                        let total = lm + hit.tier * 3 + personalWordBonus(text) + editPenalty
                        let reading = hit.letters.map(\.pinyin).joined(separator: " ")
                        record(TypoHit(text: text, reading: reading, score: total, tier: hit.tier, charCount: hit.letters.count, editCount: 1, fromUnifiedDAG: false))
                    }
                }

                var buf = chars
                for i in 0..<n {
                    let orig = chars[i]
                    let touch = i < alignedTouches.count ? alignedTouches[i] : nil
                    for nb in Self.t9Neighbors[orig] ?? [] where (runStage1All || nb.isOrthogonal) {
                        buf[i] = nb.digit
                        let basePenalty = nb.isOrthogonal ? -14 : -24
                        let touchBonus = Self.touchAdjustment(for: touch, dx: nb.dx, dy: nb.dy)
                        considerWordLattice(String(buf), editPenalty: basePenalty + touchBonus, minTier: nb.isOrthogonal ? 6 : 7)
                    }
                    buf[i] = orig
                }
            }
        }

        let ordered = bestByText.values.sorted { $0.score > $1.score }
        guard let best = ordered.first else { return candidates }

        let exactFallbackScore: Int? = exactCoversAll
            ? exactLM.map { $0 + exactTier * 3 }
            : nil

        var result = candidates
        var added = 0
        var promotedFirst = false
        let maxTypoInsert = (exactCoversAll && (primary?.text.count ?? 0) >= 5) ? 1 : 3
        for hit in ordered {
            guard added < maxTypoInsert else { break }
            if hit.score < best.score - 28 { break }

            let promote: Bool
            if exactCoversAll {
                // Strict exact-path protection using apples-to-apples scoring!
                let baselineScore = hit.fromUnifiedDAG ? exactUnifiedScore : exactFallbackScore
                guard let exactScore = baselineScore else { continue }
                let maxEdits = strength == .enhanced ? 2 : 1
                let promoteMargin = strength == .enhanced ? 26 : 34
                let secondaryMargin = strength == .enhanced ? 8 : 12
                if added == 0 && hit.editCount <= maxEdits && hit.score >= exactScore + promoteMargin {
                    promote = true
                } else if hit.editCount <= maxEdits + 1 && hit.score >= exactScore + secondaryMargin {
                    promote = false
                } else {
                    continue
                }
            } else {
                // Exact typed digits could not form a full-coverage reading (e.g. adjacent mistap or transposed digits).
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
                                     grammar: Self.wanxiangGrammar,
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
