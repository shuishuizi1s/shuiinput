import UIKit
import ShuiShuiLogic
import ShuiShuiCloudSuggestions

private final class T9DecodeGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        current &+= 1
        return current
    }

    func invalidate() {
        lock.lock()
        current &+= 1
        lock.unlock()
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return current == generation
    }
}

/// Root pure-UIKit keyboard view embedded directly inside UIInputViewController.
@MainActor
public final class ShuiShuiKeyboardRootView: UIView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
    public var onDismissKeyboard: (() -> Void)?
    public var onPreferredHeightChanged: (() -> Void)?
    public var onOpenAppSettings: (() -> Void)?
    public var hasFullAccessProvider: () -> Bool = { false }
    public var textProxyProvider: (() -> UITextDocumentProxy?)?

    private let engine: InputEngineProtocol
    private let preferences: PreferencesStore
    private let phraseStore: PhraseClipboardStore
    private let pinnedStore: PinnedCandidateStore
    private let personalPredictions: PersonalPredictionStore
    private let t9PersonalFreq: T9PersonalFrequencyStore
    private var t9PartialPhraseBuffer: (digits: String, text: String, readings: [String])?
    private let contactLexiconStore: ContactLexiconStore
    private var lastCommittedChineseWord: String?
    private let pinHaptic = UIImpactFeedbackGenerator(style: .light)
    private var candidatePinPopover: CandidatePinPopoverView?
    private let multiTapEngine = MultiTapPunctuationEngine()
    private let englishMultiTapEngine = MultiTapPunctuationEngine(sequence: [",", ".", "?", "!"])
    private var currentMultiTapEngine: MultiTapPunctuationEngine {
        mode == .english ? englishMultiTapEngine : multiTapEngine
    }
    private var englishTyping = EnglishTyping()
    private enum ClearUndoSnapshot {
        case committedText(String)
        case composing(mode: InputMode, text: String)
    }

    private var pinyinTouches: [LetterTouch?] = []
    private var urlBuffer = ""
    private var urlContextPrefix = ""
    private var isURLMode: Bool { !urlBuffer.isEmpty }
    private var canUseURLMode: Bool { mode == .pinyin26 && !preferences.pinyinScheme.isDoublePinyin }
    private var committedTextBeforeCursor: String {
        textProxyProvider?()?.documentContextBeforeInput ?? recentInsertedTail
    }
    private var lastSpaceInsertedPlainSpace = false
    private var lastDeleteWasComposing = false
    private var recentInsertedTail = ""
    private var lastSingleDeletedCommitted = ""
    private var lastSingleDeletedComposing: (mode: InputMode, text: String)?
    private var clearUndoSnapshot: ClearUndoSnapshot?
    private var activeMarkedText = ""

    private struct PendingCommitUndo {
        let committedText: String
        var remainingCharsToDelete: Int
        let committedAt: ContinuousClock.Instant
        let t9Records: [(digits: String, text: String, reading: String?, wasCorrection: Bool)]
        let transition: (from: String, to: String)?
        let usedStandaloneEngine: Bool
    }
    private var pendingCommitUndo: PendingCommitUndo?

    private static let otpLastHandledChangeCountKey = "otp.clipboard.lastChangeCount"
    private static let otpExpiryInterval: TimeInterval = 180
    private struct PendingClipboardOTP {
        let changeCount: Int
        let value: SMSVerificationCode
        let detectedAt: Date
    }
    private var pendingClipboardOTP: PendingClipboardOTP?
    private var isCheckingClipboardOTP = false

    private var activeVerificationCode: SMSVerificationCode? {
        guard let pending = pendingClipboardOTP else { return nil }
        guard Date().timeIntervalSince(pending.detectedAt) <= Self.otpExpiryInterval else {
            return nil
        }
        return pending.value
    }

    private var undoClearPreview: String? {
        switch clearUndoSnapshot {
        case let .committedText(text): return text
        case let .composing(_, text): return text
        case nil: return nil
        }
    }
    /// When true, T9 mode runs completely standalone on `Mandarin.t9` + `T9SentenceDecoder`
    /// with zero `librime` calls, zero Rime cold-start warmup, and zero Rime memory overhead.
    public var useStandaloneT9Engine: Bool
    private var isStandaloneT9Active: Bool { mode == .t9 && useStandaloneT9Engine }

    private var activeSchema: String? {
        if isStandaloneT9Active { return nil }
        return mode == .pinyin26
            ? preferences.pinyinScheme.rimeSchemaID(correctionStrength: preferences.pinyinCorrectionStrength)
            : mode.rimeSchemaID
    }
    private let t9Session = T9PinyinSession()
    private let t9DecodeQueue = DispatchQueue(label: "com.shuishui.keyboard.t9.decode", qos: .userInitiated)
    private let t9DecodeGen = T9DecodeGenerationBox()
    private var t9PendingDecodeGeneration: UInt64?
    /// When mounted in a live keyboard window, T9 decoding runs off the main thread with
    /// latest-wins coalescing so rapid typing/mashing never stalls touches or haptics.
    private var shouldUseAsyncT9Decode: Bool { window != nil }
    private let engineWarmupQueue = DispatchQueue(label: "com.shuishui.keyboard.rime.warmup", qos: .userInitiated)
    private var isWarmingUpEngine: Bool = false
    private var pendingWarmupSchemaID: String?
    private var warmedSchemaID: String?
    private let deviceModel = DeviceLanguageModel()
    private var onDeviceInputTask: Task<Void, Never>?
    private var onDevicePredictionTask: Task<Void, Never>?

    private enum PendingColdStartEvent {
        case character(String, LetterTouch?)
        case t9Digit(Character, LetterTouch?)
        case segment
        case backspace
        case space
        case returnKey
    }
    private var pendingColdStartEvents: [PendingColdStartEvent] = []
    private var pendingColdStartRawText: String = ""

    private var isWaitingForEngineWarmup: Bool {
        guard let schemaID = activeSchema else { return false }
        return isWarmingUpEngine && warmedSchemaID != schemaID
    }

    public var isBusyTyping: Bool {
        composition.isComposing
            || !pendingColdStartEvents.isEmpty
            || t9View?.hasTypingTouch == true
            || qwertyView?.hasTypingTouch == true
    }

    private var gridBackdrop: LetterGlassBackdrop?
    private let topBar = TopBarView()
    private let transitionOverlayView = UIView()
    private let bodyContainer = UIView()
    private let panelTransitionAnimator = PanelTransitionAnimator()
    private var t9View: T9KeyboardView?
    private var qwertyView: QwertyKeyboardView?

    // Lazy drawers (allocated on demand & discarded on memory warning)
    private var candidateDrawer: CandidateDrawerView?
    private var numberPadDrawer: NumberPadDrawerView?
    private var qwertySymbolDrawer: QwertySymbolDrawerView?
    private var gridDrawers: [TopBarDrawerKind: SymbolDrawerView] = [:]
    private var textListDrawer: TextListDrawerView?
    private var quickSettingsDrawer: QuickSettingsDrawerView?
    private var usesQwertySymbolDrawer: Bool { mode != .t9 }

    private var enabledModes: [InputMode]
    private var mode: InputMode
    private var lastChineseMode: InputMode
    private var shiftState: EnglishShiftState = .off
    private let cloud: CloudSuggestionSession
    private var cloudInsertIndex: Int?
    private var userDictFlushTask: Task<Void, Never>?
    private var prewarmAlternateKeyboardTask: Task<Void, Never>?
    private var displayedComposition: CompositionState {
        if isURLMode { return composition }
        let pinned = currentPinnedTexts()
        return pinned.isEmpty ? composition : composition.applyingPinned(pinned)
    }
    // Predictions stay separate from the Rime composition so space and return behave normally.
    private var prediction: (word: String, items: [Candidate])?
    private var predictionSetAt: ContinuousClock.Instant?
    private var predictionContextBeforeInsert: String?
    private var documentID: UUID?
    private var currentReturnKeyType: UIReturnKeyType = .default
    private(set) var composition: CompositionState = .empty {
        didSet {
            if !composition.isComposing { pinyinTouches.removeAll(keepingCapacity: true) }
            endSuggestionSession()
        }
    }
    private var activeDrawer: TopBarDrawerKind? {
        didSet {
            if oldValue == .clipboard && activeDrawer != .clipboard {
                ClipboardHub.stopIfInitialized()
            }
            if oldValue == .candidates && activeDrawer != .candidates {
                candidateDrawer?.resetSingleCharFilter()
            }
        }
    }
    private var lastSpaceTapTime: TimeInterval = 0
    private var multiTapResetTimer: Timer?
    private var currentTheme: KeyboardThemeTokens = .light

    public init(
        engine: InputEngineProtocol = StandaloneChineseEngine(),
        preferences: PreferencesStore = PreferencesStore(),
        phraseStore: PhraseClipboardStore = PhraseClipboardStore(),
        pinnedStore: PinnedCandidateStore = PinnedCandidateStore(),
        personalPredictions: PersonalPredictionStore? = nil,
        contactLexiconStore: ContactLexiconStore? = nil,
        cloud: CloudSuggestionSession? = nil,
        useStandaloneT9Engine: Bool? = nil
    ) {
        self.engine = engine
        self.useStandaloneT9Engine = useStandaloneT9Engine ?? engine.prefersStandaloneT9
        self.preferences = preferences
        self.phraseStore = phraseStore
        self.pinnedStore = pinnedStore
        self.personalPredictions = personalPredictions ?? PersonalPredictionStore(defaults: preferences.storageDefaults)
        self.t9PersonalFreq = (engine as? StandaloneChineseEngine)?.sharedPersonalFrequencyStore
            ?? T9PersonalFrequencyStore(defaults: preferences.storageDefaults)
        self.contactLexiconStore = contactLexiconStore ?? ContactLexiconStore(defaults: preferences.storageDefaults)
        self.cloud = cloud ?? CloudSuggestionSession()
        let initialMode = preferences.currentMode
        let enabled = preferences.enabledModes
        self.enabledModes = enabled
        let resolvedMode = enabled.contains(initialMode) ? initialMode : (enabled.first ?? .t9)
        self.mode = resolvedMode
        self.lastChineseMode = resolvedMode != .english ? resolvedMode : (enabled.first(where: { $0 != .english }) ?? .t9)
        super.init(frame: .zero)
        setupHierarchy()
        NotificationCenter.default.addObserver(
            self, selector: #selector(transparencyDidChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil
        )
        applyThemeAndRefresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupHierarchy() {
        topBar.delegate = self
        addSubview(topBar)
        transitionOverlayView.isUserInteractionEnabled = false
        addSubview(transitionOverlayView)
        addSubview(bodyContainer)
    }

    private func ensureT9View() -> T9KeyboardView {
        if let t9View { return t9View }
        let view = T9KeyboardView()
        view.actionDelegate = self
        applyFeedbackSettings(to: view)
        view.frame = bodyContainer.bounds
        bodyContainer.addSubview(view)
        t9View = view
        return view
    }

    private func ensureQwertyView() -> QwertyKeyboardView {
        if let qwertyView { return qwertyView }
        let view = QwertyKeyboardView()
        view.actionDelegate = self
        applyFeedbackSettings(to: view)
        view.frame = bodyContainer.bounds
        bodyContainer.addSubview(view)
        qwertyView = view
        return view
    }

    private func applyFeedbackSettings(to view: BaseTouchKeyboardView) {
        view.flickEnabled = preferences.enableFlickPunctuation
        view.trackpadEnabled = preferences.enableSpaceTrackpad
        view.hapticsEnabled = preferences.enableHaptics
        view.hapticStrength = preferences.hapticStrength
        view.soundEnabled = preferences.enableKeySound
        view.soundVolume = preferences.keySoundVolume
        view.hasFullAccess = hasFullAccessProvider()
    }

    /// Pre-creates and lays out the inactive keyboard view (T9 or QWERTY) during idle time
    /// after `viewDidAppear` so the first mode switch is an instant hide/show with zero cold-build hitch.
    public func scheduleAlternateKeyboardPrewarm() {
        prewarmAlternateKeyboardTask?.cancel()
        let needsT9 = enabledModes.contains(.t9) && t9View == nil
        let needsQwerty = enabledModes.contains(where: { $0 != .t9 }) && qwertyView == nil
        guard needsT9 || needsQwerty else { return }
        prewarmAlternateKeyboardTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled, let self, self.window != nil, !self.isBusyTyping else { return }
            self.prewarmAlternateKeyboardTask = nil
            guard !self.bodyContainer.bounds.isEmpty else { return }
            if self.mode == .t9, self.qwertyView == nil, self.enabledModes.contains(where: { $0 != .t9 }) {
                let targetMode = self.enabledModes.first(where: { $0 != .t9 }) ?? .pinyin26
                let view = self.ensureQwertyView()
                view.isHidden = true
                view.updateState(
                    mode: targetMode,
                    shiftState: .off,
                    isComposing: false,
                    composingText: "",
                    pinyinScheme: preferences.pinyinScheme,
                    activePunctuation: nil,
                    returnKeyType: self.currentReturnKeyType,
                    theme: self.currentTheme
                )
                view.frame = self.bodyContainer.bounds
                view.layoutIfNeeded()
            } else if self.mode != .t9, self.t9View == nil, self.enabledModes.contains(.t9) {
                let view = self.ensureT9View()
                view.isHidden = true
                view.updateState(
                    activePunctuation: nil,
                    isComposing: false,
                    pinyinCandidates: [],
                    returnKeyType: self.currentReturnKeyType,
                    theme: self.currentTheme
                )
                view.frame = self.bodyContainer.bounds
                view.layoutIfNeeded()
            }
        }
    }

    public func activateEngineIfNeeded() {
        let currentMode = mode
        let mixed = preferences.mixedEnglishInput
        let needsPredictions = preferences.predictionMode != .off
        if currentMode != .english {
            if hasFullAccessProvider() && (preferences.candidateMode == .online || preferences.predictionMode == .online) {
                cloud.warmUp(
                    pinyin: preferences.candidateMode == .online,
                    prediction: preferences.predictionMode == .online
                )
            }
            if preferences.candidateMode == .onDevice || preferences.predictionMode == .onDevice {
                let model = self.deviceModel
                Task.detached(priority: .utility) {
                    await model.warmUp()
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if currentMode == .t9 {
                T9PinyinSession.prepareStandaloneResources()
                if mixed { MixedEnglishMatcher.prepareT9Index() }
            } else if currentMode == .english || mixed {
                MixedEnglishMatcher.preparePinyinIndex()
            }
            if needsPredictions && currentMode != .english {
                WordPrediction.prepare()
            }
        }
        guard let schemaID = activeSchema else {
            pendingWarmupSchemaID = nil
            return
        }
        if !isWarmingUpEngine, warmedSchemaID == schemaID {
            return
        }
        // Even reading isReady can take the engine lock during a previous warmup.
        pendingWarmupSchemaID = schemaID
        guard !isWarmingUpEngine else { return }
        drainPendingEngineWarmup()
    }

    private func drainPendingEngineWarmup() {
        guard let schemaID = pendingWarmupSchemaID else {
            isWarmingUpEngine = false
            replayPendingColdStartEventsIfNeeded()
            return
        }
        pendingWarmupSchemaID = nil
        isWarmingUpEngine = true
        let engine = self.engine
        let signpost = KeyboardPerfSignpost.begin("EngineWarmup")
        engineWarmupQueue.async { [weak self] in
            let ok: Bool
            if !engine.isReady || engine.activeSchemaID != schemaID {
                ok = engine.warmUpSchema(schemaID)
            } else {
                ok = true
            }
            KeyboardPerfSignpost.end("EngineWarmup", signpost)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if ok {
                    self.warmedSchemaID = schemaID
                }
                self.drainPendingEngineWarmup()
            }
        }
    }

    private func clearPendingColdStartEvents() {
        pendingColdStartEvents.removeAll(keepingCapacity: true)
        pendingColdStartRawText.removeAll(keepingCapacity: true)
    }

    private func bufferColdStartEvent(_ event: PendingColdStartEvent) {
        pendingColdStartEvents.append(event)
        switch event {
        case let .character(text, _):
            pendingColdStartRawText.append(text.lowercased())
        case let .t9Digit(digit, _):
            pendingColdStartRawText.append(digit)
        case .segment:
            if !pendingColdStartRawText.isEmpty {
                pendingColdStartRawText.append("'")
            }
        case .backspace:
            if !pendingColdStartRawText.isEmpty {
                pendingColdStartRawText.removeLast()
            }
        case .space, .returnKey:
            break
        }
        if pendingColdStartRawText.isEmpty {
            composition = .empty
        } else {
            composition = CompositionState(
                preedit: pendingColdStartRawText,
                committedText: nil,
                candidates: [],
                hasMoreCandidates: false
            )
        }
        refreshInput()
    }

    private func replayPendingColdStartEventsIfNeeded() {
        guard !pendingColdStartEvents.isEmpty else { return }
        let events = pendingColdStartEvents
        clearPendingColdStartEvents()
        composition = .empty
        guard activeSchema != nil else {
            refreshInput()
            return
        }
        let signpost = KeyboardPerfSignpost.begin("ColdStartBufferReplay")
        defer { KeyboardPerfSignpost.end("ColdStartBufferReplay", signpost) }
        for event in events {
            switch event {
            case let .character(text, touch):
                layoutDidTapCharacter(text, isFlick: false, touch: touch)
            case let .t9Digit(digit, touch):
                layoutDidTapCharacter(String(digit), isFlick: false, touch: touch)
            case .segment:
                layoutDidTapSegment()
            case .backspace:
                layoutDidDeleteSingle()
            case .space:
                layoutDidTapSpace()
            case .returnKey:
                layoutDidTapReturn()
            }
        }
    }

    private func ensureInputSchema() {
        guard let schemaID = activeSchema else { return }
        // A previously requested schema must not overtake the first key after a switch.
        if isWarmingUpEngine {
            pendingWarmupSchemaID = nil
            engineWarmupQueue.sync {
                if engine.activeSchemaID != schemaID { _ = engine.selectSchema(schemaID) }
            }
            warmedSchemaID = schemaID
        } else if warmedSchemaID != schemaID || engine.activeSchemaID != schemaID {
            if engine.selectSchema(schemaID) {
                warmedSchemaID = schemaID
            }
        }
        engine.setOption("emoji", value: preferences.enableEmojiCandidates)
        engine.setOption("traditionalization", value: preferences.traditionalChinese)
        engine.setOption("fuzzy_pinyin", value: preferences.enableFuzzyPinyin)
        engine.setOption("sentence_first", value: preferences.decodingProfile == .sentence)
        engine.setPrecedingContext(precedingChineseContext)
    }

    public func flushUserDictionaryNow() {
        userDictFlushTask?.cancel()
        userDictFlushTask = nil
        t9PersonalFreq.flushPendingSave()
        let engine = self.engine
        engineWarmupQueue.async {
            engine.flushUserDictionaryIfNeeded()
        }
    }

    private func scheduleUserDictionaryFlush() {
        userDictFlushTask?.cancel()
        userDictFlushTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.userDictFlushTask = nil
            let engine = self.engine
            self.engineWarmupQueue.async {
                engine.flushUserDictionaryIfNeeded()
            }
        }
    }

    public func handleMemoryWarning() {
        prewarmAlternateKeyboardTask?.cancel()
        prewarmAlternateKeyboardTask = nil
        onDeviceInputTask?.cancel()
        onDeviceInputTask = nil
        onDevicePredictionTask?.cancel()
        onDevicePredictionTask = nil
        let model = self.deviceModel
        Task.detached(priority: .utility) {
            await model.unload()
        }
        dismissCandidatePinPopover()
        panelTransitionAnimator.cancelActiveTransition()
        endSuggestionSession()
        ClipboardHub.stopIfInitialized()
        T9PinyinSession.releaseSentenceDecoderMemory()
        MixedEnglishMatcher.releaseMemory()
        englishTyping = EnglishTyping()
        activeDrawer = nil
        clearTransientDrawers()
        if mode != .t9 {
            t9View?.removeFromSuperview()
            t9View = nil
        } else {
            qwertyView?.removeFromSuperview()
            qwertyView = nil
        }
        let hasActiveComposition = composition.isComposing
            || !t9Session.isEmpty
            || isURLMode
            || !pendingColdStartEvents.isEmpty
        if !hasActiveComposition {
            invalidatePendingT9Decode()
            clearPendingColdStartEvents()
            warmedSchemaID = nil
            t9Session.reset()
            t9PartialPhraseBuffer = nil
            composition = .empty
        }
        engine.handleMemoryWarning()
        t9PersonalFreq.flushPendingSave()
        applyThemeAndRefresh()
    }

    public func syncPreferencesAndTheme(syncDocument: Bool = true) {
        endSuggestionSession()
        if syncDocument {
            documentDidChange()
        }
        englishTyping.reset()
        let saved = preferences.currentMode
        enabledModes = preferences.enabledModes
        mode = enabledModes.contains(saved) ? saved : (enabledModes.first ?? .t9)
        if mode != .english { lastChineseMode = mode }
        if !isWarmingUpEngine {
            if !isStandaloneT9Active, composition.isComposing, engine.activeSchemaID != activeSchema {
                invalidatePendingT9Decode()
                engine.clearComposition()
                composition = .empty
                t9Session.reset()
                activeDrawer = nil
            }
            if !isStandaloneT9Active, engine.isReady {
                engine.setOption("emoji", value: preferences.enableEmojiCandidates)
                engine.setOption("traditionalization", value: preferences.traditionalChinese)
                engine.setOption("fuzzy_pinyin", value: preferences.enableFuzzyPinyin)
        engine.setOption("sentence_first", value: preferences.decodingProfile == .sentence)
                engine.setPrecedingContext(precedingChineseContext)
            }
        }
        applyThemeAndRefresh()
    }

    /// Forces a full visual, layout, and glass-backdrop refresh after iOS detaches and re-attaches
    /// the keyboard extension's view to a new remote hosting window (e.g. during a system screenshot).
    public func recoverAfterWindowReattach() {
        panelTransitionAnimator.cancelActiveTransition()
        isHidden = false
        alpha = 1
        topBar.isHidden = false
        topBar.alpha = 1
        bodyContainer.isHidden = false
        bodyContainer.alpha = 1
        if gridBackdrop != nil {
            gridBackdrop?.removeFromSuperview()
            gridBackdrop = nil
        }
        applyThemeAndRefresh()
        setNeedsLayout()
        layoutIfNeeded()
        topBar.setNeedsLayout()
        topBar.layoutIfNeeded()
        topBar.layer.setNeedsDisplay()
        if let active = panelView(for: currentPanelIdentity) {
            active.isHidden = false
            active.alpha = 1
            active.setNeedsLayout()
            active.layoutIfNeeded()
            active.layer.setNeedsDisplay()
        }
        layer.setNeedsDisplay()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyThemeAndRefresh()
        }
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }

        let topBarLimitY = topBar.frame.maxY + max(0, bodyContainer.frame.minY - topBar.frame.maxY) * 0.5
        if point.y < topBarLimitY {
            let clamped = CGPoint(
                x: min(max(point.x, topBar.frame.minX), max(topBar.frame.minX, topBar.frame.maxX - 0.5)),
                y: min(max(point.y, topBar.frame.minY), max(topBar.frame.minY, topBar.frame.maxY - 0.5))
            )
            let topPoint = topBar.convert(clamped, from: self)
            if let topHit = topBar.hitTest(topPoint, with: event), topHit !== topBar {
                return topHit
            }
            return hit
        }

        // Route outer side padding, lower bodyGap, and bottom padding (capped so we never
        // steal system safe-area controls) to the active keyboard or drawer controls.
        let maxBodyY = min(bounds.maxY, bodyContainer.frame.maxY + 12)
        guard point.y >= topBarLimitY, point.y < maxBodyY else { return hit }

        if let touchView = activeTouchKeyboardView() {
            let local = touchView.convert(point, from: self)
            if let target = touchView.touchTarget(at: local) { return target }
            if let t9View, touchView === t9View, let sidebarHit = t9View.sidebarEdgeHitTest(local, with: event) {
                return sidebarHit
            }
        } else if activeDrawer == .candidates, let drawer = candidateDrawer, !drawer.isHidden {
            let local = drawer.convert(point, from: self)
            if let target = drawer.edgeHitTest(local, with: event) {
                return target
            }
        } else if let drawer = activeDrawer, drawer == .symbols || drawer == .emoji,
                  let symbolDrawer = gridDrawers[drawer], !symbolDrawer.isHidden {
            let local = symbolDrawer.convert(point, from: self)
            if let target = symbolDrawer.edgeHitTest(local, with: event) {
                return target
            }
        } else if (activeDrawer == .clipboard || activeDrawer == .phrases),
                  let listDrawer = textListDrawer, !listDrawer.isHidden {
            let local = listDrawer.convert(point, from: self)
            if let target = listDrawer.edgeHitTest(local, with: event) {
                return target
            }
        } else if activeDrawer == .quickSettings, let settingsDrawer = quickSettingsDrawer, !settingsDrawer.isHidden {
            let local = settingsDrawer.convert(point, from: self)
            if let target = settingsDrawer.edgeHitTest(local, with: event) {
                return target
            }
        }
        return hit
    }

    private func activeTouchKeyboardView() -> BaseTouchKeyboardView? {
        if let activeDrawer {
            if usesQwertySymbolDrawer,
               (activeDrawer == .numbers || activeDrawer == .symbols),
               let qwertySymbolDrawer, !qwertySymbolDrawer.isHidden {
                return qwertySymbolDrawer
            }
            if activeDrawer == .numbers, let numberPadDrawer, !numberPadDrawer.isHidden {
                return numberPadDrawer
            }
            return nil
        }
        if let t9View, !t9View.isHidden { return t9View }
        if let qwertyView, !qwertyView.isHidden { return qwertyView }
        return nil
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let isSeamless = currentTheme.isSeamlessGrid
        let padX: CGFloat = isSeamless ? 0 : 6
        let topBarH: CGFloat = 58
        let topPad: CGFloat = isSeamless ? 0 : 4
        let bodyGap: CGFloat = isSeamless ? 0 : 4
        let bottomPad: CGFloat = isSeamless ? safeAreaInsets.bottom : max(4, safeAreaInsets.bottom)

        topBar.frame = CGRect(x: padX, y: topPad, width: bounds.width - padX * 2, height: topBarH)
        let bodyY = topBar.frame.maxY + bodyGap
        let bodyH = max(0, bounds.height - bodyY - bottomPad)
        bodyContainer.frame = CGRect(x: padX, y: bodyY, width: bounds.width - padX * 2, height: bodyH)
        transitionOverlayView.frame = bodyContainer.frame

        let bodyBounds = bodyContainer.bounds
        t9View?.frame = bodyBounds
        qwertyView?.frame = bodyBounds
        candidateDrawer?.frame = bodyBounds
        numberPadDrawer?.frame = bodyBounds
        qwertySymbolDrawer?.frame = bodyBounds
        for drawer in gridDrawers.values { drawer.frame = bodyBounds }
        textListDrawer?.frame = bodyBounds
        quickSettingsDrawer?.frame = bodyBounds
        candidatePinPopover?.frame = bounds
        layoutLetterGlass()
    }

    private func layoutLetterGlass() {
        guard let gridBackdrop else { return }
        let keyboard: BaseTouchKeyboardView?
        var contentSurface: UIView?
        if let activeDrawer {
            switch activeDrawer {
            case .numbers:
                keyboard = usesQwertySymbolDrawer ? qwertySymbolDrawer : numberPadDrawer
            case .symbols:
                if usesQwertySymbolDrawer {
                    keyboard = qwertySymbolDrawer
                } else {
                    let drawer = gridDrawers[activeDrawer]
                    keyboard = drawer?.keyLayout
                    contentSurface = drawer?.symbolCandidates
                }
            case .emoji:
                let drawer = gridDrawers[activeDrawer]
                keyboard = drawer?.keyLayout
                contentSurface = drawer?.symbolCandidates
            case .phrases, .clipboard:
                keyboard = textListDrawer?.keyLayout
                contentSurface = textListDrawer?.contentSurface
            case .candidates, .quickSettings: keyboard = nil
            }
        } else {
            keyboard = mode == .t9 ? t9View : qwertyView
        }
        guard let keyboard, !bodyContainer.bounds.isEmpty else {
            gridBackdrop.isHidden = true
            return
        }
        // A newly opened drawer has not necessarily laid out its side rail yet.
        if let parent = keyboard.superview, parent !== bodyContainer { parent.layoutIfNeeded() }
        gridBackdrop.isHidden = false
        gridBackdrop.fit(to: keyboard, including: contentSurface, in: self)
    }

    @objc private func transparencyDidChange() {
        if currentTheme.isSeamlessGrid { applyThemeAndRefresh() }
    }

    // A single passive sibling stays behind the keys through presses and panel
    // switches. Never change view alpha or place the controls inside the effect.
    private func updateGridBackdrop() {
        guard #available(iOS 26.0, *), currentTheme.usesSeamlessGlass else {
            gridBackdrop?.removeFromSuperview()
            gridBackdrop = nil
            return
        }
        guard gridBackdrop == nil else { return }
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = false
        let backdrop = LetterGlassBackdrop(effect: effect)
        insertSubview(backdrop, at: 0)
        gridBackdrop = backdrop
        setNeedsLayout()
    }

    private func applyThemeAndRefresh() {
        panelTransitionAnimator.cancelActiveTransition()
        let wasSeamless = currentTheme.isSeamlessGrid
        let style = preferences.visualStyle
        var glass = false
        if #available(iOS 26.0, *), style == .seamlessGrid, !UIAccessibility.isReduceTransparencyEnabled {
            glass = preferences.seamlessGlass
        }
        currentTheme = KeyboardThemeResolver.tokens(
            for: traitCollection,
            style: style,
            seamlessGlass: glass,
            accentColorHex: preferences.accentColorHex
        )
        updateGridBackdrop()
        // Use a visually imperceptible 1% neutral underlay across the entire root view
        // so iOS keyboard extension remote hit-testing never treats outer padding, gaps,
        // or transparent areas anywhere on the keyboard as dead zones while still blending
        // seamlessly with the native iOS keyboard backdrop.
        backgroundColor = KeyboardThemeResolver.touchUnderlay
        if wasSeamless != currentTheme.isSeamlessGrid {
            setNeedsLayout()
        }

        let flick = preferences.enableFlickPunctuation
        let trackpad = preferences.enableSpaceTrackpad
        let haptics = preferences.enableHaptics
        let hapticStrength = preferences.hapticStrength
        let sound = preferences.enableKeySound
        let soundVolume = preferences.keySoundVolume
        let fullAccess = hasFullAccessProvider()

        for view in [t9View as BaseTouchKeyboardView?, qwertyView as BaseTouchKeyboardView?].compactMap({ $0 }) {
            view.flickEnabled = flick
            view.trackpadEnabled = trackpad
            view.hapticsEnabled = haptics
            view.hapticStrength = hapticStrength
            view.soundEnabled = sound
            view.soundVolume = soundVolume
            view.hasFullAccess = fullAccess
        }
        syncDrawerFeedback()
        if activeDrawer == .quickSettings { quickSettingsDrawer?.apply(theme: currentTheme) }
        refreshInput()
        updateVisibleContent()
        layoutLetterGlass()
    }

    private func syncDrawerFeedback() {
        let haptics = preferences.enableHaptics
        let hapticStrength = preferences.hapticStrength
        let sound = preferences.enableKeySound
        let soundVolume = preferences.keySoundVolume
        let soundStyle = preferences.keySoundStyle
        let soundEQ = preferences.keySoundEQ
        let fullAccess = hasFullAccessProvider()
        HapticController.shared.refreshAudioKeepAlive(
            soundEnabled: sound,
            soundStyle: soundStyle,
            soundEQ: soundEQ,
            hasFullAccess: fullAccess
        )
        let trackpad = preferences.enableSpaceTrackpad
        let flick = preferences.enableFlickPunctuation
        if let candidateDrawer {
            candidateDrawer.hapticsEnabled = haptics
            candidateDrawer.hapticStrength = hapticStrength
            candidateDrawer.soundEnabled = sound
            candidateDrawer.soundVolume = soundVolume
            candidateDrawer.hasFullAccess = fullAccess
        }
        if let numberPadDrawer {
            numberPadDrawer.flickEnabled = flick
            numberPadDrawer.trackpadEnabled = trackpad
            numberPadDrawer.hapticsEnabled = haptics
            numberPadDrawer.hapticStrength = hapticStrength
            numberPadDrawer.soundEnabled = sound
            numberPadDrawer.soundVolume = soundVolume
            numberPadDrawer.hasFullAccess = fullAccess
        }
        if let qwertySymbolDrawer {
            qwertySymbolDrawer.flickEnabled = flick
            qwertySymbolDrawer.trackpadEnabled = trackpad
            qwertySymbolDrawer.hapticsEnabled = haptics
            qwertySymbolDrawer.hapticStrength = hapticStrength
            qwertySymbolDrawer.soundEnabled = sound
            qwertySymbolDrawer.soundVolume = soundVolume
            qwertySymbolDrawer.hasFullAccess = fullAccess
        }
        for grid in gridDrawers.values {
            grid.syncTouchSettings(
                haptics: haptics,
                hapticStrength: hapticStrength,
                sound: sound,
                soundVolume: soundVolume,
                trackpad: trackpad,
                hasFullAccess: fullAccess
            )
        }
        if let textListDrawer {
            textListDrawer.syncTouchSettings(
                haptics: haptics,
                hapticStrength: hapticStrength,
                sound: sound,
                soundVolume: soundVolume,
                trackpad: trackpad,
                hasFullAccess: fullAccess
            )
        }
        if let quickSettingsDrawer {
            quickSettingsDrawer.hasFullAccess = fullAccess
        }
    }

    private var currentPanelIdentity: PanelIdentity {
        if let activeDrawer { return .drawer(activeDrawer) }
        return .keyboard(mode)
    }

    private func panelView(for identity: PanelIdentity) -> UIView? {
        switch identity {
        case .keyboard(let inputMode):
            return inputMode == .t9 ? ensureT9View() : ensureQwertyView()
        case .drawer(let drawer):
            switch drawer {
            case .candidates: return candidateDrawer
            case .numbers: return usesQwertySymbolDrawer ? qwertySymbolDrawer : numberPadDrawer
            case .symbols: return usesQwertySymbolDrawer ? qwertySymbolDrawer : gridDrawers[drawer]
            case .emoji: return gridDrawers[drawer]
            case .clipboard, .phrases: return textListDrawer
            case .quickSettings: return quickSettingsDrawer
            }
        }
    }

    private func capturePanelSnapshotIfNeeded(from fromView: UIView?) -> UIView? {
        guard PanelTransitionAnimator.requiresOutgoingSnapshot(for: preferences.panelTransitionStyle),
              !UIAccessibility.isReduceMotionEnabled,
              let fromView,
              !fromView.isHidden,
              !fromView.bounds.isEmpty,
              fromView.window != nil else { return nil }
        return fromView.snapshotView(afterScreenUpdates: false)
    }

    private func showSelectedContent(
        animatingFrom previousIdentity: PanelIdentity? = nil,
        outgoingSnapshot: UIView? = nil,
        animatePanelTransition: Bool = true
    ) {
        let shouldAnimate = previousIdentity != nil && preferences.panelTransitionStyle != .none
        refreshInput(animateModeChange: shouldAnimate)
        updateVisibleContent()
        // New drawers start with zero bounds. Make the incoming hit map ready
        // for a second finger before the next deferred root layout pass.
        let incoming = panelView(for: currentPanelIdentity)
            ?? bodyContainer.subviews.first(where: { !$0.isHidden })
        if let incoming {
            if incoming.frame != bodyContainer.bounds { incoming.frame = bodyContainer.bounds }
            incoming.layoutIfNeeded()
        }
        layoutLetterGlass()
        if animatePanelTransition, let previousIdentity, let incoming {
            panelTransitionAnimator.animate(
                bodyContainer: bodyContainer,
                overlay: transitionOverlayView,
                outgoingSnapshot: outgoingSnapshot,
                incomingView: incoming,
                fromIdentity: previousIdentity,
                toIdentity: currentPanelIdentity,
                enabledModes: enabledModes,
                style: preferences.panelTransitionStyle
            )
        } else {
            outgoingSnapshot?.removeFromSuperview()
        }
    }

    // Typing changes the current layout and candidate strip, not the keyboard settings.
    private func refreshInput(animateModeChange: Bool = false) {
        if let activeDrawer {
            switch activeDrawer {
            case .candidates:
                if mode == .t9 && t9PendingDecodeGeneration != nil {
                    break
                }
                let expanded: [Candidate]
                if isStandaloneT9Active {
                    expanded = t9Session.fetchStandaloneCandidates(
                        offset: 0,
                        limit: 40,
                        precedingContext: precedingChineseContext,
                        enableEmoji: preferences.enableEmojiCandidates,
                        traditionalChinese: preferences.traditionalChinese,
                        personalFrequency: t9PersonalFreq,
                        personalPredictions: personalPredictions,
                        decodingProfile: preferences.decodingProfile
                    )
                } else {
                    expanded = engine.fetchCandidates(offset: 0, limit: 40)
                }
                let pinned = currentPinnedTexts()
                let items = mergingCloud(with: displayedComposition.expandedCandidates(expanded))
                    .applyingPinned(pinned)
                let sidebar = (mode == .t9 && composition.isComposing)
                    ? t9Session.sidebarCandidates(from: displayedComposition.candidates) : []
                candidateDrawer?.update(
                    candidates: items,
                    pinyinCandidates: sidebar,
                    theme: currentTheme,
                    candidateFontSize: CGFloat(preferences.candidateFontSize),
                    pinnedTexts: Set(pinned)
                )
            case .numbers:
                if usesQwertySymbolDrawer {
                    qwertySymbolDrawer?.apply(
                        mode: mode,
                        theme: currentTheme,
                        isComposing: composition.isComposing,
                        returnKeyType: currentReturnKeyType
                    )
                } else {
                    numberPadDrawer?.apply(
                        theme: currentTheme,
                        isComposing: composition.isComposing,
                        returnKeyType: currentReturnKeyType,
                        isEnglish: mode == .english
                    )
                }
            case .symbols:
                if usesQwertySymbolDrawer {
                    qwertySymbolDrawer?.apply(
                        mode: mode,
                        theme: currentTheme,
                        isComposing: composition.isComposing,
                        returnKeyType: currentReturnKeyType
                    )
                } else {
                    gridDrawers[activeDrawer]?.apply(
                        theme: currentTheme,
                        isComposing: composition.isComposing,
                        returnKeyType: currentReturnKeyType,
                        isEnglish: mode == .english
                    )
                }
            case .emoji:
                gridDrawers[activeDrawer]?.apply(
                    theme: currentTheme,
                    isComposing: composition.isComposing,
                    returnKeyType: currentReturnKeyType,
                    isEnglish: mode == .english
                )
            case .clipboard, .phrases:
                textListDrawer?.apply(
                    theme: currentTheme,
                    isComposing: composition.isComposing,
                    returnKeyType: currentReturnKeyType,
                    isEnglish: mode == .english
                )
            default: break
            }
        } else if mode == .t9 {
            ensureT9View().updateState(
                activePunctuation: multiTapEngine.activeSymbol,
                isComposing: composition.isComposing,
                pinyinCandidates: composition.isComposing
                    ? t9Session.sidebarCandidates(from: displayedComposition.candidates) : [],
                returnKeyType: currentReturnKeyType,
                theme: currentTheme
            )
        } else {
            ensureQwertyView().updateState(
                mode: mode,
                shiftState: shiftState,
                isComposing: composition.isComposing,
                composingText: composition.preedit,
                pinyinScheme: preferences.pinyinScheme,
                activePunctuation: currentMultiTapEngine.activeSymbol,
                returnKeyType: currentReturnKeyType,
                theme: currentTheme
            )
        }
        refreshTopBar(animateModeChange: animateModeChange)
    }

    private var allowsSuggestions: Bool {
        guard mode != .english, let proxy = textProxyProvider?(),
              proxy.isSecureTextEntry != true else { return false }
        switch proxy.keyboardType {
        case .emailAddress, .URL, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad, .namePhonePad:
            return false
        default: break
        }
        switch proxy.textContentType {
        case .password, .newPassword, .oneTimeCode, .creditCardNumber, .username, .emailAddress, .telephoneNumber:
            return false
        default: return true
        }
    }

    private func mergingCloud(with local: [Candidate]) -> [Candidate] {
        guard !cloud.suggestions.isEmpty else { return local }
        let insertIndex: Int
        if let cloudInsertIndex {
            insertIndex = cloudInsertIndex
        } else if cloud.arrivedWithinFastWindow {
            insertIndex = 1
        } else {
            insertIndex = local.count
        }
        return cloud.merging(with: local, insertAt: insertIndex)
    }

    var topBarCandidatesForTesting: [Candidate] { topBar.displayedCandidates }

    private func refreshTopBar(animateModeChange: Bool = false, animateCloudArrival: Bool = false) {
        let rawItems = mergingCloud(with: prediction?.items ?? displayedComposition.candidates)
        let pinned = prediction == nil ? currentPinnedTexts() : []
        let items = pinned.isEmpty ? rawItems : rawItems.applyingPinned(pinned)
        let t9Segments: [T9PreeditSegment] = (mode == .t9 && prediction == nil && composition.isComposing
            && items.first?.isT9TypoCorrection != true
            && !composition.preedit.unicodeScalars.contains(where: { $0.properties.isIdeographic }))
            ? t9Session.preeditSegments(candidateReading: items.first?.comment)
            : []
        topBar.update(mode: mode, enabledModes: enabledModes, composition: displayedComposition,
                      items: items,
                      predicting: prediction != nil,
                      activeDrawer: activeDrawer,
                      theme: currentTheme,
                      candidateFontSize: CGFloat(preferences.candidateFontSize),
                      animateModeChange: animateModeChange,
                      animateCloudArrival: animateCloudArrival,
                      undoClearPreview: undoClearPreview,
                      verificationCode: activeVerificationCode,
                      pinnedTexts: Set(pinned),
                      t9PreeditSegments: t9Segments)
        syncMarkedTextWithProxy()
    }

    private func syncMarkedTextWithProxy() {
        guard let proxy = textProxyProvider?() else { return }
        if preferences.enableInlineMarkedText, composition.isComposing, !displayedComposition.preedit.isEmpty {
            let desired = displayedComposition.preedit
            if desired != activeMarkedText {
                let nsLen = (desired as NSString).length
                proxy.setMarkedText(desired, selectedRange: NSRange(location: nsLen, length: 0))
                activeMarkedText = desired
            }
        } else if !activeMarkedText.isEmpty {
            proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            proxy.unmarkText()
            activeMarkedText = ""
        }
    }

    private func consumePendingCommitUndo(deletedChars: Int) {
        guard deletedChars > 0, var undo = pendingCommitUndo else { return }
        if (ContinuousClock.now - undo.committedAt) > .seconds(6) {
            pendingCommitUndo = nil
            return
        }
        undo.remainingCharsToDelete -= deletedChars
        if undo.remainingCharsToDelete <= 0 {
            pendingCommitUndo = nil
            for item in undo.t9Records {
                t9PersonalFreq.undoSelection(
                    digits: item.digits,
                    text: item.text,
                    reading: item.reading,
                    wasCorrection: item.wasCorrection
                )
            }
            if let tr = undo.transition {
                personalPredictions.undoTransition(from: tr.from, to: tr.to)
            }
            if undo.usedStandaloneEngine {
                (engine as? StandaloneChineseEngine)?.undoLastLearnedCommit(matchingText: undo.committedText)
            }
        } else {
            pendingCommitUndo = undo
        }
    }

    private var currentPinRawCode: String? {
        guard composition.isComposing, prediction == nil else { return nil }
        switch mode {
        case .t9:
            let query = t9Session.rimeQueryString()
            return query.isEmpty ? nil : query
        case .pinyin26, .wubi86:
            return composition.preedit.isEmpty ? nil : composition.preedit
        case .english:
            return nil
        }
    }

    private func currentPinnedTexts() -> [String] {
        guard let rawCode = currentPinRawCode else { return [] }
        return pinnedStore.pinnedTexts(for: mode, rawCode: rawCode)
    }

    private func presentCandidatePinPopover(for candidate: Candidate, sourceRect: CGRect) {
        guard let rawCode = currentPinRawCode,
              PinnedCandidateStore.normalizeCode(rawCode, mode: mode) != nil else { return }
        dismissCandidatePinPopover()
        if preferences.enableHaptics {
            pinHaptic.prepare()
            pinHaptic.impactOccurred()
        }
        let currentlyPinned = pinnedStore.isPinned(candidate.text, for: mode, rawCode: rawCode)
        let popover = CandidatePinPopoverView(frame: bounds)
        addSubview(popover)
        candidatePinPopover = popover
        popover.present(
            candidateText: candidate.text,
            isPinned: currentlyPinned,
            from: sourceRect,
            theme: currentTheme,
            onAction: { [weak self] in
                guard let self else { return }
                self.dismissCandidatePinPopover()
                if currentlyPinned {
                    self.pinnedStore.unpin(candidate.text, for: self.mode, rawCode: rawCode)
                } else {
                    self.pinnedStore.pin(candidate.text, for: self.mode, rawCode: rawCode)
                }
                if self.preferences.enableHaptics {
                    self.pinHaptic.impactOccurred()
                }
                self.refreshInput()
            },
            onDismiss: { [weak self] in
                self?.dismissCandidatePinPopover()
            }
        )
    }

    private func dismissCandidatePinPopover() {
        candidatePinPopover?.removeFromSuperview()
        candidatePinPopover = nil
    }

    private func recordInsertedText(_ text: String) {
        guard !text.isEmpty else { return }
        recentInsertedTail.append(text)
        if recentInsertedTail.count > 32 {
            recentInsertedTail = String(recentInsertedTail.suffix(32))
        }
    }

    private func insertToProxy(_ text: String) {
        guard !text.isEmpty, let proxy = textProxyProvider?() else { return }
        // UIKit replaces active marked text automatically when insertText is called.
        activeMarkedText = ""
        proxy.insertText(text)
        recordInsertedText(text)
    }

    private func dismissClearUndoIfNeeded(refresh: Bool = true) {
        guard clearUndoSnapshot != nil else { return }
        clearUndoSnapshot = nil
        if refresh { refreshTopBar() }
    }

    private func restoreClearUndo() {
        guard let snapshot = clearUndoSnapshot else { return }
        clearUndoSnapshot = nil
        topBarDidDismissPredictions()
        englishTyping.reset()
        lastSpaceTapTime = 0
        resetMultiTap()

        switch snapshot {
        case let .committedText(text):
            insertToProxy(text)
            refreshTopBar()
        case let .composing(savedMode, text):
            if mode == savedMode {
                if mode == .t9 {
                    t9Session.reset()
                    for ch in text {
                        if ("2"..."9").contains(ch) {
                            t9Session.appendDigit(ch)
                        } else if ch == "'" {
                            t9Session.appendSegmentSeparator()
                        }
                    }
                    syncT9EngineAndRefresh()
                } else if canUseURLMode && !URLInputMatcher.shouldReturnToPinyin(buffer: text) {
                    applyURLBuffer(text)
                } else {
                    ensureInputSchema()
                    let state = engine.replaceComposition(with: text)
                    applyCompositionSnapshot(state)
                }
            } else {
                insertToProxy(text)
                refreshTopBar()
            }
        }
    }

    private var canRefreshSuggestions: Bool {
        topBar.acceptsSuggestions && (activeDrawer == nil ||
            (activeDrawer == .candidates && candidateDrawer?.acceptsSuggestions == true))
    }

    private func acceptCloudResults() {
        // Do not move the candidates under a finger or reset a scrolled list.
        guard canRefreshSuggestions else {
            cloudInsertIndex = nil
            cloud.reset()
            return
        }
        // Fast arrivals (cache hits or quick responses <= 120ms) blend into position 2 before
        // the user locks onto default candidates; slower responses append after visible items
        // so they never displace a candidate the user is about to tap.
        if cloud.arrivedWithinFastWindow {
            cloudInsertIndex = 1
        } else {
            cloudInsertIndex = activeDrawer == .candidates
                ? (candidateDrawer?.visibleCandidateCount ?? topBar.visibleCandidateCount)
                : topBar.visibleCandidateCount
        }
        if activeDrawer == .candidates { refreshInput() }
        else { refreshTopBar(animateCloudArrival: true) }
    }

    private func cloudPermission(prediction: Bool) -> @MainActor () -> Bool {
        let id = documentID
        return { [weak self] in
            guard let self, prediction ? preferences.predictionMode == .online : preferences.cloudPinyinEnabled,
                  window != nil, hasFullAccessProvider(), allowsSuggestions,
                  let id, textProxyProvider?()?.safeDocumentIdentifier == id else { return false }
            return true
        }
    }

    @discardableResult
    private func recordChineseWordTransition(_ word: String) -> (from: String, to: String)? {
        guard allowsSuggestions, !word.isEmpty,
              word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
            lastCommittedChineseWord = nil
            return nil
        }
        let recorded: (from: String, to: String)?
        if let previous = lastCommittedChineseWord {
            personalPredictions.recordTransition(from: previous, to: word)
            recorded = (previous, word)
        } else {
            recorded = nil
        }
        lastCommittedChineseWord = word
        return recorded
    }

    private func onlinePredictionQuery(after word: String, contextBeforeInsert: String? = nil) -> String {
        let source: String
        if let before = textProxyProvider?()?.documentContextBeforeInput, before.hasSuffix(word) {
            source = before
        } else if let prior = contextBeforeInsert, !prior.isEmpty {
            source = prior + word
        } else {
            return word
        }
        let scalars = Array(source.unicodeScalars)
        var start = scalars.count
        while start > 0 && scalars[start - 1].properties.isIdeographic && (scalars.count - start) < 6 {
            start -= 1
        }
        let context = String(String.UnicodeScalarView(scalars[start...]))
        return context.unicodeScalars.count >= word.unicodeScalars.count ? context : word
    }

    private func preparePredictions(after word: String, contextBeforeInsert: String? = nil) {
        // A following tap has already started the next word during a rolling space press.
        guard t9View?.hasTypingTouch != true, qwertyView?.hasTypingTouch != true,
              !composition.isComposing, !word.isEmpty, preferences.predictionMode != .off,
              allowsSuggestions, activeDrawer == nil, word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
            return
        }
        let longContext = onlinePredictionQuery(after: word, contextBeforeInsert: contextBeforeInsert)
        let personal = personalPredictions.predictions(after: word)
        let punct = WordPrediction.punctuation(after: longContext)
        let longBuiltIn = longContext != word ? WordPrediction.local(after: longContext) : []
        let builtIn = WordPrediction.local(after: word)
        var seen = Set<String>()
        // Place high-confidence punctuation suggestions right after top personal prediction (or at slot 0).
        let mergedTexts = (Array(personal.prefix(1)) + punct + Array(personal.dropFirst(1)) + longBuiltIn + builtIn)
            .filter { seen.insert($0).inserted }
        let items = mergedTexts.enumerated().map {
            Candidate(index: -200 - $0.offset, text: $0.element)
        }
        prediction = (word, items)
        predictionSetAt = .now
        predictionContextBeforeInsert = contextBeforeInsert
        switch preferences.predictionMode {
        case .online:
            cloud.predict(after: longContext, local: items, allowed: cloudPermission(prediction: true)) { [weak self] in
                self?.acceptCloudResults()
            }
        case .onDevice:
            scheduleOnDevicePrediction(after: word, context: longContext, local: items)
        case .local, .off: break
        }
    }

    private var precedingChineseContext: String {
        guard allowsSuggestions,
              let proxy = textProxyProvider?(), proxy.selectedText?.isEmpty != false,
              let before = proxy.documentContextBeforeInput else { return "" }
        var scalars: [Unicode.Scalar] = []
        for scalar in before.unicodeScalars.reversed() {
            let v = scalar.value
            let isDigit = (48...57).contains(v) || (0xFF10...0xFF19).contains(v)
            guard scalar.properties.isIdeographic || isDigit else { break }
            scalars.append(scalar)
            if scalars.count == 4 { break }
        }
        guard !scalars.isEmpty else { return "" }
        return String(String.UnicodeScalarView(scalars.reversed()))
    }

    private func scheduleOnDeviceInputRerank(for snapshot: CompositionState) {
        onDeviceInputTask?.cancel()
        onDeviceInputTask = nil
        guard (mode == .t9 || mode == .pinyin26),
              allowsSuggestions,
              !snapshot.candidates.isEmpty else { return }

        let expectedPreedit = snapshot.preedit
        let expectedCandidates = snapshot.candidates
        let expectedDocID = documentID
        let context = precedingChineseContext
        let recall: DeviceLanguageModel.Recall
        if mode == .pinyin26 && !preferences.pinyinScheme.isDoublePinyin {
            let compact = expectedPreedit.replacingOccurrences(of: " ", with: "")
            recall = .pinyin(compact)
        } else {
            recall = .pool(expectedCandidates)
        }
        let model = self.deviceModel
        onDeviceInputTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            guard !Task.isCancelled else { return }
            let expires = ContinuousClock.now + .milliseconds(80)
            let reranked = await model.rank(
                expectedCandidates,
                context: context,
                for: .input,
                recall: recall,
                expires: expires
            )
            guard !Task.isCancelled, reranked != expectedCandidates else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.documentID == expectedDocID,
                      self.preferences.candidateMode == .onDevice,
                      self.composition.isComposing,
                      self.composition.preedit == expectedPreedit,
                      self.composition.candidates == expectedCandidates,
                      self.canRefreshSuggestions else { return }
                self.composition = CompositionState(
                    preedit: self.composition.preedit,
                    committedText: nil,
                    candidates: reranked,
                    hasMoreCandidates: self.composition.hasMoreCandidates
                )
                if self.activeDrawer == .candidates {
                    self.refreshInput()
                } else {
                    self.refreshTopBar()
                }
            }
        }
    }

    private func scheduleOnDevicePrediction(after word: String, context: String, local items: [Candidate]) {
        onDevicePredictionTask?.cancel()
        onDevicePredictionTask = nil
        guard allowsSuggestions, !context.isEmpty else { return }

        let expectedDocID = documentID
        let model = self.deviceModel
        onDevicePredictionTask = Task { [weak self] in
            let expires = ContinuousClock.now + .milliseconds(80)
            let reranked = await model.rank(
                items,
                context: context,
                for: .prediction,
                expires: expires
            )
            guard !Task.isCancelled, reranked != items else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.documentID == expectedDocID,
                      self.preferences.predictionMode == .onDevice,
                      !self.composition.isComposing,
                      self.prediction?.word == word,
                      self.canRefreshSuggestions else { return }
                self.prediction = (word, reranked)
                self.refreshTopBar()
            }
        }
    }

    public func endSuggestionSession() {
        onDevicePredictionTask?.cancel()
        onDevicePredictionTask = nil
        cloudInsertIndex = nil
        cloud.reset()
        prediction = nil
        predictionSetAt = nil
        predictionContextBeforeInsert = nil
    }

    public func documentDidChange() {
        HapticController.shared.prepareIfStale(hapticsEnabled: preferences.enableHaptics)
        guard let proxy = textProxyProvider?(),
              let id = proxy.safeDocumentIdentifier else {
            return
        }
        let nextReturnKeyType = proxy.returnKeyType ?? .default
        let returnKeyChanged = currentReturnKeyType != nextReturnKeyType
        if returnKeyChanged {
            currentReturnKeyType = nextReturnKeyType
        }
        if documentID != id {
            dismissCandidatePinPopover()
            documentID = id
            activeMarkedText = ""
            pendingCommitUndo = nil
            clearUndoSnapshot = nil
            recentInsertedTail.removeAll(keepingCapacity: true)
            lastCommittedChineseWord = nil
            lastSingleDeletedCommitted = ""
            lastSingleDeletedComposing = nil
            endSuggestionSession()
            clearPendingColdStartEvents()
            if composition.isComposing || isURLMode {
                invalidatePendingT9Decode()
                if !isWarmingUpEngine { engine.clearComposition() }
                t9Session.reset()
                urlBuffer = ""
                urlContextPrefix = ""
                composition = .empty
                activeDrawer = nil
                applyThemeAndRefresh()
            } else if returnKeyChanged {
                refreshInput()
            } else {
                refreshTopBar()
            }
        } else {
            if let prediction {
                // Some hosts echo our own insert asynchronously over XPC, briefly reporting
                // the pre-insert context before the committed word appears in documentContextBeforeInput.
                if proxy.selectedText?.isEmpty == false {
                    topBarDidDismissPredictions()
                } else if let before = proxy.documentContextBeforeInput, !before.hasSuffix(prediction.word) {
                    let withinEchoGrace = predictionSetAt.map { (ContinuousClock.now - $0) < .milliseconds(350) } ?? false
                    let isPreInsertEcho = withinEchoGrace && (before.isEmpty || before == predictionContextBeforeInsert)
                    if !isPreInsertEcho {
                        topBarDidDismissPredictions()
                    }
                }
            }
            if returnKeyChanged {
                refreshInput()
            }
        }
    }

    private func updateVisibleContent() {
        t9View?.isHidden = (activeDrawer != nil) || (mode != .t9)
        qwertyView?.isHidden = (activeDrawer != nil) || (mode == .t9)

        let showQwertySym = usesQwertySymbolDrawer && (activeDrawer == .numbers || activeDrawer == .symbols)
        candidateDrawer?.isHidden = (activeDrawer != .candidates)
        numberPadDrawer?.isHidden = (activeDrawer != .numbers) || usesQwertySymbolDrawer
        qwertySymbolDrawer?.isHidden = !showQwertySym
        for (kind, drawer) in gridDrawers {
            drawer.isHidden = (activeDrawer != kind) || (kind == .symbols && usesQwertySymbolDrawer)
        }
        textListDrawer?.isHidden = (activeDrawer != .clipboard && activeDrawer != .phrases)
        quickSettingsDrawer?.isHidden = (activeDrawer != .quickSettings)
    }

    private func clearTransientDrawers() {
        candidateDrawer?.removeFromSuperview(); candidateDrawer = nil
        numberPadDrawer?.removeFromSuperview(); numberPadDrawer = nil
        qwertySymbolDrawer?.removeFromSuperview(); qwertySymbolDrawer = nil
        for drawer in gridDrawers.values { drawer.removeFromSuperview() }
        gridDrawers.removeAll()
        textListDrawer?.removeFromSuperview(); textListDrawer = nil
        quickSettingsDrawer?.removeFromSuperview(); quickSettingsDrawer = nil
    }

    private func switchMode(to newMode: InputMode) {
        dismissCandidatePinPopover()
        guard enabledModes.contains(newMode) else { return }
        guard newMode != mode else {
            if activeDrawer != nil {
                HapticController.shared.triggerKeyTap(
                    hapticsEnabled: preferences.enableHaptics,
                    hapticStrength: preferences.hapticStrength,
                    soundEnabled: preferences.enableKeySound,
                    soundVolume: preferences.keySoundVolume,
                    kind: .modifier,
                    hasFullAccess: hasFullAccessProvider()
                )
                drawerDidClose()
            }
            return
        }
        HapticController.shared.triggerKeyTap(
            hapticsEnabled: preferences.enableHaptics,
            hapticStrength: preferences.hapticStrength,
            soundEnabled: preferences.enableKeySound,
            soundVolume: preferences.keySoundVolume,
            kind: .modifier,
            hasFullAccess: hasFullAccessProvider()
        )
        panelTransitionAnimator.cancelActiveTransition()
        let previousIdentity = currentPanelIdentity
        let sameKeyboardSurface = activeDrawer == nil && (mode != .t9) && (newMode != .t9)
        let snapshot = sameKeyboardSurface
            ? nil
            : capturePanelSnapshotIfNeeded(from: panelView(for: previousIdentity))

        endSuggestionSession()
        clearPendingColdStartEvents()
        englishTyping.reset()
        lastSpaceTapTime = 0
        commitActiveCompositionIfNeeded()
        invalidatePendingT9Decode()
        resetMultiTap()
        t9Session.reset()
        t9PartialPhraseBuffer = nil
        if mode != .english { lastChineseMode = mode }
        mode = newMode
        if mode != .english { lastChineseMode = mode }
        preferences.currentMode = newMode
        activeDrawer = nil
        shiftState = .off
        showSelectedContent(
            animatingFrom: previousIdentity,
            outgoingSnapshot: snapshot,
            animatePanelTransition: !sameKeyboardSurface
        )
        activateEngineIfNeeded()
    }

    private func commitActiveCompositionIfNeeded() {
        if isURLMode {
            let raw = urlBuffer
            urlBuffer = ""
            urlContextPrefix = ""
            composition = .empty
            if !raw.isEmpty { insertToProxy(raw) }
            return
        }
        flushPendingT9DecodeIfNeeded()
        guard composition.isComposing else { return }
        if let first = displayedComposition.candidates.first,
           first.isRecalledSentence || first.isT9Sentence || first.isT9StandaloneFull || first.isT9SentencePrefix || first.isT9EmojiCandidate || first.isT9Abbreviation || first.isT9TypoCorrection || first.isT9Learned || first.isMixedEnglish || first.isPinnedVirtual || first.isContactLexicon || first.isSentenceFinalParticle {
            if mode == .t9, !first.isMixedEnglish, !first.isT9TypoCorrection, !first.isT9EmojiCandidate {
                t9PersonalFreq.recordSelection(digits: t9Session.fullDigitString, text: first.text, reading: first.comment)
            }
            insertToProxy(first.text)
        } else if let first = displayedComposition.candidates.first, first.index > 0 {
            let selection = engine.selectCandidate(at: first.index)
            if let text = selection.committedText {
                insertToProxy(text)
            }
            if selection.isComposing, let rest = engine.commitComposition() {
                insertToProxy(rest)
            }
        } else if !isStandaloneT9Active, let committed = engine.commitComposition(), !committed.isEmpty {
            insertToProxy(committed)
        } else if let first = composition.candidates.first {
            let state = engine.selectCandidate(at: first.index)
            if let text = state.committedText, !text.isEmpty {
                insertToProxy(text)
            }
        }
        if !isStandaloneT9Active {
            engine.clearComposition()
        }
        t9Session.reset()
        t9PartialPhraseBuffer = nil
        composition = .empty
    }

    private func invalidatePendingT9Decode() {
        t9DecodeGen.invalidate()
        t9PendingDecodeGeneration = nil
    }

    private func flushPendingT9DecodeIfNeeded() {
        guard mode == .t9, t9PendingDecodeGeneration != nil, !t9Session.isEmpty else { return }
        syncT9EngineAndRefresh(forceSync: true)
    }

    private struct T9DecodeResult: Sendable {
        let raw: CompositionState
        let candidates: [Candidate]
    }

    private nonisolated static func runT9DecodePipeline(
        engine: InputEngineProtocol,
        standalone: Bool,
        schemaID: String?,
        enableEmoji: Bool,
        traditionalChinese: Bool,
        session: T9PinyinSession,
        precedingContext: String,
        correctionStrength: CorrectionStrength,
        decodingProfile: DecodingProfile,
        abbreviationMode: T9AbbreviationMode,
        freqSnapshot: T9PersonalFrequencyStore.DecodeSnapshot,
        predSnapshot: PersonalPredictionStore.DecodeSnapshot,
        isCancelled: () -> Bool
    ) -> T9DecodeResult? {
        if isCancelled() { return nil }

        let raw: CompositionState
        var candidates: [Candidate]

        if standalone {
            let (decoded, hasMore) = session.decodeStandaloneCandidates(
                precedingContext: precedingContext,
                enableEmoji: enableEmoji,
                traditionalChinese: traditionalChinese,
                personalFreqSnapshot: freqSnapshot,
                personalPredSnapshot: predSnapshot,
                decodingProfile: decodingProfile,
                isCancelled: isCancelled
            )
            if isCancelled() { return nil }
            candidates = decoded
            let preedit = session.displayPreedit(candidateReading: decoded.first?.comment)
            raw = CompositionState(
                preedit: preedit.isEmpty ? session.fullDigitString : preedit,
                committedText: nil,
                candidates: decoded,
                hasMoreCandidates: hasMore
            )
        } else {
            if let schemaID, engine.activeSchemaID != schemaID {
                _ = engine.selectSchema(schemaID)
            }
            engine.setOption("emoji", value: enableEmoji)
            engine.setOption("traditionalization", value: traditionalChinese)
            if isCancelled() { return nil }
            raw = engine.replaceComposition(with: session.rimeQueryString())
            if isCancelled() { return nil }
            candidates = raw.candidates
        }

        let didTriggerAbbreviationProbe: Bool
        if raw.committedText == nil,
           abbreviationMode != .fullOnly,
           candidates.first?.isT9FullSentence != true {
            candidates = session.mergingLocalAbbreviationCandidates(
                into: candidates,
                precedingContext: precedingContext,
                personalFreqSnapshot: freqSnapshot,
                decodingProfile: decodingProfile
            )
            didTriggerAbbreviationProbe = candidates.contains(where: \.isT9Abbreviation)
        } else {
            didTriggerAbbreviationProbe = false
        }
        if isCancelled() { return nil }

        if raw.committedText == nil,
           abbreviationMode != .fullOnly,
           !didTriggerAbbreviationProbe {
            candidates = session.mergingMixedAbbreviationCandidates(
                into: candidates,
                precedingContext: precedingContext,
                personalFreqSnapshot: freqSnapshot,
                personalPredSnapshot: predSnapshot,
                decodingProfile: decodingProfile,
                trailingInitialOnly: abbreviationMode == .trailingOnly,
                isCancelled: isCancelled
            )
        }
        if isCancelled() { return nil }

        if raw.committedText == nil, abbreviationMode == .mixed {
            candidates = session.mergingShortInitialCandidates(
                into: candidates,
                precedingContext: precedingContext,
                personalFreqSnapshot: freqSnapshot,
                decodingProfile: decodingProfile
            )
        }
        if isCancelled() { return nil }

        if raw.committedText == nil {
            candidates = session.mergingTypoCorrectionCandidates(
                into: candidates,
                strength: correctionStrength,
                precedingContext: precedingContext,
                personalFreqSnapshot: freqSnapshot,
                preserveAbbreviation: didTriggerAbbreviationProbe,
                isCancelled: isCancelled
            )
        }
        if isCancelled() { return nil }
        if raw.committedText == nil {
            candidates = session.applyingUnpinnedPreference(to: candidates)
        }
        return T9DecodeResult(raw: raw, candidates: candidates)
    }

    private func finalizeT9DecodeResult(_ result: T9DecodeResult) {
        let raw = result.raw
        var candidates = result.candidates
        if raw.committedText == nil {
            let t9ContactMatches = contactLexiconStore.t9Matches(
                forDigits: t9Session.fullDigitString,
                lockedPrefixes: t9Session.lockedSegments.map(\.pinyin)
            )
            if !t9ContactMatches.isEmpty {
                candidates = candidates.mergingContactMatches(
                    t9ContactMatches,
                    codeLength: t9Session.fullDigitString.count
                )
            }
            candidates = t9PersonalFreq.applyingLearnedPreferences(
                to: candidates,
                digits: t9Session.fullDigitString,
                lockedPrefixes: t9Session.lockedSegments.map(\.pinyin)
            )
        }
        let displayPreedit: String
        if let first = candidates.first, first.isT9TypoCorrection, let reading = first.comment, !reading.isEmpty {
            displayPreedit = reading
        } else {
            displayPreedit = t9Session.displayPreedit(candidateReading: candidates.first?.comment)
        }
        let mapped = CompositionState(
            preedit: displayPreedit.isEmpty ? raw.preedit : displayPreedit,
            committedText: raw.committedText,
            candidates: candidates,
            hasMoreCandidates: raw.hasMoreCandidates
        ).mergingMixedEnglishForT9(
            digits: t9Session.unlockedInput,
            hasLockedSegments: !t9Session.lockedSegments.isEmpty,
            enabled: preferences.mixedEnglishInput
        )
        applyCompositionSnapshot(mapped)
    }

    private func syncT9EngineAndRefresh(forceSync: Bool = false) {
        guard mode == .t9 else { return }
        if t9Session.isEmpty {
            invalidatePendingT9Decode()
            t9PartialPhraseBuffer = nil
            if !isStandaloneT9Active {
                engine.clearComposition()
            }
            composition = .empty
            if activeDrawer == .candidates {
                activeDrawer = nil
            }
            applyThemeAndRefresh()
            return
        }

        let standalone = useStandaloneT9Engine
        let context = precedingChineseContext
        let freqSnapshot = t9PersonalFreq.makeDecodeSnapshot()
        let predSnapshot = personalPredictions.makeDecodeSnapshot()
        let correctionStrength = preferences.effectiveT9CorrectionStrength
        let decodingProfile = preferences.decodingProfile
        let abbreviationMode = preferences.t9AbbreviationMode
        let enableEmoji = preferences.enableEmojiCandidates
        let traditionalChinese = preferences.traditionalChinese
        let schemaID = activeSchema

        if !forceSync && shouldUseAsyncT9Decode {
            let gen = t9DecodeGen.next()
            t9PendingDecodeGeneration = gen

            // Immediately echo the updated preedit & sidebar on the main thread (< 0.5ms)
            // so rapid typing/mashing feels instantaneous and never drops touches or haptics.
            let instantPreedit = t9Session.displayPreedit()
            composition = CompositionState(
                preedit: instantPreedit.isEmpty ? t9Session.fullDigitString : instantPreedit,
                committedText: nil,
                candidates: composition.candidates,
                hasMoreCandidates: composition.hasMoreCandidates
            )
            refreshInput()

            let sessionCopy = t9Session.makeSnapshotCopy()
            let engine = self.engine
            let genBox = self.t9DecodeGen
            t9DecodeQueue.async { [weak self] in
                guard let result = Self.runT9DecodePipeline(
                    engine: engine,
                    standalone: standalone,
                    schemaID: schemaID,
                    enableEmoji: enableEmoji,
                    traditionalChinese: traditionalChinese,
                    session: sessionCopy,
                    precedingContext: context,
                    correctionStrength: correctionStrength,
                    decodingProfile: decodingProfile,
                    abbreviationMode: abbreviationMode,
                    freqSnapshot: freqSnapshot,
                    predSnapshot: predSnapshot,
                    isCancelled: { !genBox.isCurrent(gen) }
                ) else { return }
                Task { @MainActor [weak self] in
                    guard let self, genBox.isCurrent(gen),
                          self.mode == .t9, !self.t9Session.isEmpty else { return }
                    self.t9PendingDecodeGeneration = nil
                    self.finalizeT9DecodeResult(result)
                }
            }
            return
        }

        invalidatePendingT9Decode()
        if !standalone {
            ensureInputSchema()
        }
        guard let result = Self.runT9DecodePipeline(
            engine: engine,
            standalone: standalone,
            schemaID: schemaID,
            enableEmoji: enableEmoji,
            traditionalChinese: traditionalChinese,
            session: t9Session,
            precedingContext: context,
            correctionStrength: correctionStrength,
            decodingProfile: decodingProfile,
            abbreviationMode: abbreviationMode,
            freqSnapshot: freqSnapshot,
            predSnapshot: predSnapshot,
            isCancelled: { false }
        ) else { return }
        finalizeT9DecodeResult(result)
    }

    private func applyCompositionSnapshot(_ state: CompositionState, afterSelection: Bool = false) {
        let contextBeforeInsert = (afterSelection && state.committedText?.isEmpty == false)
            ? textProxyProvider?()?.documentContextBeforeInput
            : nil
        if let committed = state.committedText, !committed.isEmpty {
            insertToProxy(committed)
            let recordedTransition = recordChineseWordTransition(committed)
            if afterSelection {
                pendingCommitUndo = PendingCommitUndo(
                    committedText: committed,
                    remainingCharsToDelete: committed.count,
                    committedAt: .now,
                    t9Records: [],
                    transition: recordedTransition,
                    usedStandaloneEngine: true
                )
            } else {
                pendingCommitUndo = nil
            }
            scheduleUserDictionaryFlush()
            if !isStandaloneT9Active && engine.isReady {
                engine.setPrecedingContext(precedingChineseContext)
            }
        }
        if mode == .pinyin26 {
            var nextState = state
                .mergingMixedEnglishForPinyin(enabled: preferences.mixedEnglishInput)
                .mergingBareAtEmailCandidates(beforeCursor: committedTextBeforeCursor)
            if !preferences.pinyinScheme.isDoublePinyin {
                nextState = nextState.mergingContactLexiconForPinyin(store: contactLexiconStore)
            }
            composition = nextState
        } else {
            composition = state
        }
        onDeviceInputTask?.cancel()
        onDeviceInputTask = nil
        if composition.isComposing {
            switch preferences.candidateMode {
            case .online:
                cloud.update(mode: mode, composition: composition, allowed: cloudPermission(prediction: false)) { [weak self] in
                    self?.acceptCloudResults()
                }
            case .onDevice:
                scheduleOnDeviceInputRerank(for: composition)
            case .local: break
            }
        }
        let closingCandidatesDrawer = !composition.isComposing && activeDrawer == .candidates
        let previousIdentity = closingCandidatesDrawer ? currentPanelIdentity : nil
        let outgoingSnapshot = closingCandidatesDrawer
            ? capturePanelSnapshotIfNeeded(from: panelView(for: currentPanelIdentity))
            : nil
        if closingCandidatesDrawer {
            panelTransitionAnimator.cancelActiveTransition()
            activeDrawer = nil
        }
        if afterSelection, let committed = state.committedText {
            preparePredictions(after: committed, contextBeforeInsert: contextBeforeInsert)
        }
        if let previousIdentity {
            showSelectedContent(animatingFrom: previousIdentity, outgoingSnapshot: outgoingSnapshot)
        } else {
            refreshInput()
        }
    }

    private func applyURLBuffer(_ buffer: String, contextPrefix: String? = nil) {
        if let contextPrefix {
            urlContextPrefix = contextPrefix
        }
        urlBuffer = buffer
        if buffer.isEmpty {
            urlContextPrefix = ""
            composition = .empty
            if activeDrawer == .candidates { activeDrawer = nil }
            applyThemeAndRefresh()
            return
        }
        endSuggestionSession()
        composition = URLInputMatcher.compositionState(
            contextPrefix: urlContextPrefix,
            for: buffer,
            limit: 10
        )
        refreshInput()
    }

    private func tryHandleURLInput(_ text: String) -> Bool {
        guard canUseURLMode else { return false }
        if isURLMode {
            guard let char = URLInputMatcher.normalizedContinuation(for: text) else {
                return false
            }
            applyURLBuffer(urlBuffer + char)
            return true
        }
        if composition.isComposing {
            guard let trigger = URLInputMatcher.normalizedTrigger(for: text),
                  let asciiPrefix = URLInputMatcher.cleanASCIIPrefix(fromPinyinPreedit: composition.preedit) else {
                return false
            }
            pinyinTouches.removeAll(keepingCapacity: true)
            engine.clearComposition()
            applyURLBuffer(asciiPrefix + trigger, contextPrefix: "")
            return true
        }
        let before = committedTextBeforeCursor
        if let trigger = URLInputMatcher.normalizedTrigger(for: text),
           let ctx = URLInputMatcher.committedContextForTrigger(trigger, beforeCursor: before) {
            applyURLBuffer(trigger, contextPrefix: ctx)
            return true
        }
        if let char = URLInputMatcher.normalizedContinuation(for: text),
           let byte = char.utf8.first,
           (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte),
           let ctx = URLInputMatcher.committedContextForLetter(beforeCursor: before) {
            applyURLBuffer(char, contextPrefix: ctx)
            return true
        }
        return false
    }

    private func resetMultiTap() {
        multiTapEngine.reset()
        englishMultiTapEngine.reset()
        multiTapResetTimer?.invalidate()
        multiTapResetTimer = nil
    }
}

// MARK: - TopBarViewDelegate

extension ShuiShuiKeyboardRootView: TopBarViewDelegate {
    public func topBarDidDismissPredictions() {
        let wasVisible = prediction != nil
        guard wasVisible else { return }
        endSuggestionSession()
        refreshTopBar()
    }

    public func topBarDidSelectMode(_ selected: InputMode) {
        switchMode(to: selected)
    }

    public func topBarDidToggleDrawer(_ drawer: TopBarDrawerKind) {
        dismissCandidatePinPopover()
        topBarDidDismissPredictions()
        if activeDrawer == drawer {
            drawerDidClose()
            return
        }

        panelTransitionAnimator.cancelActiveTransition()
        let previousIdentity = currentPanelIdentity
        let snapshot = capturePanelSnapshotIfNeeded(from: panelView(for: previousIdentity))

        activeDrawer = drawer
        switch drawer {
        case .candidates:
            flushPendingT9DecodeIfNeeded()
            if candidateDrawer == nil {
                let view = CandidateDrawerView()
                view.delegate = self
                view.actionDelegate = self
                bodyContainer.addSubview(view)
                candidateDrawer = view
            }

        case .numbers:
            if usesQwertySymbolDrawer {
                if qwertySymbolDrawer == nil {
                    let v = QwertySymbolDrawerView()
                    v.delegate = self
                    v.actionDelegate = self
                    bodyContainer.addSubview(v)
                    qwertySymbolDrawer = v
                }
                qwertySymbolDrawer?.setPage(.numbers)
            } else if numberPadDrawer == nil {
                let v = NumberPadDrawerView()
                v.delegate = self
                v.actionDelegate = self
                bodyContainer.addSubview(v)
                numberPadDrawer = v
            }

        case .symbols:
            if usesQwertySymbolDrawer {
                if qwertySymbolDrawer == nil {
                    let v = QwertySymbolDrawerView()
                    v.delegate = self
                    v.actionDelegate = self
                    bodyContainer.addSubview(v)
                    qwertySymbolDrawer = v
                }
                qwertySymbolDrawer?.setPage(.more)
            } else if gridDrawers[drawer] == nil {
                let view = SymbolDrawerView(frame: .zero, emoji: false)
                view.delegate = self
                view.actionDelegate = self
                bodyContainer.addSubview(view)
                gridDrawers[drawer] = view
            }

        case .emoji:
            if gridDrawers[drawer] == nil {
                let view = SymbolDrawerView(frame: .zero, emoji: true)
                view.delegate = self
                view.actionDelegate = self
                bodyContainer.addSubview(view)
                gridDrawers[drawer] = view
            }

        case .clipboard, .phrases:
            if textListDrawer == nil {
                let view = TextListDrawerView()
                view.delegate = self
                view.actionDelegate = self
                bodyContainer.addSubview(view)
                textListDrawer = view
            }
            textListDrawer?.update(
                items: drawer == .phrases ? phraseStore.phrases : [],
                emptyMessage: drawer == .clipboard
                    ? "暂无本地剪贴板记录\n复制文本后点此即可一键粘贴"
                    : "暂无常用短语\n可在睡睡输入法主 App 中添加",
                isClipboard: drawer == .clipboard,
                isComposing: composition.isComposing,
                returnKeyType: currentReturnKeyType,
                isEnglish: mode == .english,
                theme: currentTheme
            )

        case .quickSettings:
            let view = quickSettingsDrawer ?? {
                let v = QuickSettingsDrawerView(preferences: preferences)
                v.delegate = self
                bodyContainer.addSubview(v)
                quickSettingsDrawer = v
                return v
            }()
            view.apply(theme: currentTheme)
        }

        syncDrawerFeedback()
        showSelectedContent(animatingFrom: previousIdentity, outgoingSnapshot: snapshot)
        if drawer == .clipboard {
            // Present saved rows before querying the system pasteboard. An
            // intervening switch must not read it on behalf of another panel.
            let fullAccess = hasFullAccessProvider()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeDrawer == .clipboard, self.window != nil else { return }
                ClipboardHub.shared.start(fullAccess: fullAccess)
                ClipboardHub.shared.captureOnDrawerOpen()
            }
        }
    }

    public func topBarDidTapDismissKeyboard() {
        dismissCandidatePinPopover()
        dismissClearUndoIfNeeded(refresh: false)
        clearPendingColdStartEvents()
        commitActiveCompositionIfNeeded()
        onDismissKeyboard?()
    }

    public func topBarDidTapUndoClear() {
        restoreClearUndo()
    }

    public func topBarDidDismissUndoClear() {
        dismissClearUndoIfNeeded()
    }

    public func topBarDidTapVerificationCode(_ code: String) {
        dismissCandidatePinPopover()
        pendingClipboardOTP = nil
        insertToProxy(code)
        refreshTopBar()
    }

    public func topBarDidDismissVerificationCode() {
        pendingClipboardOTP = nil
        refreshTopBar()
    }

    public func checkClipboardForVerificationCode() {
        guard hasFullAccessProvider() else { return }
        let pasteboard = UIPasteboard.general
        guard !pasteboard.contains(pasteboardTypes: ["com.apple.is-remote-clipboard"]) else {
            return
        }
        let changeCount = pasteboard.changeCount

        if let pending = pendingClipboardOTP, pending.changeCount == changeCount {
            if Date().timeIntervalSince(pending.detectedAt) > Self.otpExpiryInterval {
                pendingClipboardOTP = nil
                refreshTopBar()
            }
            return
        }

        let defaults = ShuiShuiAppGroup.sharedDefaults()
        if defaults.object(forKey: Self.otpLastHandledChangeCountKey) != nil,
           defaults.integer(forKey: Self.otpLastHandledChangeCountKey) == changeCount {
            return
        }

        guard !isCheckingClipboardOTP else { return }
        isCheckingClipboardOTP = true

        pasteboard.detectPatterns(for: [.number]) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingClipboardOTP = false
                guard UIPasteboard.general.changeCount == changeCount,
                      !UIPasteboard.general.contains(pasteboardTypes: ["com.apple.is-remote-clipboard"]) else { return }
                defaults.set(changeCount, forKey: Self.otpLastHandledChangeCountKey)

                guard case let .success(patterns) = result, patterns.contains(.number),
                      let text = UIPasteboard.general.string,
                      let extracted = SMSCodeExtractor.extract(from: text) else {
                    if self.pendingClipboardOTP != nil {
                        self.pendingClipboardOTP = nil
                        self.refreshTopBar()
                    }
                    return
                }

                self.pendingClipboardOTP = PendingClipboardOTP(
                    changeCount: changeCount,
                    value: extracted,
                    detectedAt: Date()
                )
                self.refreshTopBar()
            }
        }
    }

    public func topBarDidSelectCandidate(at index: Int) {
        dismissCandidatePinPopover()
        selectCandidate(at: index, viaSpace: false)
    }

    public func topBarDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect) {
        guard !candidate.isURLCandidate else { return }
        let rectInRoot = convert(sourceRect, from: topBar)
        presentCandidatePinPopover(for: candidate, sourceRect: rectInRoot)
    }

    public func topBarDidTapT9PreeditSegment(at index: Int) {
        guard mode == .t9, composition.isComposing else { return }
        t9Session.beginEditingSegment(at: index)
        refreshInput()
    }

    private func selectCandidate(at index: Int, viaSpace: Bool) {
        if let predictionItems = prediction?.items {
            guard let item = mergingCloud(with: predictionItems).first(where: { $0.index == index })
                ?? topBar.displayedCandidates.first(where: { $0.index == index }) else { return }
            let contextBeforeInsert = textProxyProvider?()?.documentContextBeforeInput
            endSuggestionSession()
            insertToProxy(item.text)
            if !item.isURLCandidate {
                let recordedTransition = recordChineseWordTransition(item.text)
                if recordedTransition != nil {
                    pendingCommitUndo = PendingCommitUndo(
                        committedText: item.text,
                        remainingCharsToDelete: item.text.count,
                        committedAt: .now,
                        t9Records: [],
                        transition: recordedTransition,
                        usedStandaloneEngine: false
                    )
                } else {
                    pendingCommitUndo = nil
                }
                preparePredictions(after: item.text, contextBeforeInsert: contextBeforeInsert)
            } else {
                pendingCommitUndo = nil
            }
            refreshTopBar()
            return
        }
        guard composition.isComposing else { return }
        let hadStaleT9Candidates = (mode == .t9 && !viaSpace && t9PendingDecodeGeneration != nil)
        if viaSpace {
            flushPendingT9DecodeIfNeeded()
        } else if mode == .t9 {
            invalidatePendingT9Decode()
        }
        if index < 0 {
            let candidates = mergingCloud(with: displayedComposition.candidates).applyingPinned(currentPinnedTexts())
            guard let item = candidates.first(where: { $0.index == index })
                ?? (activeDrawer == .candidates ? candidateDrawer?.displayedCandidates.first(where: { $0.index == index }) : nil)
                ?? topBar.displayedCandidates.first(where: { $0.index == index }) else { return }
            let contextBeforeInsert = textProxyProvider?()?.documentContextBeforeInput
            if mode == .t9, item.isT9SentencePrefix {
                // Partial commit of a synthesized T9 sentence prefix: insert prefix, consume its
                // leading digits, and keep decoding the remaining digits with updated context.
                let prefixDigits = T9PinyinSession.digits(for: item.comment ?? "")
                let wasCorrection = displayedComposition.candidates.first?.text != item.text
                if !prefixDigits.isEmpty {
                    t9PersonalFreq.recordSelection(
                        digits: prefixDigits,
                        text: item.text,
                        reading: item.comment,
                        wasCorrection: wasCorrection
                    )
                    if var buf = t9PartialPhraseBuffer {
                        buf.digits += prefixDigits
                        buf.text += item.text
                        if let r = item.comment, !r.isEmpty { buf.readings.append(r) }
                        t9PartialPhraseBuffer = buf
                    } else {
                        t9PartialPhraseBuffer = (prefixDigits, item.text, item.comment.map { [$0] } ?? [])
                    }
                }
                insertToProxy(item.text)
                recordChineseWordTransition(item.text)
                let hasRemaining = t9Session.consumeLeadingDigits(forReading: item.comment)
                if hasRemaining {
                    syncT9EngineAndRefresh(forceSync: activeDrawer == .candidates)
                } else {
                    t9PartialPhraseBuffer = nil
                    if !isStandaloneT9Active {
                        engine.clearComposition()
                    }
                    t9Session.reset()
                    composition = .empty
                    activeDrawer = nil
                    preparePredictions(after: item.text, contextBeforeInsert: contextBeforeInsert)
                    applyThemeAndRefresh()
                }
                return
            }
            let wasURL = isURLMode || item.isURLCandidate
            var learnedT9Records: [(digits: String, text: String, reading: String?, wasCorrection: Bool)] = []
            if mode == .t9, !hadStaleT9Candidates, !item.isMixedEnglish, !item.isT9TypoCorrection, !item.isT9EmojiCandidate {
                let tailDigits = t9Session.fullDigitString
                let wasCorrection = displayedComposition.candidates.first?.text != item.text
                t9PersonalFreq.recordSelection(
                    digits: tailDigits,
                    text: item.text,
                    reading: item.comment,
                    wasCorrection: wasCorrection
                )
                learnedT9Records.append((tailDigits, item.text, item.comment, wasCorrection))
                // Auto-synthesize a 2..5 char personal phrase when the user built it via partial commits.
                if let buf = t9PartialPhraseBuffer {
                    let combinedText = buf.text + item.text
                    let combinedDigits = buf.digits + tailDigits
                    if (2...5).contains(combinedText.count), (3...19).contains(combinedDigits.count) {
                        let readings = buf.readings + (item.comment.map { [$0] } ?? [])
                        let combinedReading = readings.isEmpty ? nil : readings.joined(separator: " ")
                        t9PersonalFreq.recordSelection(
                            digits: combinedDigits,
                            text: combinedText,
                            reading: combinedReading,
                            wasCorrection: true
                        )
                        learnedT9Records.append((combinedDigits, combinedText, combinedReading, true))
                    }
                    t9PartialPhraseBuffer = nil
                }
            } else {
                t9PartialPhraseBuffer = nil
            }
            if !isStandaloneT9Active {
                engine.clearComposition()
            }
            t9Session.reset()
            urlBuffer = ""
            urlContextPrefix = ""
            composition = .empty
            activeDrawer = nil
            insertToProxy(item.text)
            if !wasURL {
                let recordedTransition = recordChineseWordTransition(item.text)
                if !learnedT9Records.isEmpty || recordedTransition != nil {
                    pendingCommitUndo = PendingCommitUndo(
                        committedText: item.text,
                        remainingCharsToDelete: item.text.count,
                        committedAt: .now,
                        t9Records: learnedT9Records,
                        transition: recordedTransition,
                        usedStandaloneEngine: false
                    )
                } else {
                    pendingCommitUndo = nil
                }
                preparePredictions(after: item.text, contextBeforeInsert: contextBeforeInsert)
            } else {
                pendingCommitUndo = nil
            }
            applyThemeAndRefresh()
            return
        }
        let t9DigitsBeforeCommit = mode == .t9 ? t9Session.fullDigitString : ""
        let t9SelectedItem = mode == .t9
            ? displayedComposition.candidates.first(where: { $0.index == index })
            : nil
        let t9SelectedReading = t9SelectedItem?.comment
        let t9WasCorrection = mode == .t9 && displayedComposition.candidates.first?.index != index
        let fallbackText = (activeDrawer == .candidates
            ? candidateDrawer?.displayedCandidates.first(where: { $0.index == index })?.text
            : nil)
            ?? topBar.displayedCandidates.first(where: { $0.index == index })?.text
            ?? displayedComposition.candidates.first(where: { $0.index == index })?.text
        pinyinTouches.removeAll(keepingCapacity: true)
        let rawState = engine.selectCandidate(at: index)
        let state: CompositionState
        if !rawState.isComposing, rawState.committedText?.isEmpty != false, let fallbackText, !fallbackText.isEmpty {
            state = CompositionState(preedit: "", committedText: fallbackText, candidates: [], hasMoreCandidates: false)
        } else {
            state = rawState
        }
        if mode == .t9 {
            t9PartialPhraseBuffer = nil
            if !state.isComposing {
                t9Session.reset()
            }
        }
        applyCompositionSnapshot(state, afterSelection: true)
    }
}

// MARK: - KeyboardLayoutActionDelegate

extension ShuiShuiKeyboardRootView: KeyboardLayoutActionDelegate {
    private func prepareEmailSuffixPredictionsIfNeeded(afterInserted text: String, contextBeforeInsert: String?) {
        guard text == "@", !composition.isComposing else { return }
        let effectiveBefore: String
        if let before = textProxyProvider?()?.documentContextBeforeInput, before.hasSuffix("@") {
            effectiveBefore = before
        } else if let prior = contextBeforeInsert, !prior.isEmpty {
            effectiveBefore = prior + "@"
        } else {
            effectiveBefore = recentInsertedTail
        }
        let items = URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: effectiveBefore)
        guard !items.isEmpty else { return }
        prediction = ("@", items)
        predictionSetAt = .now
        predictionContextBeforeInsert = contextBeforeInsert
        refreshTopBar()
    }

    private func insertDirectText(_ text: String, touch: LetterTouch? = nil) {
        dismissClearUndoIfNeeded()
        pendingCommitUndo = nil
        guard let proxy = textProxyProvider?() else { return }
        let contextBeforeInsert = text == "@" ? proxy.documentContextBeforeInput : nil
        if mode == .english {
            _ = englishTyping.insert(text, into: proxy, strength: preferences.englishCorrectionStrength, touch: touch)
            recordInsertedText(text)
        } else {
            insertToProxy(text)
        }
        if text == "@" {
            prepareEmailSuffixPredictionsIfNeeded(afterInserted: text, contextBeforeInsert: contextBeforeInsert)
        }
    }

    public func layoutDidTapCharacter(_ text: String, isFlick: Bool) {
        layoutDidTapCharacter(text, isFlick: isFlick, touch: nil)
    }

    public func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?) {
        let signpost = KeyboardPerfSignpost.begin("KeystrokeDispatch")
        defer { KeyboardPerfSignpost.end("KeystrokeDispatch", signpost) }
        dismissCandidatePinPopover()
        dismissClearUndoIfNeeded()
        pendingCommitUndo = nil
        lastSpaceTapTime = 0
        resetMultiTap()

        if isFlick {
            if tryHandleURLInput(text) { return }
            let needsRefresh = composition.isComposing || prediction != nil
            if prediction != nil { endSuggestionSession() }
            commitActiveCompositionIfNeeded()
            insertDirectText(text)
            if needsRefresh { refreshInput() }
            return
        }

        // Direct output for English mode, shifted uppercase in 26-key modes, or dedicated top number row in 26-key modes
        let isDigitIn26Key = (mode != .t9) && text.count == 1 && ("0"..."9").contains(text)
        let isShifted26Key = (mode != .t9) && shiftState != .off
        if (isURLMode || (!composition.isComposing && canUseURLMode)) && (isDigitIn26Key || isShifted26Key) {
            if tryHandleURLInput(text) {
                if shiftState == .shifted {
                    shiftState = .off
                    refreshInput()
                }
                return
            }
        }
        if mode == .english || isDigitIn26Key || isShifted26Key {
            topBarDidDismissPredictions()
            commitActiveCompositionIfNeeded()
            insertDirectText(text, touch: touch)
            if shiftState == .shifted {
                shiftState = .off
                refreshInput()
            }
            return
        }

        if (isURLMode || (!composition.isComposing && canUseURLMode)) && tryHandleURLInput(text) {
            return
        }

        if mode == .t9, text.count == 1, let digit = text.first, ("2"..."9").contains(digit) {
            let t9Touch = preferences.enableT9TouchCorrection ? touch : nil
            if isWaitingForEngineWarmup {
                bufferColdStartEvent(.t9Digit(digit, t9Touch))
                return
            }
            if t9Session.appendDigit(digit, touch: t9Touch) {
                syncT9EngineAndRefresh()
            }
            return
        }

        if isWaitingForEngineWarmup {
            bufferColdStartEvent(.character(text, touch))
            return
        }

        ensureInputSchema()
        guard let scalar = text.lowercased().unicodeScalars.first?.value else { return }
        if mode == .pinyin26 && pinyinTouches.count < 49 {
            pinyinTouches.append(touch)
            (engine as? StandaloneChineseEngine)?.setPinyinTouches(pinyinTouches)
        }
        let querySignpost = KeyboardPerfSignpost.begin("EngineQuery")
        let state = engine.processASCII(scalar)
        KeyboardPerfSignpost.end("EngineQuery", querySignpost)
        applyCompositionSnapshot(state)
    }

    public func layoutDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {
        guard mode == .t9 else { return }
        resetMultiTap()
        t9Session.selectSidebarCandidate(candidate)
        syncT9EngineAndRefresh()
    }

    public func layoutDidTapMultiTapPunctuation() {
        dismissClearUndoIfNeeded(refresh: false)
        if prediction != nil { endSuggestionSession() }
        commitActiveCompositionIfNeeded()
        let proxy = textProxyProvider?()
        let engine = currentMultiTapEngine
        let preceding = engine.activeSymbol == nil ? nil : proxy?.documentContextBeforeInput?.last.map { String($0) }
        let action = engine.tap(precedingCharacter: preceding)
        for _ in 0..<action.deleteBackwardCount {
            proxy?.deleteBackward()
            if !recentInsertedTail.isEmpty { recentInsertedTail.removeLast() }
        }
        insertToProxy(action.insertText)

        multiTapResetTimer?.invalidate()
        multiTapResetTimer = Timer.scheduledTimer(withTimeInterval: engine.timeoutInterval + 0.02, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshInput()
            }
        }
        refreshInput()
    }

    public func layoutDidTapSegment() {
        let canSegment = (mode == .t9 && !t9Session.isEmpty)
            || composition.isComposing
            || (isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty)
        guard canSegment else { return }
        dismissClearUndoIfNeeded()
        topBarDidDismissPredictions()
        resetMultiTap()
        if isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty {
            bufferColdStartEvent(.segment)
            return
        }
        if mode == .t9 && !t9Session.isEmpty {
            t9Session.appendSegmentSeparator()
            syncT9EngineAndRefresh()
        } else if isURLMode {
            return
        } else if composition.isComposing {
            let state = engine.processASCII(UInt32(UnicodeScalar("'").value))
            applyCompositionSnapshot(state)
        }
    }

    public func layoutDidTapSpace() {
        dismissClearUndoIfNeeded()
        topBarDidDismissPredictions()
        resetMultiTap()
        if isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty {
            lastSpaceInsertedPlainSpace = false
            bufferColdStartEvent(.space)
            return
        }
        if composition.isComposing {
            lastSpaceInsertedPlainSpace = false
            flushPendingT9DecodeIfNeeded()
            if let first = displayedComposition.candidates.first {
                selectCandidate(at: first.index, viaSpace: true)
            } else {
                commitActiveCompositionIfNeeded()
                applyThemeAndRefresh()
            }
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        if mode == .english && preferences.doubleSpacePeriod && (now - lastSpaceTapTime) < 0.35 {
            if let before = textProxyProvider?()?.documentContextBeforeInput, before.hasSuffix(" "), !before.hasSuffix("  ") {
                lastSpaceInsertedPlainSpace = false
                textProxyProvider?()?.deleteBackward()
                if !recentInsertedTail.isEmpty { recentInsertedTail.removeLast() }
                englishTyping.reset()
                insertToProxy(". ")
                lastSpaceTapTime = 0
                return
            }
        }
        lastSpaceTapTime = now
        lastSpaceInsertedPlainSpace = true
        insertDirectText(" ")
    }

    public func layoutCanActivateSpaceTrackpad() -> Bool {
        !composition.isComposing && lastSpaceInsertedPlainSpace
    }

    public func layoutDidActivateSpaceTrackpad() {
        guard lastSpaceInsertedPlainSpace else { return }
        lastSpaceInsertedPlainSpace = false
        lastSpaceTapTime = 0
        englishTyping.reset()
        textProxyProvider?()?.deleteBackward()
    }

    public func layoutDidMoveCursor(delta: Int) {
        dismissClearUndoIfNeeded()
        pendingCommitUndo = nil
        recentInsertedTail.removeAll(keepingCapacity: true)
        lastCommittedChineseWord = nil
        lastSingleDeletedCommitted = ""
        lastSingleDeletedComposing = nil
        topBarDidDismissPredictions()
        resetMultiTap()
        englishTyping.reset()
        lastSpaceTapTime = 0
        textProxyProvider?()?.adjustTextPosition(byCharacterOffset: delta)
    }

    public func layoutIsDeletingCommittedText() -> Bool {
        !((isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty)
            || (mode == .t9 && !t9Session.isEmpty)
            || isURLMode
            || composition.isComposing)
    }

    public func layoutDidDeleteCommittedRepeat() {
        guard layoutIsDeletingCommittedText() else {
            layoutDidDeleteSingle()
            return
        }
        lastSpaceTapTime = 0
        lastCommittedChineseWord = nil
        lastSingleDeletedCommitted = ""
        lastSingleDeletedComposing = nil
        lastDeleteWasComposing = false
        if mode == .english, let proxy = textProxyProvider?() {
            if !recentInsertedTail.isEmpty { recentInsertedTail.removeLast() }
            englishTyping.backspace(in: proxy)
        } else {
            if !recentInsertedTail.isEmpty { recentInsertedTail.removeLast() }
            textProxyProvider?()?.deleteBackward()
            consumePendingCommitUndo(deletedChars: 1)
        }
    }

    public func layoutDidDeleteSingle() {
        dismissCandidatePinPopover()
        dismissClearUndoIfNeeded()
        topBarDidDismissPredictions()
        lastSpaceTapTime = 0
        lastCommittedChineseWord = nil
        resetMultiTap()
        lastSingleDeletedCommitted = ""
        lastSingleDeletedComposing = nil
        if isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty {
            lastDeleteWasComposing = true
            bufferColdStartEvent(.backspace)
            return
        }
        if mode == .t9 && !t9Session.isEmpty {
            lastDeleteWasComposing = true
            let raw = t9Session.rimeQueryString()
            if !raw.isEmpty { lastSingleDeletedComposing = (.t9, raw) }
            t9Session.backspace()
            syncT9EngineAndRefresh()
        } else if isURLMode {
            lastDeleteWasComposing = true
            lastSingleDeletedComposing = (mode, urlBuffer)
            var next = urlBuffer
            next.removeLast()
            if next.isEmpty {
                applyURLBuffer("")
            } else if urlContextPrefix.isEmpty, URLInputMatcher.shouldReturnToPinyin(buffer: next) {
                urlBuffer = ""
                ensureInputSchema()
                let state = engine.replaceComposition(with: next)
                applyCompositionSnapshot(state)
            } else {
                applyURLBuffer(next)
            }
        } else if composition.isComposing {
            lastDeleteWasComposing = true
            let raw = composition.preedit.replacingOccurrences(of: " ", with: "")
            if !raw.isEmpty { lastSingleDeletedComposing = (mode, raw) }
            if mode == .pinyin26 { _ = pinyinTouches.popLast() }
            let state = engine.processBackspace()
            applyCompositionSnapshot(state)
        } else if mode == .english, let proxy = textProxyProvider?() {
            lastDeleteWasComposing = false
            if !recentInsertedTail.isEmpty {
                lastSingleDeletedCommitted = String(recentInsertedTail.removeLast())
            }
            englishTyping.backspace(in: proxy)
        } else {
            lastDeleteWasComposing = false
            if !recentInsertedTail.isEmpty {
                lastSingleDeletedCommitted = String(recentInsertedTail.removeLast())
            } else {
                lastSingleDeletedCommitted = textProxyProvider?()?.documentContextBeforeInput?.last.map(String.init) ?? ""
            }
            textProxyProvider?()?.deleteBackward()
            consumePendingCommitUndo(deletedChars: 1)
        }
    }

    public func layoutDidDeleteClearAll() {
        topBarDidDismissPredictions()
        englishTyping.reset()
        lastSpaceTapTime = 0
        resetMultiTap()
        let wasComposingOnPress = lastDeleteWasComposing
        let deletedComposing = lastSingleDeletedComposing
        let deletedCommitted = lastSingleDeletedCommitted
        lastDeleteWasComposing = false
        lastSingleDeletedComposing = nil
        lastSingleDeletedCommitted = ""
        if !pendingColdStartEvents.isEmpty {
            clearPendingColdStartEvents()
            composition = .empty
            if activeDrawer == .candidates {
                activeDrawer = nil
                showSelectedContent()
            } else {
                refreshInput()
            }
            return
        }
        if composition.isComposing || !t9Session.isEmpty || isURLMode {
            invalidatePendingT9Decode()
            let fallbackRaw: String = isURLMode
                ? urlBuffer
                : ((mode == .t9 && !t9Session.isEmpty)
                    ? t9Session.rimeQueryString()
                    : composition.preedit.replacingOccurrences(of: " ", with: ""))
            let savedMode = deletedComposing?.mode ?? mode
            let savedRaw = deletedComposing?.text ?? fallbackRaw
            t9Session.reset()
            t9PartialPhraseBuffer = nil
            engine.clearComposition()
            urlBuffer = ""
            urlContextPrefix = ""
            composition = .empty
            if activeDrawer == .candidates {
                activeDrawer = nil
            }
            clearUndoSnapshot = savedRaw.isEmpty ? nil : .composing(mode: savedMode, text: savedRaw)
            applyThemeAndRefresh()
        } else if wasComposingOnPress {
            if activeDrawer == .candidates {
                activeDrawer = nil
                showSelectedContent()
            }
            if let deletedComposing, !deletedComposing.text.isEmpty {
                clearUndoSnapshot = .composing(mode: deletedComposing.mode, text: deletedComposing.text)
                refreshTopBar()
            }
        } else if let proxy = textProxyProvider?() {
            recentInsertedTail.removeAll(keepingCapacity: true)
            let cleared = clearInputBeforeCursor(in: proxy)
            let fullCleared = cleared + deletedCommitted
            if !fullCleared.isEmpty {
                consumePendingCommitUndo(deletedChars: fullCleared.count)
            }
            clearUndoSnapshot = fullCleared.isEmpty ? nil : .committedText(fullCleared)
            if clearUndoSnapshot != nil {
                refreshTopBar()
            }
        }
    }

    public func layoutDidUndoDeleteClear() {
        restoreClearUndo()
    }

    private func clearInputBeforeCursor(in proxy: UITextDocumentProxy) -> String {
        var remainingPasses = 32
        var remainingDeletes = 500
        var previousContext: String?
        var clearedChunks: [String] = []
        while remainingPasses > 0 && remainingDeletes > 0 {
            guard let before = proxy.documentContextBeforeInput, !before.isEmpty else { break }
            if before == previousContext { break }
            previousContext = before
            let count = min(before.count, remainingDeletes)
            clearedChunks.append(String(before.suffix(count)))
            for _ in 0..<count {
                proxy.deleteBackward()
            }
            remainingDeletes -= count
            remainingPasses -= 1
        }
        return clearedChunks.reversed().joined()
    }

    public func layoutDidTapReturn() {
        dismissClearUndoIfNeeded()
        lastSpaceTapTime = 0
        topBarDidDismissPredictions()
        resetMultiTap()
        if isWaitingForEngineWarmup && !pendingColdStartEvents.isEmpty {
            bufferColdStartEvent(.returnKey)
            return
        }
        if composition.isComposing || isURLMode {
            invalidatePendingT9Decode()
            let raw = isURLMode ? urlBuffer : composition.preedit.replacingOccurrences(of: " ", with: "")
            t9Session.reset()
            t9PartialPhraseBuffer = nil
            engine.clearComposition()
            urlBuffer = ""
            urlContextPrefix = ""
            composition = .empty
            if !raw.isEmpty {
                insertToProxy(raw)
            }
            applyThemeAndRefresh()
        } else {
            insertDirectText("\n")
        }
    }

    public func layoutDidTapOpenDrawer(_ drawer: TopBarDrawerKind) {
        topBarDidToggleDrawer(drawer)
    }

    public func layoutDidRequestMode(_ mode: InputMode) {
        // The 中/英 shortcut can still return to Chinese when full pinyin is disabled.
        if mode == .pinyin26, !enabledModes.contains(mode),
           let chinese = enabledModes.first(where: { $0 != .english }) {
            switchMode(to: chinese)
        } else {
            switchMode(to: mode)
        }
    }

    public func layoutDidToggleLanguage() {
        if mode == .english {
            if enabledModes.contains(lastChineseMode), lastChineseMode != .english {
                switchMode(to: lastChineseMode)
            } else if let chinese = enabledModes.first(where: { $0 != .english }) {
                switchMode(to: chinese)
            }
        } else {
            lastChineseMode = mode
            switchMode(to: .english)
        }
    }

    public func layoutDidToggleShift() {
        topBarDidDismissPredictions()
        switch shiftState {
        case .off: shiftState = .shifted
        case .shifted: shiftState = .capsLock
        case .capsLock: shiftState = .off
        }
        refreshInput()
    }

    public func layoutPopupHostView() -> UIView {
        self
    }
}

// MARK: - KeyboardDrawerDelegate

extension ShuiShuiKeyboardRootView: KeyboardDrawerDelegate {
    public func drawerDidInsertText(_ text: String) {
        topBarDidDismissPredictions()
        lastSpaceTapTime = 0
        if tryHandleURLInput(text) { return }
        let hadComposition = composition.isComposing
        commitActiveCompositionIfNeeded()
        insertDirectText(text)
        if hadComposition { refreshInput() }
    }

    public func drawerDidDeleteSingle() { layoutDidDeleteSingle() }
    public func drawerDidTapSpace() { layoutDidTapSpace() }
    public func drawerDidTapReturn() { layoutDidTapReturn() }

    public func drawerDidSelectCandidate(at index: Int) {
        topBarDidSelectCandidate(at: index)
    }

    public func drawerDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect) {
        guard let candidateDrawer else { return }
        let rectInRoot = convert(sourceRect, from: candidateDrawer)
        presentCandidatePinPopover(for: candidate, sourceRect: rectInRoot)
    }

    public func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {
        layoutDidSelectT9Syllable(candidate)
    }

    public func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate] {
        if isStandaloneT9Active {
            return t9Session.fetchStandaloneCandidates(
                offset: currentCount,
                limit: 30,
                precedingContext: precedingChineseContext,
                enableEmoji: preferences.enableEmojiCandidates,
                traditionalChinese: preferences.traditionalChinese,
                personalFrequency: t9PersonalFreq,
                personalPredictions: personalPredictions,
                decodingProfile: preferences.decodingProfile
            )
        }
        return engine.fetchCandidates(offset: currentCount, limit: 30)
    }

    public func drawerDidClearClipboard() {
        ClipboardHub.shared.clear()
    }

    public func drawerDidClose() {
        guard activeDrawer != nil else { return }
        panelTransitionAnimator.cancelActiveTransition()
        let previousIdentity = currentPanelIdentity
        let snapshot = capturePanelSnapshotIfNeeded(from: panelView(for: previousIdentity))
        activeDrawer = nil
        showSelectedContent(animatingFrom: previousIdentity, outgoingSnapshot: snapshot)
    }

    public func drawerDidUpdatePreferences() {
        enabledModes = preferences.enabledModes
        let saved = preferences.currentMode
        let targetMode = enabledModes.contains(saved) ? saved : (enabledModes.first ?? .t9)
        if mode != targetMode {
            if composition.isComposing {
                engine.clearComposition()
                composition = .empty
                t9Session.reset()
            }
            englishTyping.reset()
            mode = targetMode
            activateEngineIfNeeded()
        }
        if !isStandaloneT9Active, engine.isReady {
            engine.setOption("emoji", value: preferences.enableEmojiCandidates)
            engine.setOption("traditionalization", value: preferences.traditionalChinese)
        }
        applyThemeAndRefresh()
        onPreferredHeightChanged?()
    }

    public func drawerDidRequestOpenAppSettings() {
        onOpenAppSettings?()
    }
}

extension UITextDocumentProxy {
    /// UIKit declares `documentIdentifier` nonnull, but `_UITextDocumentProxy` can return `nil`
    /// at runtime (for example when a screenshot triggers `textDidChange(_:)`), which traps in
    /// `UUID._unconditionallyBridgeFromObjectiveC` if bridged directly as non-optional `UUID`.
    var safeDocumentIdentifier: UUID? {
        let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard responds(to: selector),
              let result = perform(selector) else {
            return nil
        }
        return result.takeUnretainedValue() as? UUID
    }
}
