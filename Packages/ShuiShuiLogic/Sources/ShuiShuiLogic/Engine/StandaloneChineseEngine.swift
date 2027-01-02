import Foundation

/// Pure-Swift, zero-`librime` primary Chinese input engine implementing `InputEngineProtocol`.
///
/// Powers all iOS Chinese modes without `librime.xcframework`, LevelDB, or `RimeDataIOS`:
/// - `shuishui_t9`: bypassed via `prefersStandaloneT9 = true` to `T9StandaloneEngine`
/// - `shuishui_pinyin` / `shuishui_pinyin_smart` / `shuishui_pinyin_typo`: unified Syllable-DAG
///   26-key Full Pinyin + typo correction + initial abbreviations + 8105 rare chars
/// - `wubi86`: zero-copy mmap binary-search 86 Wubi table with 4th-key unique auto-commit & 顶屏
public final class StandaloneChineseEngine: InputEngineProtocol {
    private static let defaultPageLimit = 20
    private static let userFreqStorageKey = "ss.standalone.pinyin26.userfreq.v1"
    private static let appliedResetGenKey = "ss.standalone.appliedUserDictResetGeneration"
    private static let maxUserFreqKeys = 3000
    private static let userFreqTrimTarget = 2600
    private static let hansToHant = StringTransform(rawValue: "Hans-Hant")

    private let preferences: PreferencesStore
    private let userDictStore: UserDictionaryStore?
    private let personalFreqStore: T9PersonalFrequencyStore
    private let personalPredictionStore: PersonalPredictionStore
    private let touchOffsetLearner: TouchOffsetLearner
    private let lock = NSLock()

    private struct LearnedCommitRecord {
        let committedText: String
        let userFreqCodes: [(code: String, text: String)]
        let t9Records: [(digits: String, text: String, reading: String?, wasCorrection: Bool)]
        let transitions: [(from: String, to: String)]
        let touchUndoToken: TouchOffsetLearner.UndoToken?
    }
    private var lastLearnedCommit: LearnedCommitRecord?

    private var currentSchema: String = "shuishui_pinyin_smart"
    private var started: Bool = false
    private var enableEmoji: Bool = true
    private var traditionalChinese: Bool = false
    private var enableFuzzyPinyin: Bool = false
    private var decodingProfile: DecodingProfile = .daily
    private var wubiAutoCommit: Bool = true

    // Active composition state
    private var rawInput: String = ""
    private var documentPrecedingContext: String = ""
    private var currentPinyinTouches: [LetterTouch?] = []
    private var committedSegments: [(text: String, raw: String)] = []
    private var cachedPinyinEntries: [Pinyin26Entry] = []
    private var cachedWubiEntries: [Wubi86Table.Entry] = []

    // Lightweight in-memory + UserDefaults (iOS) or SQLite (macOS) personal frequency store
    private var userFreq: [String: [String: Int]] = [:]
    private var userFreqLoaded: Bool = false
    private var userFreqDirty: Bool = false

    /// Configures desktop/external read-only lexicon resources (e.g. `Mandarin_full.t9` and
    /// `wanxiang-lts-zh-hans.gram`) without relying on iOS App Group download containers.
    public static func configureDesktopLexicon(mandarinURL: URL?, grammarURL: URL?) {
        T9SentenceDecoder.configureExternalResources(mandarinURL: mandarinURL, grammarURL: grammarURL)
    }

    public init(
        preferences: PreferencesStore = PreferencesStore(),
        userDictionaryStore: UserDictionaryStore? = nil,
        personalFreqStore: T9PersonalFrequencyStore? = nil,
        touchOffsetLearner: TouchOffsetLearner? = nil
    ) {
        self.preferences = preferences
        #if os(macOS)
        self.userDictStore = userDictionaryStore ?? UserDictionaryStore()
        #else
        self.userDictStore = userDictionaryStore
        #endif
        self.personalFreqStore = personalFreqStore ?? T9PersonalFrequencyStore(defaults: preferences.storageDefaults)
        self.personalPredictionStore = PersonalPredictionStore(defaults: preferences.storageDefaults)
        self.touchOffsetLearner = touchOffsetLearner ?? TouchOffsetLearner(defaults: preferences.storageDefaults)
        self.enableEmoji = preferences.enableEmojiCandidates
        self.traditionalChinese = preferences.traditionalChinese
        self.enableFuzzyPinyin = preferences.enableFuzzyPinyin
        self.decodingProfile = preferences.decodingProfile
    }

    /// Exposes the underlying shared personal frequency store so T9 and 26-key/double-pinyin
    /// share one live in-memory and on-disk learning store with zero cross-keyboard sync delay.
    public var sharedPersonalFrequencyStore: T9PersonalFrequencyStore {
        personalFreqStore
    }

    /// Exposes the shared online per-key 2D touch offset learner.
    public var sharedTouchOffsetLearner: TouchOffsetLearner {
        touchOffsetLearner
    }

    /// Reverts the most recent learned commit (user frequency, personal frequency, bigram transition,
    /// and 2D touch offset update) when the user immediately backspaces the committed text.
    @discardableResult
    public func undoLastLearnedCommit(matchingText text: String? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let record = lastLearnedCommit else { return false }
        if let text, !text.isEmpty, record.committedText != text {
            return false
        }
        lastLearnedCommit = nil
        for item in record.userFreqCodes {
            undoUserFreqLocked(code: item.code, text: item.text)
        }
        for item in record.t9Records {
            personalFreqStore.undoSelection(
                digits: item.digits,
                text: item.text,
                reading: item.reading,
                wasCorrection: item.wasCorrection
            )
        }
        for tr in record.transitions {
            personalPredictionStore.undoTransition(from: tr.from, to: tr.to)
        }
        if let token = record.touchUndoToken {
            touchOffsetLearner.undo(token)
        }
        return true
    }

    public func setDecodingProfile(_ profile: DecodingProfile) {
        lock.lock()
        defer { lock.unlock() }
        decodingProfile = profile
    }

    /// Supplies preceding text before the cursor so the first word in the composition can be scored
    /// against `WanxiangGrammar` and language-model context.
    /// Supplies recent 26-key touch coordinates (`LetterTouch`) so `Pinyin26Decoder` can weight
    /// QWERTY neighbor typo edges directly by finger proximity inside the Lattice.
    public func setPinyinTouches(_ touches: [LetterTouch?]) {
        lock.lock()
        defer { lock.unlock() }
        currentPinyinTouches = touches
    }

    public func setPrecedingContext(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        documentPrecedingContext = text.count > 8 ? String(text.suffix(8)) : text
    }

    public var activeSchemaID: String? {
        lock.lock()
        defer { lock.unlock() }
        return started ? currentSchema : nil
    }

    public var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    public var prefersStandaloneT9: Bool { true }

    public func startIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictResetLocked()
        loadUserFreqIfNeededLocked()
        started = true
    }

    @discardableResult
    public func selectSchema(_ schemaID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictResetLocked()
        loadUserFreqIfNeededLocked()
        if currentSchema != schemaID {
            clearCompositionLocked()
            currentSchema = schemaID
        }
        enableEmoji = preferences.enableEmojiCandidates
        traditionalChinese = preferences.traditionalChinese
        enableFuzzyPinyin = preferences.enableFuzzyPinyin
        decodingProfile = preferences.decodingProfile
        started = true
        return true
    }

    @discardableResult
    public func warmUpSchema(_ schemaID: String) -> Bool {
        _ = selectSchema(schemaID)
        if schemaID == InputMode.wubi86.rimeSchemaID || schemaID == "mac_wubi_lookup" {
            Wubi86Table.prepare()
            Wubi86Table.shared.prepareReverseIndexAsync(qos: .utility)
            T9StandaloneResources.prepare()
            T9PinyinSession.prepareSentenceDecoder()
        } else {
            T9PinyinSession.prepareStandaloneResources()
        }
        return true
    }

    /// Asynchronously pre-warms both the Wubi86 reverse-code index and the Pinyin sentence decoder
    /// off the main thread so switching to `z`-key reverse lookup in Wubi mode never drops frames.
    public func warmUpWubiLookupAsync(highPriority: Bool = false) {
        let qos: DispatchQoS.QoSClass = highPriority ? .userInitiated : .utility
        Wubi86Table.shared.prepareReverseIndexAsync(qos: qos)
        DispatchQueue.global(qos: qos).async {
            Wubi86Table.prepare()
            T9PinyinSession.prepareSentenceDecoder()
        }
    }

    public func setOption(_ option: String, value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if option == "emoji" {
            enableEmoji = value
        } else if option == "traditionalization" {
            traditionalChinese = value
        } else if option == "fuzzy_pinyin" {
            enableFuzzyPinyin = value
        } else if option == "sentence_first" {
            decodingProfile = value ? .sentence : .daily
        } else if option == "wubi_auto_commit" {
            wubiAutoCommit = value
        }
    }

    public func processASCII(_ scalar: UInt32) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictResetLocked()
        loadUserFreqIfNeededLocked()
        started = true

        guard let unicode = UnicodeScalar(scalar) else { return currentCompositionLocked() }
        let ch = Character(unicode)

        if currentSchema == InputMode.wubi86.rimeSchemaID {
            return processWubiCharLocked(ch)
        }
        return processPinyinCharLocked(ch)
    }

    public func replaceComposition(with asciiString: String) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictResetLocked()
        loadUserFreqIfNeededLocked()
        started = true

        clearCompositionLocked()
        guard !asciiString.isEmpty else { return .empty }

        if currentSchema == InputMode.wubi86.rimeSchemaID {
            let filtered = String(asciiString.lowercased().filter { $0 >= "a" && $0 <= "y" }.prefix(4))
            rawInput = filtered
            return decodeWubiLocked(autoCommitIfUnique4: false)
        }

        if currentSchema == "mac_wubi_lookup" {
            let filtered = String(asciiString.lowercased().filter { ($0 >= "a" && $0 <= "z") || $0 == "'" })
            rawInput = filtered
            return decodeWubiLookupLocked(limit: Self.defaultPageLimit)
        }

        if let dpScheme = DoublePinyinTranslator.Scheme(schemaID: currentSchema) {
            let filtered = String(asciiString.lowercased().filter {
                ($0 >= "a" && $0 <= "z") || $0 == "'" || (dpScheme.allowsSemicolon && $0 == ";")
            })
            rawInput = filtered
            return decodeDoublePinyinLocked(scheme: dpScheme, limit: Self.defaultPageLimit)
        }

        let filtered = String(asciiString.lowercased().filter { ($0 >= "a" && $0 <= "z") || $0 == "'" })
        rawInput = filtered
        return decodePinyinLocked(limit: Self.defaultPageLimit)
    }

    public func processBackspace() -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        guard started else { return .empty }

        if currentSchema == InputMode.wubi86.rimeSchemaID {
            guard !rawInput.isEmpty else { return .empty }
            rawInput.removeLast()
            if rawInput.isEmpty {
                clearCompositionLocked()
                return .empty
            }
            return decodeWubiLocked(autoCommitIfUnique4: false)
        }

        if currentSchema == "mac_wubi_lookup" {
            guard !rawInput.isEmpty else { return .empty }
            rawInput.removeLast()
            if rawInput.isEmpty {
                clearCompositionLocked()
                return .empty
            }
            return decodeWubiLookupLocked(limit: Self.defaultPageLimit)
        }

        if !rawInput.isEmpty {
            rawInput.removeLast()
        } else if let lastSeg = committedSegments.popLast() {
            rawInput = lastSeg.raw
            if !rawInput.isEmpty {
                rawInput.removeLast()
            }
        }
        if rawInput.isEmpty && committedSegments.isEmpty {
            clearCompositionLocked()
            return .empty
        }
        if let dpScheme = DoublePinyinTranslator.Scheme(schemaID: currentSchema) {
            return decodeDoublePinyinLocked(scheme: dpScheme, limit: Self.defaultPageLimit)
        }
        return decodePinyinLocked(limit: Self.defaultPageLimit)
    }

    public func selectCandidate(at index: Int) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        guard started, index >= 0 else { return .empty }

        if currentSchema == InputMode.wubi86.rimeSchemaID {
            if index >= cachedWubiEntries.count {
                _ = decodeWubiLocked(autoCommitIfUnique4: false, limit: max(index + 10, 60))
            }
            guard index < cachedWubiEntries.count else { return currentCompositionLocked() }
            let chosen = cachedWubiEntries[index]
            let text = transformTextIfNeeded(chosen.text, isEmoji: false)
            clearCompositionLocked()
            return CompositionState(preedit: "", committedText: text, candidates: [], hasMoreCandidates: false)
        }

        if currentSchema == "mac_wubi_lookup" {
            if index >= cachedPinyinEntries.count {
                _ = decodeWubiLookupLocked(limit: max(index + 10, 60))
            }
            guard index < cachedPinyinEntries.count else { return currentCompositionLocked() }
            let chosen = cachedPinyinEntries[index]
            clearCompositionLocked()
            return CompositionState(preedit: "", committedText: chosen.text, candidates: [], hasMoreCandidates: false)
        }

        let dpScheme = DoublePinyinTranslator.Scheme(schemaID: currentSchema)
        if index >= cachedPinyinEntries.count {
            if let dpScheme {
                _ = decodeDoublePinyinLocked(scheme: dpScheme, limit: max(index + 10, 60))
            } else {
                _ = decodePinyinLocked(limit: max(index + 10, 60))
            }
        }
        guard index < cachedPinyinEntries.count else { return currentCompositionLocked() }
        let entry = cachedPinyinEntries[index]

        let consumeCount = min(entry.consumedLength, rawInput.count)
        let consumedRaw = String(rawInput.prefix(consumeCount))
        var remainingRaw = String(rawInput.dropFirst(consumeCount))
        while remainingRaw.hasPrefix("'") {
            remainingRaw.removeFirst()
        }

        if entry.isFullSpan || remainingRaw.isEmpty {
            let committedPrefix = committedSegments.map(\.text).joined()
            let fullText = committedPrefix + entry.text
            let fullRawCode = (committedSegments.map(\.raw).joined() + consumedRaw)
                .replacingOccurrences(of: "'", with: "")
            let maxLearnedChars = userDictStore != nil ? 12 : 8
            var learnedUserFreq: [(code: String, text: String)] = []
            var learnedT9: [(digits: String, text: String, reading: String?, wasCorrection: Bool)] = []
            var learnedTransitions: [(from: String, to: String)] = []
            var touchUndoToken: TouchOffsetLearner.UndoToken?
            if !entry.isEmojiOrSymbol && !entry.isTypoCorrection, !fullRawCode.isEmpty, fullText.count <= maxLearnedChars {
                recordUserFreqLocked(code: fullRawCode, text: fullText)
                learnedUserFreq.append((fullRawCode, fullText))
                if dpScheme == nil, (1...T9PersonalFrequencyStore.maxLearnedTextLength).contains(fullText.count) {
                    let canonicalReading = (committedSegments.isEmpty && !entry.reading.isEmpty) ? entry.reading : fullRawCode
                    let t9Digits = T9PinyinSession.digits(for: canonicalReading)
                    if !t9Digits.isEmpty {
                        personalFreqStore.recordSelection(
                            digits: t9Digits,
                            text: fullText,
                            reading: canonicalReading,
                            wasCorrection: index > 0
                        )
                        learnedT9.append((t9Digits, fullText, canonicalReading, index > 0))
                    }
                }
                let prevCtx = committedSegments.last?.text ?? trailingChineseWord(from: documentPrecedingContext)
                if !prevCtx.isEmpty {
                    personalPredictionStore.recordTransition(from: prevCtx, to: entry.text)
                    learnedTransitions.append((prevCtx, entry.text))
                }
                // For double pinyin, also learn under the canonical full-pinyin reading so all schemes (26-key, double pinyin, T9) benefit.
                if let dpScheme,
                   let fullPy = DoublePinyinTranslator.primaryFullPinyin(for: fullRawCode, scheme: dpScheme)
                {
                    let compactFull = fullPy.replacingOccurrences(of: " ", with: "")
                    if !compactFull.isEmpty && compactFull != fullRawCode {
                        recordUserFreqLocked(code: compactFull, text: fullText)
                        learnedUserFreq.append((compactFull, fullText))
                    }
                    if (1...T9PersonalFrequencyStore.maxLearnedTextLength).contains(fullText.count) {
                        let t9Digits = T9PinyinSession.digits(for: fullPy)
                        if !t9Digits.isEmpty {
                            personalFreqStore.recordSelection(
                                digits: t9Digits,
                                text: fullText,
                                reading: fullPy,
                                wasCorrection: index > 0
                            )
                            learnedT9.append((t9Digits, fullText, fullPy, index > 0))
                        }
                    }
                }
                // Online per-key 2D touch offset learning for clean, non-typo 26-key full-pinyin commits.
                if dpScheme == nil, committedSegments.isEmpty, !currentPinyinTouches.isEmpty {
                    let cleanBytes = Array(fullRawCode.lowercased().utf8)
                    let readingCompact = entry.reading.replacingOccurrences(of: " ", with: "").lowercased()
                    if readingCompact == fullRawCode.lowercased(), cleanBytes.count == currentPinyinTouches.count {
                        var samples: [(UInt8, LetterTouch)] = []
                        samples.reserveCapacity(cleanBytes.count)
                        for i in 0..<cleanBytes.count {
                            if let t = currentPinyinTouches[i] {
                                samples.append((cleanBytes[i], t))
                            }
                        }
                        touchUndoToken = touchOffsetLearner.record(samples: samples)
                    }
                }
            }
            if !learnedUserFreq.isEmpty || !learnedT9.isEmpty || !learnedTransitions.isEmpty || touchUndoToken != nil {
                lastLearnedCommit = LearnedCommitRecord(
                    committedText: fullText,
                    userFreqCodes: learnedUserFreq,
                    t9Records: learnedT9,
                    transitions: learnedTransitions,
                    touchUndoToken: touchUndoToken
                )
            } else {
                lastLearnedCommit = nil
            }
            clearCompositionLocked()
            return CompositionState(preedit: "", committedText: fullText, candidates: [], hasMoreCandidates: false)
        }

        // Partial commit: keep remaining raw letters and re-decode with updated preceding context.
        if !entry.isEmojiOrSymbol && !entry.isTypoCorrection {
            let prevCtx = committedSegments.last?.text ?? trailingChineseWord(from: documentPrecedingContext)
            if !prevCtx.isEmpty {
                personalPredictionStore.recordTransition(from: prevCtx, to: entry.text)
            }
        }
        committedSegments.append((text: entry.text, raw: consumedRaw))
        rawInput = remainingRaw
        if let dpScheme {
            return decodeDoublePinyinLocked(scheme: dpScheme, limit: Self.defaultPageLimit)
        }
        return decodePinyinLocked(limit: Self.defaultPageLimit)
    }

    public func fetchCandidates(offset: Int, limit: Int) -> [Candidate] {
        lock.lock()
        defer { lock.unlock() }
        guard started, offset >= 0, limit > 0, !rawInput.isEmpty else { return [] }

        let needed = offset + limit
        if currentSchema == InputMode.wubi86.rimeSchemaID {
            let entries = Wubi86Table.shared.lookup(
                code: rawInput,
                includeCompletions: rawInput.count < 4,
                limit: needed
            )
            cachedWubiEntries = entries
            guard offset < entries.count else { return [] }
            return entries[offset..<min(needed, entries.count)].enumerated().map { idx, item in
                let display = transformTextIfNeeded(item.text, isEmoji: false)
                let hint = item.isExact ? nil : String(item.code.dropFirst(rawInput.count))
                return Candidate(index: offset + idx, text: display, comment: hint)
            }
        }

        if currentSchema == "mac_wubi_lookup" {
            let state = decodeWubiLookupLocked(limit: needed)
            guard offset < state.candidates.count else { return [] }
            return Array(state.candidates[offset..<min(needed, state.candidates.count)])
        }

        guard let model = T9SentenceDecoder.shared else { return [] }
        let committedPrefix = committedSegments.map(\.text).joined()
        let effectiveContext = documentPrecedingContext + committedPrefix
        let freqSnap = personalFreqStore.makeDecodeSnapshot()
        let predSnap = personalPredictionStore.makeDecodeSnapshot()
        let pool: [Pinyin26Entry]
        if let dpScheme = DoublePinyinTranslator.Scheme(schemaID: currentSchema) {
            pool = model.decodeDoublePinyinPool(
                rawCode: rawInput,
                scheme: dpScheme,
                precedingContext: effectiveContext,
                enableEmoji: enableEmoji,
                traditionalChinese: traditionalChinese,
                userFreq: userFreq,
                freqSnapshot: freqSnap,
                predSnapshot: predSnap,
                maxCount: needed
            )
        } else {
            pool = model.decodePinyin26Pool(
                rawCode: rawInput,
                correctionLevel: correctionLevelForCurrentSchemaLocked(),
                precedingContext: effectiveContext,
                enableEmoji: enableEmoji,
                traditionalChinese: traditionalChinese,
                enableFuzzyPinyin: enableFuzzyPinyin,
                decodingProfile: decodingProfile,
                userFreq: userFreq,
                freqSnapshot: freqSnap,
                predSnapshot: predSnap,
                touches: currentPinyinTouches,
                touchOffsets: touchOffsetLearner.makeSnapshot(),
                maxCount: needed
            )
        }
        cachedPinyinEntries = pool
        guard offset < pool.count else { return [] }
        return pool[offset..<min(needed, pool.count)].enumerated().map { idx, item in
            Candidate(index: offset + idx, text: item.text, comment: item.reading)
        }
    }

    public func commitComposition() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !rawInput.isEmpty || !committedSegments.isEmpty else { return nil }
        let committedPrefix = committedSegments.map(\.text).joined()
        let tail: String
        if currentSchema == InputMode.wubi86.rimeSchemaID {
            tail = cachedWubiEntries.first.map { transformTextIfNeeded($0.text, isEmoji: false) } ?? rawInput
        } else {
            tail = cachedPinyinEntries.first?.text ?? rawInput
        }
        clearCompositionLocked()
        return committedPrefix + tail
    }

    public func clearComposition() {
        lock.lock()
        defer { lock.unlock() }
        clearCompositionLocked()
    }

    public func handleMemoryWarning() {
        lock.lock()
        defer { lock.unlock() }
        flushUserFreqLocked()
        T9SentenceDecoder.releaseFuzzyTables()
        if rawInput.isEmpty && committedSegments.isEmpty {
            cachedPinyinEntries.removeAll()
            cachedWubiEntries.removeAll()
            Wubi86Table.releaseMemory()
            T9PinyinSession.releaseSentenceDecoderMemory()
            started = false
        }
    }

    public func syncUserDictionary() {
        lock.lock()
        defer { lock.unlock() }
        flushUserFreqLocked()
    }

    public func flushUserDictionaryIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        flushUserFreqLocked()
    }

    // MARK: - Wubi86 Internal

    private func processWubiCharLocked(_ ch: Character) -> CompositionState {
        let lower = Character(String(ch).lowercased())
        guard lower >= "a" && lower <= "y" else {
            return currentCompositionLocked()
        }

        // Classic Wubi 顶屏: typing a 5th code auto-commits candidate #0 and begins a new code.
        var autoCommitted: String? = nil
        if rawInput.count >= 4 {
            if let top = cachedWubiEntries.first {
                autoCommitted = transformTextIfNeeded(top.text, isEmoji: false)
            }
            rawInput = String(lower)
        } else {
            rawInput.append(lower)
        }

        let state = decodeWubiLocked(autoCommitIfUnique4: wubiAutoCommit)
        if let autoCommitted, !autoCommitted.isEmpty {
            let mergedCommit = (state.committedText.map { autoCommitted + $0 }) ?? autoCommitted
            return CompositionState(
                preedit: state.preedit,
                committedText: mergedCommit,
                candidates: state.candidates,
                hasMoreCandidates: state.hasMoreCandidates
            )
        }
        return state
    }

    private func decodeWubiLocked(autoCommitIfUnique4: Bool, limit: Int = defaultPageLimit) -> CompositionState {
        guard !rawInput.isEmpty else {
            cachedWubiEntries.removeAll()
            return .empty
        }
        let isFourCode = rawInput.count >= 4
        let fetched = Wubi86Table.shared.lookup(
            code: rawInput,
            includeCompletions: !isFourCode,
            limit: limit + 1
        )
        // Four-code unique candidate auto-commits immediately (wubi86.schema.yaml: auto_select_unique_candidate: true).
        if autoCommitIfUnique4, isFourCode, fetched.count == 1, fetched[0].isExact {
            let committed = transformTextIfNeeded(fetched[0].text, isEmoji: false)
            clearCompositionLocked()
            return CompositionState(preedit: "", committedText: committed, candidates: [], hasMoreCandidates: false)
        }

        let hasMore = fetched.count > limit
        let slice = Array(fetched.prefix(limit))
        cachedWubiEntries = slice

        var candidates: [Candidate] = []
        candidates.reserveCapacity(slice.count)
        for (idx, item) in slice.enumerated() {
            let display = transformTextIfNeeded(item.text, isEmoji: false)
            let hint = item.isExact ? nil : String(item.code.dropFirst(rawInput.count))
            candidates.append(Candidate(index: idx, text: display, comment: hint))
        }
        return CompositionState(
            preedit: rawInput,
            committedText: nil,
            candidates: candidates,
            hasMoreCandidates: hasMore
        )
    }

    // MARK: - Wubi z-Key Pinyin Reverse Lookup

    private func decodeWubiLookupLocked(limit: Int) -> CompositionState {
        guard !rawInput.isEmpty else {
            cachedPinyinEntries.removeAll()
            return .empty
        }
        let query = rawInput.hasPrefix("z") ? String(rawInput.dropFirst()) : rawInput
        guard !query.isEmpty else {
            cachedPinyinEntries.removeAll()
            warmUpWubiLookupAsync(highPriority: true)
            return CompositionState(preedit: rawInput, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        guard let model = T9SentenceDecoder.shared else {
            return CompositionState(preedit: rawInput, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        let pool = model.decodePinyin26Pool(
            rawCode: query,
            correctionLevel: .off,
            precedingContext: "",
            enableEmoji: false,
            traditionalChinese: false,
            userFreq: userFreq,
            maxCount: limit + 1
        )
        let hasMore = pool.count > limit
        let slice = Array(pool.prefix(limit))
        cachedPinyinEntries = slice

        let wubiTable = Wubi86Table.shared
        let candidates = slice.enumerated().map { idx, item in
            let wubiCode = wubiTable.reverseCode(for: item.text)
            let display = transformTextIfNeeded(item.text, isEmoji: false)
            return Candidate(index: idx, text: display, comment: wubiCode)
        }
        return CompositionState(
            preedit: rawInput,
            committedText: nil,
            candidates: candidates,
            hasMoreCandidates: hasMore
        )
    }

    // MARK: - 26-Key Pinyin & Double Pinyin Internal

    private func processPinyinCharLocked(_ ch: Character) -> CompositionState {
        let lower = Character(String(ch).lowercased())
        let dpScheme = DoublePinyinTranslator.Scheme(schemaID: currentSchema)
        let isValidChar = (lower >= "a" && lower <= "z")
            || lower == "'"
            || (dpScheme?.allowsSemicolon == true && lower == ";")
        guard isValidChar else {
            return currentCompositionLocked()
        }
        if rawInput.count >= 128 {
            return currentCompositionLocked()
        }
        if lower == "'", (rawInput.isEmpty || rawInput.last == "'") {
            return currentCompositionLocked()
        }
        rawInput.append(lower)
        if currentSchema == "mac_wubi_lookup" {
            return decodeWubiLookupLocked(limit: Self.defaultPageLimit)
        }
        if let dpScheme {
            return decodeDoublePinyinLocked(scheme: dpScheme, limit: Self.defaultPageLimit)
        }
        return decodePinyinLocked(limit: Self.defaultPageLimit)
    }

    private func decodeDoublePinyinLocked(scheme: DoublePinyinTranslator.Scheme, limit: Int) -> CompositionState {
        guard !rawInput.isEmpty else {
            cachedPinyinEntries.removeAll()
            let committedPrefix = committedSegments.map(\.text).joined()
            return committedPrefix.isEmpty
                ? .empty
                : CompositionState(preedit: committedPrefix, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        guard let model = T9SentenceDecoder.shared else {
            return CompositionState(preedit: rawInput, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        let committedPrefix = committedSegments.map(\.text).joined()
        let effectiveContext = documentPrecedingContext + committedPrefix
        let pool = model.decodeDoublePinyinPool(
            rawCode: rawInput,
            scheme: scheme,
            precedingContext: effectiveContext,
            enableEmoji: enableEmoji,
            traditionalChinese: traditionalChinese,
            userFreq: userFreq,
            freqSnapshot: personalFreqStore.makeDecodeSnapshot(),
            predSnapshot: personalPredictionStore.makeDecodeSnapshot(),
            maxCount: limit + 1
        )
        let hasMore = pool.count > limit
        let slice = Array(pool.prefix(limit))
        cachedPinyinEntries = slice

        let candidates = slice.enumerated().map { idx, item in
            Candidate(index: idx, text: item.text, comment: item.reading)
        }
        let preedit = committedPrefix.isEmpty ? rawInput : "\(committedPrefix)\(rawInput)"
        return CompositionState(
            preedit: preedit,
            committedText: nil,
            candidates: candidates,
            hasMoreCandidates: hasMore
        )
    }

    private func decodePinyinLocked(limit: Int) -> CompositionState {
        guard !rawInput.isEmpty else {
            cachedPinyinEntries.removeAll()
            let committedPrefix = committedSegments.map(\.text).joined()
            return committedPrefix.isEmpty
                ? .empty
                : CompositionState(preedit: committedPrefix, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        guard let model = T9SentenceDecoder.shared else {
            return CompositionState(preedit: rawInput, committedText: nil, candidates: [], hasMoreCandidates: false)
        }
        let committedPrefix = committedSegments.map(\.text).joined()
        let effectiveContext = documentPrecedingContext + committedPrefix
        let pool = model.decodePinyin26Pool(
            rawCode: rawInput,
            correctionLevel: correctionLevelForCurrentSchemaLocked(),
            precedingContext: effectiveContext,
            enableEmoji: enableEmoji,
            traditionalChinese: traditionalChinese,
            enableFuzzyPinyin: enableFuzzyPinyin,
            decodingProfile: decodingProfile,
            userFreq: userFreq,
            freqSnapshot: personalFreqStore.makeDecodeSnapshot(),
            predSnapshot: personalPredictionStore.makeDecodeSnapshot(),
            touches: currentPinyinTouches,
            touchOffsets: touchOffsetLearner.makeSnapshot(),
            maxCount: limit + 1
        )
        let hasMore = pool.count > limit
        let slice = Array(pool.prefix(limit))
        cachedPinyinEntries = slice

        let candidates = slice.enumerated().map { idx, item in
            Candidate(index: idx, text: item.text, comment: item.reading)
        }
        let formattedTail: String
        if let first = slice.first, !first.isTypoCorrection, first.isFullSpan,
           first.reading.replacingOccurrences(of: " ", with: "") == rawInput.replacingOccurrences(of: "'", with: "") {
            formattedTail = first.reading
        } else {
            formattedTail = rawInput
        }
        let preedit = committedPrefix.isEmpty ? formattedTail : "\(committedPrefix)\(formattedTail)"
        return CompositionState(
            preedit: preedit,
            committedText: nil,
            candidates: candidates,
            hasMoreCandidates: hasMore
        )
    }

    private func correctionLevelForCurrentSchemaLocked() -> Pinyin26CorrectionLevel {
        switch currentSchema {
        case "shuishui_pinyin_typo": return .enhanced
        case "shuishui_pinyin_smart": return .standard
        case "shuishui_pinyin_conservative": return .conservative
        default: return .off
        }
    }

    private func currentCompositionLocked() -> CompositionState {
        if currentSchema == InputMode.wubi86.rimeSchemaID {
            let candidates = cachedWubiEntries.enumerated().map { idx, item in
                Candidate(
                    index: idx,
                    text: transformTextIfNeeded(item.text, isEmoji: false),
                    comment: item.isExact ? nil : String(item.code.dropFirst(rawInput.count))
                )
            }
            return CompositionState(preedit: rawInput, committedText: nil, candidates: candidates, hasMoreCandidates: false)
        }
        let committedPrefix = committedSegments.map(\.text).joined()
        let candidates = cachedPinyinEntries.enumerated().map { idx, item in
            Candidate(index: idx, text: item.text, comment: item.reading)
        }
        return CompositionState(
            preedit: committedPrefix + rawInput,
            committedText: nil,
            candidates: candidates,
            hasMoreCandidates: false
        )
    }

    private func clearCompositionLocked() {
        rawInput = ""
        currentPinyinTouches.removeAll(keepingCapacity: true)
        committedSegments.removeAll(keepingCapacity: true)
        cachedPinyinEntries.removeAll(keepingCapacity: true)
        cachedWubiEntries.removeAll(keepingCapacity: true)
    }

    private func trailingChineseWord(from text: String) -> String {
        guard !text.isEmpty else { return "" }
        var scalars: [UnicodeScalar] = []
        for s in text.unicodeScalars.reversed() {
            if s.properties.isIdeographic {
                scalars.append(s)
                if scalars.count == 4 { break }
            } else if !scalars.isEmpty {
                break
            }
        }
        guard !scalars.isEmpty else { return "" }
        return String(String.UnicodeScalarView(scalars.reversed()))
    }

    private func transformTextIfNeeded(_ text: String, isEmoji: Bool) -> String {
        guard traditionalChinese, !isEmoji else { return text }
        return text.applyingTransform(Self.hansToHant, reverse: false) ?? text
    }

    // MARK: - User Dictionary (SQLite on macOS, lightweight UserDefaults on iOS)

    private func applyPendingUserDictResetLocked() {
        let requested = preferences.userDictionaryResetGeneration
        let applied = preferences.storageDefaults.integer(forKey: Self.appliedResetGenKey)
        guard requested > applied else { return }
        userFreq.removeAll()
        userFreqDirty = false
        userFreqLoaded = true
        userDictStore?.reset()
        preferences.storageDefaults.removeObject(forKey: Self.userFreqStorageKey)
        preferences.storageDefaults.set(requested, forKey: Self.appliedResetGenKey)
    }

    private func loadUserFreqIfNeededLocked() {
        guard !userFreqLoaded else { return }
        userFreqLoaded = true
        if let store = userDictStore {
            store.loadIfNeeded()
            userFreq = store.frequencyMapSnapshot()
        } else if let raw = preferences.storageDefaults.dictionary(forKey: Self.userFreqStorageKey) as? [String: [String: Int]] {
            userFreq = raw
        }
    }

    private func recordUserFreqLocked(code: String, text: String) {
        if let store = userDictStore {
            store.record(code: code, text: text)
            let ranked = store.entries(for: code)
            var bucket: [String: Int] = [:]
            for item in ranked {
                bucket[item.text] = item.effectiveScore
            }
            userFreq[code] = bucket
            return
        }
        var bucket = userFreq[code] ?? [:]
        bucket[text, default: 0] += 1
        userFreq[code] = bucket
        if userFreq.count > Self.maxUserFreqKeys {
            // Trim lowest-count entries to keep storage compact.
            let sorted = userFreq.sorted { ($0.value.values.max() ?? 0) > ($1.value.values.max() ?? 0) }
            userFreq = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.userFreqTrimTarget).map { ($0.key, $0.value) })
        }
        userFreqDirty = true
    }

    private func undoUserFreqLocked(code: String, text: String) {
        if userDictStore != nil {
            if var bucket = userFreq[code], let current = bucket[text] {
                if current <= 1 {
                    bucket.removeValue(forKey: text)
                } else {
                    bucket[text] = current - 1
                }
                userFreq[code] = bucket.isEmpty ? nil : bucket
            }
            return
        }
        guard var bucket = userFreq[code], let current = bucket[text] else { return }
        if current <= 1 {
            bucket.removeValue(forKey: text)
        } else {
            bucket[text] = current - 1
        }
        userFreq[code] = bucket.isEmpty ? nil : bucket
        userFreqDirty = true
    }

    private func flushUserFreqLocked() {
        touchOffsetLearner.flushPendingSave()
        if let store = userDictStore {
            store.flush()
            return
        }
        guard userFreqDirty else { return }
        preferences.storageDefaults.set(userFreq, forKey: Self.userFreqStorageKey)
        userFreqDirty = false
    }
}
