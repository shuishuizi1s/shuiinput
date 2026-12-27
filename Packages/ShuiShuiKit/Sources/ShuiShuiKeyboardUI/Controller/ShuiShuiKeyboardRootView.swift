import UIKit
import ShuiShuiLogic
import ShuiShuiCloudSuggestions
import ShuiShuiRimeEngine

/// Root pure-UIKit keyboard view embedded directly inside UIInputViewController.
@MainActor
public final class ShuiShuiKeyboardRootView: UIView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
    public var onDismissKeyboard: (() -> Void)?
    public var onPreferredHeightChanged: (() -> Void)?
    public var hasFullAccessProvider: () -> Bool = { false }
    public var textProxyProvider: (() -> UITextDocumentProxy?)?

    private let engine: InputEngineProtocol
    private let preferences: PreferencesStore
    private let phraseStore: PhraseClipboardStore
    private let multiTapEngine = MultiTapPunctuationEngine()
    private let englishMultiTapEngine = MultiTapPunctuationEngine(sequence: [",", ".", "?", "!"])
    private var currentMultiTapEngine: MultiTapPunctuationEngine {
        mode == .english ? englishMultiTapEngine : multiTapEngine
    }
    private var englishTyping = EnglishTyping()
    private var pinyinTouches: [LetterTouch?] = []
    private var activeSchema: String? {
        mode == .pinyin26 ? preferences.pinyinCorrectionStrength.pinyinSchema : mode.rimeSchemaID
    }
    private let t9Session = T9PinyinSession()
    private let engineWarmupQueue = DispatchQueue(label: "com.shuishui.keyboard.rime.warmup", qos: .userInitiated)
    private var isWarmingUpEngine: Bool = false
    private var pendingWarmupSchemaID: String?

    private let topBar = TopBarView()
    private let bodyContainer = UIView()
    private let t9View = T9KeyboardView()
    private let qwertyView = QwertyKeyboardView()

    // Lazy drawers (allocated on demand & discarded on memory warning)
    private var candidateDrawer: CandidateDrawerView?
    private var numberPadDrawer: NumberPadDrawerView?
    private var gridDrawers: [TopBarDrawerKind: SymbolDrawerView] = [:]
    private var textListDrawer: TextListDrawerView?
    private var quickSettingsDrawer: QuickSettingsDrawerView?

    private var enabledModes: [InputMode]
    private var mode: InputMode
    private var shiftState: EnglishShiftState = .off
    private let cloud = CloudSuggestionSession()
    let languageModel = DeviceLanguageModel()
    private(set) var rankingTask: Task<Void, Never>?
    private var aiSuspended = false
    private var rankedComposition: (context: String, state: CompositionState)?
    private var displayedComposition: CompositionState { rankedComposition?.state ?? composition }
    // Predictions stay separate from the Rime composition so space and return behave normally.
    private var prediction: (word: String, items: [Candidate])?
    private(set) var pendingPrediction: Task<Void, Never>?
    private var documentID: UUID?
    private(set) var composition: CompositionState = .empty {
        didSet {
            if !composition.isComposing { pinyinTouches.removeAll(keepingCapacity: true) }
            endSuggestionSession()
        }
    }
    private var activeDrawer: TopBarDrawerKind?
    private var isKeyboardDrawerActive: Bool {
        activeDrawer == .numbers || activeDrawer == .symbols || activeDrawer == .emoji
    }
    private var lastSpaceTapTime: TimeInterval = 0
    private var multiTapResetTimer: Timer?
    private var currentTheme: KeyboardThemeTokens = .light

    public init(
        engine: InputEngineProtocol = RimeEngineAdapter(),
        preferences: PreferencesStore = PreferencesStore(),
        phraseStore: PhraseClipboardStore = PhraseClipboardStore()
    ) {
        self.engine = engine
        self.preferences = preferences
        self.phraseStore = phraseStore
        let initialMode = preferences.currentMode
        let enabled = preferences.enabledModes
        self.enabledModes = enabled
        self.mode = enabled.contains(initialMode) ? initialMode : (enabled.first ?? .t9)
        super.init(frame: .zero)
        setupHierarchy()
        applyThemeAndRefresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupHierarchy() {
        topBar.delegate = self
        addSubview(topBar)
        addSubview(bodyContainer)

        t9View.actionDelegate = self
        qwertyView.actionDelegate = self
        bodyContainer.addSubview(t9View)
        bodyContainer.addSubview(qwertyView)
    }

    public func activateEngineIfNeeded() {
        guard let schemaID = activeSchema else { return }
        if mode == .t9 {
            DispatchQueue.global(qos: .userInitiated).async { T9PinyinSession.prepareSentenceDecoder() }
        }
        if engine.isReady, engine.activeSchemaID == schemaID {
            return
        }
        pendingWarmupSchemaID = schemaID
        guard !isWarmingUpEngine else { return }
        drainPendingEngineWarmup()
    }

    private func drainPendingEngineWarmup() {
        guard let schemaID = pendingWarmupSchemaID else {
            isWarmingUpEngine = false
            return
        }
        pendingWarmupSchemaID = nil
        isWarmingUpEngine = true
        let engine = self.engine
        engineWarmupQueue.async { [weak self] in
            if !engine.isReady || engine.activeSchemaID != schemaID {
                _ = engine.selectSchema(schemaID)
            }
            Task { @MainActor [weak self] in
                self?.drainPendingEngineWarmup()
            }
        }
    }

    public func suspendLanguageModel() {
        aiSuspended = true
        endSuggestionSession()
        Task { [languageModel] in await languageModel.unload() }
    }

    public func handleMemoryWarning() {
        suspendLanguageModel()
        englishTyping = EnglishTyping()
        activeDrawer = nil
        clearTransientDrawers()
        t9Session.reset()
        composition = .empty
        engine.handleMemoryWarning()
        applyThemeAndRefresh()
    }

    public func syncPreferencesAndTheme() {
        aiSuspended = false
        endSuggestionSession()
        documentDidChange()
        englishTyping.reset()
        let saved = preferences.currentMode
        enabledModes = preferences.enabledModes
        mode = enabledModes.contains(saved) ? saved : (enabledModes.first ?? .t9)
        if composition.isComposing, engine.activeSchemaID != activeSchema {
            engine.clearComposition()
            composition = .empty
            t9Session.reset()
            activeDrawer = nil
        }
        applyThemeAndRefresh()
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
            if touchView.keyID(at: local) != nil {
                return touchView
            }
            if touchView === t9View, let sidebarHit = t9View.sidebarEdgeHitTest(local, with: event) {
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
            if activeDrawer == .numbers, let numberPadDrawer, !numberPadDrawer.isHidden {
                return numberPadDrawer
            }
            return nil
        }
        if !t9View.isHidden { return t9View }
        if !qwertyView.isHidden { return qwertyView }
        return nil
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let isSeamless = currentTheme.isSeamlessGrid
        let padX: CGFloat = isSeamless ? 0 : 6
        let topBarH: CGFloat = isSeamless ? 44 : 42
        let topPad: CGFloat = isSeamless ? 0 : 4
        let bodyGap: CGFloat = isSeamless ? 0 : 4
        let bottomPad: CGFloat = isSeamless ? safeAreaInsets.bottom : max(4, safeAreaInsets.bottom)

        topBar.frame = CGRect(x: padX, y: topPad, width: bounds.width - padX * 2, height: topBarH)
        let bodyY = topBar.frame.maxY + bodyGap
        let bodyH = max(0, bounds.height - bodyY - bottomPad)
        bodyContainer.frame = CGRect(x: padX, y: bodyY, width: bounds.width - padX * 2, height: bodyH)

        let bodyBounds = bodyContainer.bounds
        t9View.frame = bodyBounds
        qwertyView.frame = bodyBounds
        candidateDrawer?.frame = bodyBounds
        numberPadDrawer?.frame = bodyBounds
        for drawer in gridDrawers.values { drawer.frame = bodyBounds }
        textListDrawer?.frame = bodyBounds
        quickSettingsDrawer?.frame = bodyBounds
    }

    private func applyThemeAndRefresh(animateKeyboardSwitch: Bool = false) {
        let wasSeamless = currentTheme.isSeamlessGrid
        currentTheme = KeyboardThemeResolver.tokens(for: traitCollection, style: preferences.visualStyle)
        // Always keep root transparent so it inherits the native iOS keyboard backdrop seamlessly
        // (matching the top rounded cap and bottom globe/mic bar in both light and dark modes).
        backgroundColor = .clear
        if wasSeamless != currentTheme.isSeamlessGrid {
            setNeedsLayout()
        }

        let flick = preferences.enableFlickPunctuation
        let trackpad = preferences.enableSpaceTrackpad
        let haptics = preferences.enableHaptics
        let sound = preferences.enableKeySound
        let fullAccess = hasFullAccessProvider()

        for view in [t9View, qwertyView] {
            view.flickEnabled = flick
            view.trackpadEnabled = trackpad
            view.hapticsEnabled = haptics
            view.soundEnabled = sound
            view.hasFullAccess = fullAccess
        }
        if let candidateDrawer {
            candidateDrawer.hapticsEnabled = haptics
            candidateDrawer.soundEnabled = sound
            candidateDrawer.hasFullAccess = fullAccess
        }
        if let numberPadDrawer {
            numberPadDrawer.flickEnabled = flick
            numberPadDrawer.trackpadEnabled = trackpad
            numberPadDrawer.hapticsEnabled = haptics
            numberPadDrawer.soundEnabled = sound
            numberPadDrawer.hasFullAccess = fullAccess
        }
        for grid in gridDrawers.values {
            grid.syncTouchSettings(haptics: haptics, sound: sound, trackpad: trackpad, hasFullAccess: fullAccess)
        }
        if let textListDrawer {
            textListDrawer.syncTouchSettings(haptics: haptics, sound: sound, trackpad: trackpad, hasFullAccess: fullAccess)
        }
        if let quickSettingsDrawer {
            quickSettingsDrawer.hasFullAccess = fullAccess
        }

        refreshInput()
        updateVisibleContent()
        if animateKeyboardSwitch {
            animateBodyTransition()
        }
    }

    // Typing changes the current layout and candidate strip, not the keyboard settings.
    private func refreshInput() {
        if let activeDrawer {
            switch activeDrawer {
            case .candidates:
                let expanded = engine.fetchCandidates(offset: 0, limit: 40)
                let items = cloud.merging(with: displayedComposition.expandedCandidates(expanded))
                let sidebar = (mode == .t9 && composition.isComposing) ? t9Session.sidebarCandidates() : []
                candidateDrawer?.update(candidates: items, pinyinCandidates: sidebar, theme: currentTheme)
            case .numbers:
                numberPadDrawer?.apply(theme: currentTheme, isComposing: composition.isComposing)
            case .symbols, .emoji:
                gridDrawers[activeDrawer]?.apply(theme: currentTheme, isComposing: composition.isComposing)
            case .clipboard, .phrases:
                textListDrawer?.apply(theme: currentTheme, isComposing: composition.isComposing)
            default: break
            }
        } else if mode == .t9 {
            t9View.updateState(
                activePunctuation: multiTapEngine.activeSymbol,
                isComposing: composition.isComposing,
                pinyinCandidates: composition.isComposing ? t9Session.sidebarCandidates() : [],
                theme: currentTheme
            )
        } else {
            qwertyView.updateState(
                mode: mode,
                shiftState: shiftState,
                isComposing: composition.isComposing,
                activePunctuation: currentMultiTapEngine.activeSymbol,
                theme: currentTheme
            )
        }
        refreshTopBar()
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

    private func refreshTopBar() {
        topBar.update(mode: mode, enabledModes: enabledModes, composition: displayedComposition,
                      items: cloud.merging(with: prediction?.items ?? displayedComposition.candidates),
                      predicting: prediction != nil,
                      activeDrawer: activeDrawer, theme: currentTheme)
    }

    private var canRefreshSuggestions: Bool {
        topBar.acceptsSuggestions && (activeDrawer == nil ||
            (activeDrawer == .candidates && candidateDrawer?.acceptsSuggestions == true))
    }

    private func acceptCloudResults() {
        // Do not move the candidates under a finger or reset a scrolled list.
        guard canRefreshSuggestions else {
            cloud.reset()
            return
        }
        if activeDrawer == .candidates { applyThemeAndRefresh() }
        else { refreshTopBar() }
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

    private func schedulePredictionsAfterSpace(_ word: String) {
        guard preferences.predictionMode != .off, !word.isEmpty, allowsSuggestions,
              let id = documentID else { return }
        // Leave the first keystroke of the next word free of prediction work.
        // A new composition or a change of document cancels this task.
        pendingPrediction = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            pendingPrediction = nil
            guard !qwertyView.hasTypingTouch, !composition.isComposing, activeDrawer == nil,
                  allowsSuggestions, let proxy = textProxyProvider?(), proxy.safeDocumentIdentifier == id,
                  proxy.selectedText?.isEmpty != false,
                  proxy.documentContextBeforeInput?.hasSuffix(word) != false else { return }
            preparePredictions(after: word)
            if prediction != nil { refreshTopBar() }
        }
    }

    private func preparePredictions(after word: String) {
        // A following tap has already started the next word during a rolling space press.
        guard !t9View.hasTypingTouch, !qwertyView.hasTypingTouch,
              !composition.isComposing, !word.isEmpty, preferences.predictionMode != .off,
              allowsSuggestions, activeDrawer == nil, word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return }
        let items = WordPrediction.local(after: word).enumerated().map {
            Candidate(index: -200 - $0.offset, text: $0.element)
        }
        prediction = (word, items)
        switch preferences.predictionMode {
        case .online:
            cloud.predict(after: word, local: items, allowed: cloudPermission(prediction: true)) { [weak self] in
                self?.acceptCloudResults()
            }
        case .onDevice:
            scheduleRanking(items, context: String(word.suffix(2)), purpose: .prediction)
        case .local, .off: break
        }
    }

    private var precedingCharacters: String {
        guard let proxy = textProxyProvider?(), proxy.selectedText?.isEmpty != false,
              let before = proxy.documentContextBeforeInput else { return "" }
        let tail = before.unicodeScalars.suffix(2)
        guard tail.last?.properties.isIdeographic == true else { return "" }
        return String(tail)
    }

    private func scheduleRanking(_ items: [Candidate], context: String, purpose: DeviceLanguageModel.Purpose) {
        guard !aiSuspended, !context.isEmpty, let id = documentID else { return }
        rankingTask?.cancel()
        rankingTask = Task { [weak self, languageModel] in
            // Avoid starting work for intermediate keys during overlapping taps.
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let result = await languageModel.rank(items, context: context, for: purpose)
            guard !Task.isCancelled, let self, result != items, !aiSuspended,
                  textProxyProvider?()?.safeDocumentIdentifier == id, allowsSuggestions, canRefreshSuggestions,
                  !t9View.hasTypingTouch, !qwertyView.hasTypingTouch else { return }
            switch purpose {
            case .input:
                guard preferences.candidateMode == .onDevice, precedingCharacters == context,
                      composition.candidates == items else { return }
                let reading = mode == .t9 ? t9Session.displayPreedit(candidateReading: result.first?.comment) : ""
                let state = CompositionState(preedit: reading.isEmpty ? composition.preedit : reading,
                                             candidates: result, hasMoreCandidates: composition.hasMoreCandidates)
                rankedComposition = (context, state)
            case .prediction:
                guard preferences.predictionMode == .onDevice, prediction?.items == items else { return }
                prediction?.items = result
            }
            if activeDrawer == .candidates { refreshInput() }
            else { refreshTopBar() }
        }
    }

    public func endSuggestionSession() {
        pendingPrediction?.cancel()
        pendingPrediction = nil
        rankingTask?.cancel()
        rankingTask = nil
        rankedComposition = nil
        cloud.reset()
        prediction = nil
    }

    public func documentDidChange() {
        guard let id = textProxyProvider?()?.safeDocumentIdentifier else {
            return
        }
        if documentID != id {
            documentID = id
            endSuggestionSession()
            if composition.isComposing {
                engine.clearComposition()
                t9Session.reset()
                composition = .empty
                activeDrawer = nil
                applyThemeAndRefresh()
            } else {
                refreshTopBar()
            }
        } else if let rankedComposition,
                  !allowsSuggestions || precedingCharacters != rankedComposition.context {
            endSuggestionSession()
            refreshInput()
        } else if let prediction {
            // Some hosts echo our own insert. Only use context locally to detect a moved caret.
            let proxy = textProxyProvider?()
            if proxy?.selectedText?.isEmpty == false || proxy?.documentContextBeforeInput?.hasSuffix(prediction.word) == false {
                topBarDidDismissPredictions()
            }
        }
    }

    private func updateVisibleContent() {
        t9View.isHidden = (activeDrawer != nil) || (mode != .t9)
        qwertyView.isHidden = (activeDrawer != nil) || (mode == .t9)

        candidateDrawer?.isHidden = (activeDrawer != .candidates)
        numberPadDrawer?.isHidden = (activeDrawer != .numbers)
        for (kind, drawer) in gridDrawers { drawer.isHidden = activeDrawer != kind }
        textListDrawer?.isHidden = (activeDrawer != .clipboard && activeDrawer != .phrases)
        quickSettingsDrawer?.isHidden = (activeDrawer != .quickSettings)
    }

    private func animateBodyTransition() {
        guard window != nil, UIView.areAnimationsEnabled else { return }

        // Fade the container so modes that share the QWERTY view also crossfade.
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        bodyContainer.layer.add(fade, forKey: kCATransition)

        // Move only the incoming keys, keeping their layout and touch targets fixed.
        guard !UIAccessibility.isReduceMotionEnabled,
              let incoming = bodyContainer.subviews.first(where: { !$0.isHidden }) else { return }
        let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
        lift.values = [4, -0.8, 0]
        lift.keyTimes = [0, 0.65, 1]
        lift.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        lift.duration = 0.2
        incoming.layer.add(lift, forKey: "keyboardLift")
    }

    private func clearTransientDrawers() {
        candidateDrawer?.removeFromSuperview(); candidateDrawer = nil
        numberPadDrawer?.removeFromSuperview(); numberPadDrawer = nil
        for drawer in gridDrawers.values { drawer.removeFromSuperview() }
        gridDrawers.removeAll()
        textListDrawer?.removeFromSuperview(); textListDrawer = nil
        quickSettingsDrawer?.removeFromSuperview(); quickSettingsDrawer = nil
    }

    private func switchMode(to newMode: InputMode) {
        guard newMode != mode, preferences.isModeEnabled(newMode) else { return }
        endSuggestionSession()
        englishTyping.reset()
        lastSpaceTapTime = 0
        commitActiveCompositionIfNeeded()
        resetMultiTap()
        t9Session.reset()
        mode = newMode
        if mode == .english {
            Task { [languageModel] in await languageModel.unload() }
        }
        preferences.currentMode = newMode
        activeDrawer = nil
        shiftState = .off
        applyThemeAndRefresh(animateKeyboardSwitch: true)
        onPreferredHeightChanged?()
        activateEngineIfNeeded()
    }

    private func commitActiveCompositionIfNeeded() {
        guard composition.isComposing else { return }
        if let first = displayedComposition.candidates.first, first.isT9Sentence {
            textProxyProvider?()?.insertText(first.text)
        } else if let first = displayedComposition.candidates.first, first.index > 0 {
            let selection = engine.selectCandidate(at: first.index)
            if let text = selection.committedText { textProxyProvider?()?.insertText(text) }
            if selection.isComposing, let rest = engine.commitComposition() { textProxyProvider?()?.insertText(rest) }
        } else if let committed = engine.commitComposition(), !committed.isEmpty {
            textProxyProvider?()?.insertText(committed)
        } else if let first = composition.candidates.first {
            let state = engine.selectCandidate(at: first.index)
            if let text = state.committedText, !text.isEmpty {
                textProxyProvider?()?.insertText(text)
            }
        }
        engine.clearComposition()
        t9Session.reset()
        composition = .empty
    }

    private func syncT9EngineAndRefresh() {
        guard mode == .t9 else { return }
        if t9Session.isEmpty {
            engine.clearComposition()
            composition = .empty
            if activeDrawer == .candidates {
                activeDrawer = nil
            }
            applyThemeAndRefresh()
            return
        }
        if let schemaID = activeSchema, engine.activeSchemaID != schemaID {
            _ = engine.selectSchema(schemaID)
        }
        let query = t9Session.rimeQueryString()
        let raw = engine.replaceComposition(with: query)
        let candidates = raw.committedText == nil ? t9Session.rankedCandidates(raw.candidates) : raw.candidates
        let displayPreedit = t9Session.displayPreedit(candidateReading: candidates.first?.comment)
        let mapped = CompositionState(
            preedit: displayPreedit.isEmpty ? raw.preedit : displayPreedit,
            committedText: raw.committedText,
            candidates: candidates,
            hasMoreCandidates: raw.hasMoreCandidates
        )
        applyCompositionSnapshot(mapped)
    }

    private func applyCompositionSnapshot(_ state: CompositionState, afterSelection: Bool = false) {
        if let committed = state.committedText, !committed.isEmpty {
            textProxyProvider?()?.insertText(committed)
        }
        composition = mode == .pinyin26
            ? state.correctingPinyin(strength: preferences.pinyinCorrectionStrength, touches: pinyinTouches)
            : state
        if composition.isComposing {
            switch preferences.candidateMode {
            case .online:
                cloud.update(mode: mode, composition: composition, allowed: cloudPermission(prediction: false)) { [weak self] in
                    self?.acceptCloudResults()
                }
            case .onDevice:
                // Keep a promoted spelling correction and partially selected text intact.
                if composition.candidates.count > 1, composition.candidates.first?.index == 0,
                   !composition.preedit.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
                   allowsSuggestions, !aiSuspended {
                    scheduleRanking(composition.candidates, context: precedingCharacters, purpose: .input)
                }
            case .local: break
            }
        }
        if !composition.isComposing && activeDrawer == .candidates {
            activeDrawer = nil
            updateVisibleContent()
        }
        if afterSelection, let committed = state.committedText {
            preparePredictions(after: committed)
        }
        refreshInput()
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
        guard wasVisible || pendingPrediction != nil else { return }
        endSuggestionSession()
        if wasVisible { refreshTopBar() }
    }

    public func topBarDidSelectMode(_ selected: InputMode) {
        switchMode(to: selected)
    }

    public func topBarDidToggleDrawer(_ drawer: TopBarDrawerKind) {
        topBarDidDismissPredictions()
        if activeDrawer == drawer {
            drawerDidClose()
            return
        }

        activeDrawer = drawer
        switch drawer {
        case .candidates:
            if candidateDrawer == nil {
                let view = CandidateDrawerView()
                view.delegate = self
                bodyContainer.addSubview(view)
                candidateDrawer = view
            }

        case .numbers:
            if numberPadDrawer == nil {
                let v = NumberPadDrawerView()
                v.delegate = self
                v.actionDelegate = self
                bodyContainer.addSubview(v)
                numberPadDrawer = v
            }

        case .symbols, .emoji:
            if gridDrawers[drawer] == nil {
                let view = SymbolDrawerView(frame: .zero, emoji: drawer == .emoji)
                view.delegate = self
                view.actionDelegate = self
                bodyContainer.addSubview(view)
                gridDrawers[drawer] = view
            }

        case .clipboard:
            let history = ClipboardHub.shared
            history.captureOnDrawerOpen()
            let view = textListDrawer ?? {
                let v = TextListDrawerView()
                v.delegate = self
                v.actionDelegate = self
                bodyContainer.addSubview(v)
                textListDrawer = v
                return v
            }()
            view.update(
                items: history.items.map(\.label),
                emptyMessage: "暂无本地剪贴板记录\n复制文本后点此即可一键粘贴",
                isClipboard: true,
                isComposing: composition.isComposing,
                theme: currentTheme
            )

        case .phrases:
            let view = textListDrawer ?? {
                let v = TextListDrawerView()
                v.delegate = self
                v.actionDelegate = self
                bodyContainer.addSubview(v)
                textListDrawer = v
                return v
            }()
            view.update(
                items: phraseStore.phrases,
                emptyMessage: "暂无常用短语\n可在睡睡输入法主 App 中添加",
                isClipboard: false,
                isComposing: composition.isComposing,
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

        setNeedsLayout()
        applyThemeAndRefresh(animateKeyboardSwitch: isKeyboardDrawerActive)
    }

    public func topBarDidTapDismissKeyboard() {
        commitActiveCompositionIfNeeded()
        onDismissKeyboard?()
    }

    public func topBarDidSelectCandidate(at index: Int) {
        selectCandidate(at: index, viaSpace: false)
    }

    private func selectCandidate(at index: Int, viaSpace: Bool) {
        if let predictionItems = prediction?.items {
            guard let item = cloud.merging(with: predictionItems).first(where: { $0.index == index }) else { return }
            endSuggestionSession()
            textProxyProvider?()?.insertText(item.text)
            preparePredictions(after: item.text)
            refreshTopBar()
            return
        }
        guard composition.isComposing else { return }
        if index < 0 {
            guard let item = cloud.merging(with: composition.candidates).first(where: { $0.index == index }) else { return }
            engine.clearComposition()
            t9Session.reset()
            composition = .empty
            activeDrawer = nil
            textProxyProvider?()?.insertText(item.text)
            preparePredictions(after: item.text)
            applyThemeAndRefresh()
            return
        }
        pinyinTouches.removeAll(keepingCapacity: true)
        let state = engine.selectCandidate(at: index)
        if mode == .t9 {
            if state.isComposing {
                t9Session.syncAfterRimePartialCommit(remainingRimePreedit: state.preedit)
                let displayPreedit = t9Session.displayPreedit(candidateReading: state.candidates.first?.comment)
                let mapped = CompositionState(
                    preedit: displayPreedit.isEmpty ? state.preedit : displayPreedit,
                    committedText: state.committedText,
                    candidates: state.candidates,
                    hasMoreCandidates: state.hasMoreCandidates
                )
                applyCompositionSnapshot(mapped, afterSelection: true)
            } else {
                t9Session.reset()
                applyCompositionSnapshot(state, afterSelection: true)
            }
        } else if viaSpace && mode == .pinyin26 {
            applyCompositionSnapshot(state)
            if !state.isComposing, let word = state.committedText {
                schedulePredictionsAfterSpace(word)
            }
        } else {
            applyCompositionSnapshot(state, afterSelection: true)
        }
    }
}

// MARK: - KeyboardLayoutActionDelegate

extension ShuiShuiKeyboardRootView: KeyboardLayoutActionDelegate {
    private func insertDirectText(_ text: String, touch: LetterTouch? = nil) {
        guard let proxy = textProxyProvider?() else { return }
        if mode == .english {
            englishTyping.insert(text, into: proxy, strength: preferences.englishCorrectionStrength, touch: touch)
        } else {
            proxy.insertText(text)
        }
    }

    public func layoutDidTapCharacter(_ text: String, isFlick: Bool) {
        layoutDidTapCharacter(text, isFlick: isFlick, touch: nil)
    }

    public func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?) {
        lastSpaceTapTime = 0
        resetMultiTap()

        if isFlick {
            let needsRefresh = composition.isComposing || prediction != nil
            if prediction != nil || pendingPrediction != nil { endSuggestionSession() }
            commitActiveCompositionIfNeeded()
            insertDirectText(text)
            if needsRefresh { refreshInput() }
            return
        }

        // Direct output for English mode, shifted uppercase in 26-key modes, or dedicated top number row in 26-key modes
        let isDigitIn26Key = (mode != .t9) && text.count == 1 && ("0"..."9").contains(text)
        let isShifted26Key = (mode != .t9) && shiftState != .off
        if mode == .english || isDigitIn26Key || isShifted26Key {
            topBarDidDismissPredictions()
            commitActiveCompositionIfNeeded()
            insertDirectText(text, touch: touch)
            if shiftState == .shifted {
                shiftState = .off
                applyThemeAndRefresh()
            }
            return
        }

        if mode == .t9, text.count == 1, let digit = text.first, ("2"..."9").contains(digit) {
            t9Session.appendDigit(digit)
            syncT9EngineAndRefresh()
            return
        }

        if let schemaID = activeSchema, engine.activeSchemaID != schemaID {
            _ = engine.selectSchema(schemaID)
        }
        guard let scalar = text.lowercased().unicodeScalars.first?.value else { return }
        if mode == .pinyin26 && pinyinTouches.count < 49 { pinyinTouches.append(touch) }
        let state = engine.processASCII(scalar)
        applyCompositionSnapshot(state)
    }

    public func layoutDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {
        guard mode == .t9 else { return }
        resetMultiTap()
        t9Session.selectSidebarCandidate(candidate)
        syncT9EngineAndRefresh()
    }

    public func layoutDidTapMultiTapPunctuation() {
        if prediction != nil || pendingPrediction != nil { endSuggestionSession() }
        commitActiveCompositionIfNeeded()
        let proxy = textProxyProvider?()
        let engine = currentMultiTapEngine
        let preceding = engine.activeSymbol == nil ? nil : proxy?.documentContextBeforeInput?.last.map { String($0) }
        let action = engine.tap(precedingCharacter: preceding)
        for _ in 0..<action.deleteBackwardCount {
            proxy?.deleteBackward()
        }
        proxy?.insertText(action.insertText)

        multiTapResetTimer?.invalidate()
        multiTapResetTimer = Timer.scheduledTimer(withTimeInterval: engine.timeoutInterval + 0.02, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshInput()
            }
        }
        refreshInput()
    }

    public func layoutDidTapSegment() {
        topBarDidDismissPredictions()
        resetMultiTap()
        if mode == .t9 && !t9Session.isEmpty {
            t9Session.appendSegmentSeparator()
            syncT9EngineAndRefresh()
        } else if composition.isComposing {
            let state = engine.processASCII(UInt32(UnicodeScalar("'").value))
            applyCompositionSnapshot(state)
        } else {
            insertDirectText("\n")
        }
    }

    public func layoutDidTapSpace() {
        topBarDidDismissPredictions()
        resetMultiTap()
        if composition.isComposing {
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
                textProxyProvider?()?.deleteBackward()
                englishTyping.reset()
                textProxyProvider?()?.insertText(". ")
                lastSpaceTapTime = 0
                return
            }
        }
        lastSpaceTapTime = now
        insertDirectText(" ")
    }

    public func layoutDidMoveCursor(delta: Int) {
        topBarDidDismissPredictions()
        resetMultiTap()
        englishTyping.reset()
        lastSpaceTapTime = 0
        textProxyProvider?()?.adjustTextPosition(byCharacterOffset: delta)
        if rankedComposition != nil {
            endSuggestionSession()
            refreshInput()
        }
    }

    public func layoutDidDeleteSingle() {
        topBarDidDismissPredictions()
        lastSpaceTapTime = 0
        resetMultiTap()
        if mode == .t9 && !t9Session.isEmpty {
            t9Session.backspace()
            syncT9EngineAndRefresh()
        } else if composition.isComposing {
            if mode == .pinyin26 { _ = pinyinTouches.popLast() }
            let state = engine.processBackspace()
            applyCompositionSnapshot(state)
        } else if mode == .english, let proxy = textProxyProvider?() {
            englishTyping.backspace(in: proxy)
        } else {
            textProxyProvider?()?.deleteBackward()
        }
    }

    public func layoutDidDeleteClearAll() {
        topBarDidDismissPredictions()
        englishTyping.reset()
        lastSpaceTapTime = 0
        resetMultiTap()
        if composition.isComposing || !t9Session.isEmpty {
            t9Session.reset()
            engine.clearComposition()
            composition = .empty
            applyThemeAndRefresh()
        } else {
            // Delete whole previous word / 2 CJK chars on swipe-left clear
            let proxy = textProxyProvider?()
            let count = (mode == .english) ? 4 : 2
            for _ in 0..<count {
                proxy?.deleteBackward()
            }
        }
    }

    public func layoutDidTapReturn() {
        topBarDidDismissPredictions()
        resetMultiTap()
        if composition.isComposing {
            let raw = composition.preedit.replacingOccurrences(of: " ", with: "")
            t9Session.reset()
            engine.clearComposition()
            composition = .empty
            if !raw.isEmpty {
                textProxyProvider?()?.insertText(raw)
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

    public func layoutDidToggleShift() {
        topBarDidDismissPredictions()
        switch shiftState {
        case .off: shiftState = .shifted
        case .shifted: shiftState = .capsLock
        case .capsLock: shiftState = .off
        }
        applyThemeAndRefresh()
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
        commitActiveCompositionIfNeeded()
        insertDirectText(text)
    }

    public func drawerDidDeleteSingle() { layoutDidDeleteSingle() }
    public func drawerDidTapSpace() { layoutDidTapSpace() }
    public func drawerDidTapReturn() { layoutDidTapReturn() }

    public func drawerDidSelectCandidate(at index: Int) {
        topBarDidSelectCandidate(at: index)
    }

    public func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {
        layoutDidSelectT9Syllable(candidate)
    }

    public func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate] {
        engine.fetchCandidates(offset: currentCount, limit: 30)
    }

    public func drawerDidClearClipboard() {
        ClipboardHub.shared.clear()
    }

    public func drawerDidClose() {
        let closingKeyboard = isKeyboardDrawerActive
        activeDrawer = nil
        applyThemeAndRefresh(animateKeyboardSwitch: closingKeyboard)
    }

    public func drawerDidUpdatePreferences() {
        applyThemeAndRefresh()
        onPreferredHeightChanged?()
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
