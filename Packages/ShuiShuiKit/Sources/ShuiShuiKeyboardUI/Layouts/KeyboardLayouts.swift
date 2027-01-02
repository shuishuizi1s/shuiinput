import UIKit
import ShuiShuiLogic

@MainActor
public protocol KeyboardLayoutActionDelegate: AnyObject {
    func layoutDidTapCharacter(_ text: String, isFlick: Bool)
    func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?)
    func layoutDidSelectT9Syllable(_ candidate: T9SyllableCandidate)
    func layoutDidTapMultiTapPunctuation()
    func layoutDidTapSegment()
    func layoutDidTapSpace()
    func layoutCanActivateSpaceTrackpad() -> Bool
    func layoutDidActivateSpaceTrackpad()
    func layoutDidMoveCursor(delta: Int)
    func layoutIsDeletingCommittedText() -> Bool
    func layoutDidDeleteSingle()
    func layoutDidDeleteCommittedRepeat()
    func layoutDidDeleteClearAll()
    func layoutDidUndoDeleteClear()
    func layoutDidTapReturn()
    func layoutDidTapOpenDrawer(_ drawer: TopBarDrawerKind)
    func layoutDidRequestMode(_ mode: InputMode)
    func layoutDidToggleLanguage()
    func layoutDidToggleShift()
    func layoutPopupHostView() -> UIView
}

public extension KeyboardLayoutActionDelegate {
    func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?) {
        layoutDidTapCharacter(text, isFlick: isFlick)
    }

    func layoutDidToggleLanguage() {
        layoutDidRequestMode(.english)
    }

    func layoutCanActivateSpaceTrackpad() -> Bool {
        true
    }

    func layoutDidActivateSpaceTrackpad() {}
    func layoutIsDeletingCommittedText() -> Bool { false }
    func layoutDidDeleteCommittedRepeat() { layoutDidDeleteSingle() }
    func layoutDidUndoDeleteClear() {}
}

private extension KeyGestureKind {
    var isTypingKey: Bool {
        switch self {
        case .character, .directionalCharacter: return true
        case .space, .delete, .custom: return false
        }
    }
}

/// Shared direct touch-routing container that eliminates inter-key dead zones and handles flick, trackpad, and accelerated delete.
@MainActor
public class BaseTouchKeyboardView: UIView {
    public weak var actionDelegate: KeyboardLayoutActionDelegate?
    public var flickEnabled: Bool = true
    public var trackpadEnabled: Bool = true
    public var hapticsEnabled: Bool = true
    public var hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength
    public var soundEnabled: Bool = false
    public var soundVolume: Double = PreferencesStore.defaultKeySoundVolume
    public var hasFullAccess: Bool = false

    let popupBubble = KeyPopupBubbleView()
    let haptic = HapticController.shared
    let hitTestEngine = HitTestBiasEngine()

    var keyViews: [String: KeyCapView] = [:]
    var hitRects: [KeyHitRect] = []
    var currentTheme: KeyboardThemeTokens = .light {
        didSet { updateTouchSurfaceUnderlay() }
    }

    @MainActor
    private final class LinearDeleteDisplayDriver: NSObject {
        private nonisolated(unsafe) var displayLink: CADisplayLink?
        private var repeatStartedAt: CFTimeInterval = 0
        private var lastTimestamp: CFTimeInterval = 0
        private var accumulator: Double = 0
        private let onStep: (Int) -> Void

        init(onStep: @escaping (Int) -> Void) {
            self.onStep = onStep
            super.init()
        }

        func start() {
            stop()
            repeatStartedAt = 0
            lastTimestamp = 0
            accumulator = 0
            let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
            repeatStartedAt = 0
            lastTimestamp = 0
            accumulator = 0
        }

        @objc private func handleTick(_ link: CADisplayLink) {
            let now = link.timestamp
            if lastTimestamp == 0 {
                repeatStartedAt = now
                lastTimestamp = now
                return
            }
            let dt = min(max(now - lastTimestamp, 0), 0.05)
            lastTimestamp = now
            guard dt > 0 else { return }
            let elapsed = max(0, now - repeatStartedAt)
            let rate = TouchGestureStateMachine.committedDeleteRate(repeatElapsed: elapsed)
            accumulator += rate * dt
            let steps = min(Int(accumulator), 2)
            guard steps > 0 else { return }
            accumulator -= Double(steps)
            onStep(steps)
        }

        deinit {
            displayLink?.invalidate()
        }
    }

    @MainActor
    private final class KeyTouch {
        let sequenceNumber: Int
        var keyID: String
        var letterTouch: LetterTouch?
        let kind: KeyGestureKind
        let beganAt: TimeInterval
        lazy var gesture = TouchGestureStateMachine()
        var committedOnPress = false
        var waitingForReleaseInside = false
        var spaceTrackpadActive = false
        var spaceTrackpadLastX: CGFloat = 0
        var longPressTimer: Timer?
        var deleteRepeatTimer: Timer?
        var deleteLinearDriver: LinearDeleteDisplayDriver?
        var deleteBeganX: CGFloat = 0
        var deleteMinSwipeX: CGFloat = 0
        var deleteDidSwipeClear = false
        var deleteShowingSwipeHint = false
        var deleteDidTriggerSwipeAction = false

        init(sequenceNumber: Int, keyID: String, kind: KeyGestureKind, beganAt: TimeInterval) {
            self.sequenceNumber = sequenceNumber
            self.keyID = keyID
            self.kind = kind
            self.beganAt = beganAt
        }

        func stopDeleteRepeat() {
            deleteRepeatTimer?.invalidate()
            deleteRepeatTimer = nil
            deleteLinearDriver?.stop()
            deleteLinearDriver = nil
        }
    }

    private var activeTouches: [ObjectIdentifier: KeyTouch] = [:]

    // UIKit can replay the view callbacks after a panel was hidden and shown
    // again. Track the touch itself, since its timestamp changes as it moves.
    private let immediateTouches = NSHashTable<UITouch>(options: [.weakMemory, .objectPointerPersonality])
    private var pendingActions = OrderedTouchActions<Int, (keyID: String, event: TouchGestureEvent, touch: LetterTouch?)>()
    private var nextSequenceNumber = 0
    private var popupTouchID: ObjectIdentifier?
    private var isRollingToNextKey = false

    var hasTypingTouch: Bool {
        isRollingToNextKey || activeTouches.values.contains { $0.kind.isTypingKey }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        updateTouchSurfaceUnderlay()
        haptic.prepare()
        addGestureRecognizer(KeyboardTouchObserver())
    }

    /// In iOS keyboard extensions, fully transparent pixels (alpha == 0) in inter-key gaps
    /// can be dropped before touches reach UIKit. Paint a visually imperceptible 1% neutral
    /// underlay on gap-separated themes so inter-key seams never become dead zones.
    private func updateTouchSurfaceUnderlay() {
        backgroundColor = currentTheme.isSeamlessGrid ? .clear : KeyboardThemeResolver.touchUnderlay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue { cancelActiveTouches() }
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if let _ = window {
            haptic.attach(to: self)
            haptic.prepare(strength: hapticStrength)
        } else {
            cancelActiveTouches()
        }
    }

    func gestureKind(for keyID: String) -> KeyGestureKind { .custom }
    func isKeyEnabled(_ keyID: String) -> Bool { true }
    func isTextControl(_ keyID: String) -> Bool { false }
    func allowsDirectionalLongPress(for keyID: String) -> Bool { false }
    func directionalCenterTitle(for keyID: String) -> String? { nil }
    func requiresReleaseInside(_ keyID: String) -> Bool { false }
    func commitsOnPress(for keyID: String, kind: KeyGestureKind) -> Bool {
        switch kind {
        case let .character(_, flickUp):
            return !(flickEnabled && flickUp != nil)
        case .space, .delete, .custom: return true
        case .directionalCharacter: return false
        }
    }
    func popupLabelAfterCommit(for keyID: String, defaultLabel: String) -> String { defaultLabel }
    func executePrimaryAction(for keyID: String) {}
    func executePrimaryAction(for keyID: String, touch: LetterTouch?) {
        executePrimaryAction(for: keyID)
    }
    func preferredHitKeyIDs() -> Set<String> { [] }
    func guardedHitKeyIDs() -> Set<String> { [] }
    func verticalThumbBias() -> Double { 0.0 }
    func setSpaceTrackpadVisual(active: Bool, keyID: String) {}

    func animateTrackpadFocus(active: Bool, spaceKeyID: String, extraViews: [UIView] = []) {
        let targetAlpha: CGFloat = active ? 0.36 : 1.0
        let apply = {
            for (id, cap) in self.keyViews where id != spaceKeyID {
                cap.alpha = targetAlpha
            }
            for view in extraViews {
                view.alpha = targetAlpha
            }
        }
        if UIAccessibility.isReduceMotionEnabled || window == nil {
            apply()
        } else {
            UIView.animate(
                withDuration: active ? 0.13 : 0.095,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        }
    }

    var resolvedScale: CGFloat {
        let s = traitCollection.displayScale
        return s > 0 ? s : 3.0
    }

    static func makeLanguageToggleTitle(isEnglish: Bool, theme: KeyboardThemeTokens) -> NSAttributedString {
        let primaryColor = UIColor(theme.functionKeyText)
        let mutedColor = theme.functionKeyText != theme.primaryText
            ? UIColor(theme.functionKeyText).withAlphaComponent(0.58)
            : UIColor(theme.secondaryText)
        let activeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: primaryColor
        ]
        let inactiveAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: mutedColor,
            .baselineOffset: 0.7
        ]
        let slashAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: mutedColor.withAlphaComponent(0.55),
            .baselineOffset: 0.9
        ]
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: "中", attributes: isEnglish ? inactiveAttrs : activeAttrs))
        result.append(NSAttributedString(string: "/", attributes: slashAttrs))
        result.append(NSAttributedString(string: "英", attributes: isEnglish ? activeAttrs : inactiveAttrs))
        return result
    }

    private func letterTouch(for id: String, point: CGPoint) -> LetterTouch? {
        let isLetterOrT9Digit = id.hasPrefix("qwerty.")
            || (id.hasPrefix("t9.") && id.count == 4 && ("2"..."9").contains(id.last!))
        guard isLetterOrT9Digit, let rect = hitRects.first(where: { $0.id == id }) else { return nil }
        return LetterTouch(x: (point.x - rect.midX) / (rect.width + 5),
                           y: (point.y - rect.midY) / (rect.height + 6))
    }

    func keyID(at point: CGPoint) -> String? {
        let sample = KeyboardGrid.sharedEdgePoint(point)
        return hitTestEngine.resolveKeyID(
            atX: sample.x,
            y: sample.y,
            in: hitRects,
            preferredKeyIDs: preferredHitKeyIDs(),
            guardedKeyIDs: guardedHitKeyIDs(),
            verticalThumbBias: verticalThumbBias()
        )
    }

    // All KeyCapViews are non-interactive; BaseTouchKeyboardView owns touch routing
    // across keycaps, inter-key gaps, and outer margins.
    func touchTarget(at point: CGPoint) -> UIView? {
        keyID(at: point) != nil ? self : nil
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // UIKit owns interactive subviews (such as the T9 sidebar). All KeyCapViews
        // route directly through BaseTouchKeyboardView using the same hit engine.
        super.hitTest(KeyboardGrid.sharedEdgePoint(point), with: event)
    }

    private func showDeleteStatusPill(
        symbolName: String,
        text: String,
        tintColor: UIColor,
        above key: KeyCapView,
        progress: CGFloat,
        pop: Bool
    ) {
        guard let host = actionDelegate?.layoutPopupHostView() else { return }
        if popupBubble.superview !== host {
            host.addSubview(popupBubble)
        }
        let convertedFrame = key.convert(key.bounds, to: host)
        popupBubble.showStatusPill(
            symbolName: symbolName,
            text: text,
            tintColor: tintColor,
            above: convertedFrame,
            in: host.bounds,
            theme: currentTheme,
            progress: progress,
            pop: pop
        )
    }

    private func executeCommittedDeleteRepeat(for keyID: String) {
        if let actionDelegate {
            actionDelegate.layoutDidDeleteCommittedRepeat()
        } else {
            executePrimaryAction(for: keyID)
        }
    }

    private func startLinearCommittedDelete(for press: KeyTouch, touchID: ObjectIdentifier) {
        press.stopDeleteRepeat()
        haptic.triggerDeleteRepeat(hapticsEnabled: hapticsEnabled, hapticStrength: hapticStrength)
        executeCommittedDeleteRepeat(for: press.keyID)
        guard activeTouches[touchID] === press, !isHidden else { return }
        let driver = LinearDeleteDisplayDriver { [weak self, weak press] steps in
            guard let self, let press,
                  self.activeTouches[touchID] === press,
                  !self.isHidden else {
                press?.stopDeleteRepeat()
                return
            }
            guard self.actionDelegate?.layoutIsDeletingCommittedText() == true else {
                press.stopDeleteRepeat()
                let duration = ProcessInfo.processInfo.systemUptime - press.beganAt
                self.scheduleDeleteRepeat(
                    for: press,
                    touchID: touchID,
                    after: TouchGestureStateMachine.deleteRepeatInterval(heldDuration: duration)
                )
                return
            }
            self.haptic.triggerDeleteRepeat(hapticsEnabled: self.hapticsEnabled, hapticStrength: self.hapticStrength)
            for _ in 0..<steps {
                guard self.activeTouches[touchID] === press, !self.isHidden else { break }
                self.executeCommittedDeleteRepeat(for: press.keyID)
            }
        }
        press.deleteLinearDriver = driver
        driver.start()
    }

    private func scheduleDeleteRepeat(for press: KeyTouch, touchID: ObjectIdentifier, after delay: TimeInterval) {
        press.deleteRepeatTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self, weak press] timer in
            Task { @MainActor in
                guard let self, let press, press.deleteRepeatTimer === timer,
                      self.activeTouches[touchID] === press, !self.isHidden else { return }
                if self.actionDelegate?.layoutIsDeletingCommittedText() == true {
                    self.startLinearCommittedDelete(for: press, touchID: touchID)
                    return
                }
                self.haptic.triggerDeleteRepeat(hapticsEnabled: self.hapticsEnabled, hapticStrength: self.hapticStrength)
                self.executePrimaryAction(for: press.keyID)
                guard press.deleteRepeatTimer === timer, self.activeTouches[touchID] === press else { return }
                let duration = ProcessInfo.processInfo.systemUptime - press.beganAt
                self.scheduleDeleteRepeat(
                    for: press,
                    touchID: touchID,
                    after: TouchGestureStateMachine.deleteRepeatInterval(heldDuration: duration)
                )
            }
        }
        press.deleteRepeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func handleDeleteMove(_ press: KeyTouch, point: CGPoint) {
        guard let key = keyViews[press.keyID], !isHidden else { return }
        let x = point.x
        let threshold = CGFloat(TouchGestureStateMachine.Config.default.deleteSwipeLeftThreshold)
        let hintDeadZone: CGFloat = 8
        if !press.deleteDidSwipeClear {
            let dx = x - press.deleteBeganX
            if dx <= -threshold {
                press.deleteDidSwipeClear = true
                press.deleteDidTriggerSwipeAction = true
                press.deleteShowingSwipeHint = false
                press.deleteMinSwipeX = x
                press.stopDeleteRepeat()
                haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                showDeleteStatusPill(
                    symbolName: "arrow.uturn.backward",
                    text: "已清空 · 右滑撤回",
                    tintColor: .systemRed,
                    above: key,
                    progress: 1.0,
                    pop: true
                )
                actionDelegate?.layoutDidDeleteClearAll()
            } else if dx <= -hintDeadZone {
                press.deleteShowingSwipeHint = true
                let span = max(1, threshold - hintDeadZone)
                let progress = min(1, max(0, (-dx - hintDeadZone) / span))
                let tint: UIColor = progress >= 0.55 ? .systemRed : UIColor(currentTheme.primaryText)
                showDeleteStatusPill(
                    symbolName: "arrow.left",
                    text: "清空",
                    tintColor: tint,
                    above: key,
                    progress: progress,
                    pop: false
                )
            } else if press.deleteShowingSwipeHint {
                press.deleteShowingSwipeHint = false
                popupBubble.hide()
            }
        } else {
            if x < press.deleteMinSwipeX { press.deleteMinSwipeX = x }
            guard x - press.deleteMinSwipeX >= threshold else { return }
            press.deleteDidSwipeClear = false
            press.deleteDidTriggerSwipeAction = true
            press.deleteBeganX = x
            press.deleteMinSwipeX = x
            haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
            showDeleteStatusPill(
                symbolName: "arrow.uturn.backward",
                text: "已撤回",
                tintColor: UIColor(currentTheme.accentBackground),
                above: key,
                progress: 1.0,
                pop: true
            )
            actionDelegate?.layoutDidUndoDeleteClear()
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isHidden else { return }
        let unhandled = touches.filter { !immediateTouches.contains($0) }
        guard !unhandled.isEmpty else { return }
        processTouchesBegan(unhandled, with: event)
    }

    fileprivate func handleImmediateTouchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isHidden else { return }
        for touch in touches { immediateTouches.add(touch) }
        processTouchesBegan(touches, with: event)
    }

    fileprivate func handleImmediateTouchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let owned = touches.filter { activeTouches[ObjectIdentifier($0)] != nil }
        guard !owned.isEmpty else { return }
        processTouchesMoved(owned, with: event)
    }

    fileprivate func handleImmediateTouchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let owned = touches.filter { activeTouches[ObjectIdentifier($0)] != nil }
        guard !owned.isEmpty else { return }
        finishTouches(owned, cancelled: false)
    }

    fileprivate func handleImmediateTouchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let owned = touches.filter { activeTouches[ObjectIdentifier($0)] != nil }
        guard !owned.isEmpty else { return }
        finishTouches(owned, cancelled: true)
    }

    private func processTouchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard !isHidden else { break }
            let touchID = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            guard activeTouches[touchID] == nil,
                  let keyID = keyID(at: point),
                  isKeyEnabled(keyID) else { continue }

            // Fire tactile & visual feedback before finishing overlapping taps
            // so synchronous Rime decoding / candidate updates never delay haptics.
            let initialKind = gestureKind(for: keyID)
            let feedbackKind: KeyFeedbackKind = switch initialKind {
            case .delete: .delete
            case .custom, .space: .modifier
            case .character, .directionalCharacter: .character
            }
            keyViews[keyID]?.isPressed = true
            haptic.triggerKeyTap(
                hapticsEnabled: hapticsEnabled,
                hapticStrength: hapticStrength,
                soundEnabled: soundEnabled,
                soundVolume: soundVolume,
                kind: feedbackKind,
                hasFullAccess: hasFullAccess
            )

            finishOverlappingTaps()
            // Shift, space and T9 gestures depend on the state after the preceding key.
            let kind = gestureKind(for: keyID)
            let press = KeyTouch(
                sequenceNumber: nextSequenceNumber,
                keyID: keyID,
                kind: kind,
                beganAt: touch.timestamp
            )
            press.letterTouch = letterTouch(for: keyID, point: point)
            nextSequenceNumber &+= 1
            activeTouches[touchID] = press
            keyViews[keyID]?.isPressed = true

            // A destructive action can be cancelled by sliding out. It must not
            // join the ordered typing queue or block a second finger.
            if requiresReleaseInside(keyID) {
                press.waitingForReleaseInside = true
                continue
            }
            if commitsOnPress(for: keyID, kind: kind), pendingActions.firstTouchID == nil {
                // Zero-latency touch-down commit for letters, space, delete, return, and punctuation.
                // Keep the key visually pressed until lift, never queuing a second commit or slide retarget.
                press.committedOnPress = true
                if case let .character(primary, _) = kind {
                    popupTouchID = touchID
                    showPopup(label: primary, for: keyID, isFlick: false)
                    executePrimaryAction(for: keyID, touch: press.letterTouch)
                    let committedLabel = popupLabelAfterCommit(for: keyID, defaultLabel: primary)
                    if committedLabel != primary, popupTouchID == touchID {
                        showPopup(label: committedLabel, for: keyID, isFlick: false)
                    }
                } else {
                    if kind == .delete {
                        press.deleteBeganX = point.x
                        press.deleteMinSwipeX = point.x
                    }
                    executePrimaryAction(for: keyID)
                    if kind == .delete, activeTouches[touchID] === press {
                        scheduleDeleteRepeat(for: press, touchID: touchID, after: 0.30)
                    } else if kind == .space, trackpadEnabled,
                              activeTouches[touchID] === press,
                              actionDelegate?.layoutCanActivateSpaceTrackpad() == true {
                        press.spaceTrackpadLastX = point.x
                        scheduleSpaceTrackpadLongPress(for: press, touchID: touchID)
                    }
                }
                continue
            }
            pendingActions.begin(press.sequenceNumber)
            let feedback = press.gesture.begin(kind: kind, x: point.x, y: point.y)
            if case let .showPopup(label, isFlick) = feedback {
                popupTouchID = touchID
                showPopup(label: label, for: keyID, isFlick: isFlick)
            }
            if case .directionalCharacter = kind {
                scheduleDirectionalLongPress(for: press, touchID: touchID)
            }
        }
        deliverPendingActions()
    }

    // A new key confirms the previous tap at its current slide/flick position.
    // Retire the old touch so its trailing movement, lift or cancellation is inert.
    private func finishOverlappingTaps() {
        guard !activeTouches.isEmpty else { return }
        // Suppress prediction work while the incoming touch is being registered.
        isRollingToNextKey = true
        defer { isRollingToNextKey = false }
        for (touchID, press) in activeTouches where press.kind != .custom || isTextControl(press.keyID) {
            finishTouch(touchID, cancelled: false)
        }
        deliverPendingActions()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let unhandled = touches.filter { !immediateTouches.contains($0) }
        guard !unhandled.isEmpty else { return }
        processTouchesMoved(unhandled, with: event)
    }

    private func scheduleSpaceTrackpadLongPress(for press: KeyTouch, touchID: ObjectIdentifier) {
        press.longPressTimer?.invalidate()
        let timer = Timer(timeInterval: 0.22, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let active = self.activeTouches[touchID], active === press else { return }
                active.longPressTimer = nil
                guard self.trackpadEnabled,
                      self.actionDelegate?.layoutCanActivateSpaceTrackpad() == true else { return }
                active.spaceTrackpadActive = true
                self.actionDelegate?.layoutDidActivateSpaceTrackpad()
                self.haptic.triggerCursorStep(hapticsEnabled: self.hapticsEnabled)
                self.setSpaceTrackpadVisual(active: true, keyID: active.keyID)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        press.longPressTimer = timer
    }

    private func processTouchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let touchID = ObjectIdentifier(touch)
            guard let press = activeTouches[touchID] else { continue }
            let point = touch.location(in: self)
            if press.spaceTrackpadActive {
                let step: CGFloat = 12.0
                let dx = point.x - press.spaceTrackpadLastX
                let steps = Int(dx / step)
                if steps != 0 {
                    press.spaceTrackpadLastX += CGFloat(steps) * step
                    haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                    actionDelegate?.layoutDidMoveCursor(delta: steps)
                }
                let residual = point.x - press.spaceTrackpadLastX
                let shift = max(-3.5, min(3.5, residual * 0.32))
                keyViews[press.keyID]?.setTrackpadLabelShift(shift)
                continue
            }
            if press.committedOnPress {
                if press.kind == .delete {
                    handleDeleteMove(press, point: point)
                } else if press.kind == .space, press.longPressTimer != nil,
                          abs(point.x - press.spaceTrackpadLastX) > 14.0 {
                    press.longPressTimer?.invalidate()
                    press.longPressTimer = nil
                }
                continue
            }
            if press.waitingForReleaseInside {
                if !isInsideKey(press.keyID, point: point) { finishTouch(touchID, cancelled: true) }
                continue
            }
            var action = press.gesture.move(
                x: point.x,
                y: point.y,
                flickEnabled: flickEnabled,
                trackpadEnabled: trackpadEnabled
            )

            let hasFlickUp: Bool = {
                if case let .character(_, flickUp) = press.kind {
                    return flickEnabled && flickUp != nil
                }
                return false
            }()

            if action == .none, !hasFlickUp,
               let target = hitTestEngine.slideTarget(from: press.keyID, atX: point.x, y: point.y, in: hitRects) {
                action = press.gesture.retargetLetter(to: gestureKind(for: target), x: point.x, y: point.y)
                if case .showPopup = action {
                    let previous = press.keyID
                    press.keyID = target
                    press.letterTouch = letterTouch(for: target, point: point)
                    if !activeTouches.values.contains(where: { $0.keyID == previous }) {
                        keyViews[previous]?.isPressed = false
                    }
                    keyViews[target]?.isPressed = true
                }
            }

            switch action {
            case let .showPopup(label, isFlick):
                if isFlick {
                    haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                }
                if popupTouchID == nil || popupTouchID == touchID {
                    popupTouchID = touchID
                    showPopup(label: label, for: press.keyID, isFlick: isFlick)
                }
            case let .showDirectionalPopup(options, selected):
                if selected != nil {
                    haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                }
                if popupTouchID == nil || popupTouchID == touchID {
                    popupTouchID = touchID
                    showDirectionalPopup(options: options, selected: selected, for: press.keyID)
                }
            case .deleteClearAll:
                pendingActions.enqueue((press.keyID, action, press.letterTouch), for: press.sequenceNumber)
            case .moveCursor:
                pendingActions.enqueue((press.keyID, action, press.letterTouch), for: press.sequenceNumber)
            default:
                break
            }
        }
        deliverPendingActions()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { immediateTouches.remove(touch) }
        // UIKit can deliver the end only to the view. finishTouch consumes the
        // active entry once, so either delivery path can safely close a hold.
        finishTouches(touches, cancelled: false)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { immediateTouches.remove(touch) }
        finishTouches(touches, cancelled: true)
    }

    fileprivate func cancelInterruptedTouches(_ ids: Set<ObjectIdentifier>) {
        for id in ids { finishTouch(id, cancelled: true) }
        deliverPendingActions()
    }

    private func isInsideKey(_ keyID: String, point: CGPoint) -> Bool {
        hitRects.contains { $0.id == keyID && $0.contains(px: point.x, py: point.y) }
    }

    private func finishTouches(_ touches: Set<UITouch>, cancelled: Bool) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if let press = activeTouches[id], press.waitingForReleaseInside {
                let confirm = !cancelled && isInsideKey(press.keyID, point: touch.location(in: self))
                finishTouch(id, cancelled: true)
                if confirm { executePrimaryAction(for: press.keyID) }
            } else {
                finishTouch(id, cancelled: cancelled)
            }
        }
        deliverPendingActions()
    }

    private func finishTouch(_ touchID: ObjectIdentifier, cancelled: Bool) {
        guard let press = activeTouches.removeValue(forKey: touchID) else { return }
        press.longPressTimer?.invalidate()
        press.longPressTimer = nil
        press.stopDeleteRepeat()
        if press.spaceTrackpadActive {
            press.spaceTrackpadActive = false
            keyViews[press.keyID]?.setTrackpadLabelShift(0, animated: true)
            setSpaceTrackpadVisual(active: false, keyID: press.keyID)
        }
        if press.deleteShowingSwipeHint || press.deleteDidTriggerSwipeAction {
            let keepBriefly = press.deleteDidTriggerSwipeAction
            press.deleteShowingSwipeHint = false
            press.deleteDidTriggerSwipeAction = false
            popupBubble.hide(afterDelay: keepBriefly ? 0.22 : 0)
        }
        if !activeTouches.values.contains(where: { $0.keyID == press.keyID }) {
            keyViews[press.keyID]?.isPressed = false
        }
        if popupTouchID == touchID {
            popupTouchID = nil
            popupBubble.hide()
        }

        if press.committedOnPress || press.waitingForReleaseInside { return }
        if cancelled {
            pendingActions.cancel(press.sequenceNumber)
            return
        }
        let action = press.gesture.end()
        if action != .none {
            pendingActions.enqueue((press.keyID, action, press.letterTouch), for: press.sequenceNumber)
        }
        pendingActions.finish(press.sequenceNumber)
    }

    func cancelActiveTouches() {
        for press in activeTouches.values {
            press.longPressTimer?.invalidate()
            press.longPressTimer = nil
            press.stopDeleteRepeat()
            if press.spaceTrackpadActive {
                press.spaceTrackpadActive = false
                setSpaceTrackpadVisual(active: false, keyID: press.keyID)
            }
            keyViews[press.keyID]?.isPressed = false
        }
        activeTouches.removeAll(keepingCapacity: true)
        pendingActions.removeAll()
        popupTouchID = nil
        popupBubble.hide()
    }

    private func deliverPendingActions() {
        while let (keyID, action, touch) = pendingActions.nextAction() {
            switch action {
            case .commitPrimary:
                executePrimaryAction(for: keyID, touch: touch)
            case let .commitFlick(text), let .commitDirectional(text):
                actionDelegate?.layoutDidTapCharacter(text, isFlick: true)
            case .deleteSingle:
                actionDelegate?.layoutDidDeleteSingle()
            case let .moveCursor(delta):
                haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                actionDelegate?.layoutDidMoveCursor(delta: delta)
            case .deleteClearAll:
                haptic.triggerCursorStep(hapticsEnabled: hapticsEnabled)
                actionDelegate?.layoutDidDeleteClearAll()
            default:
                break
            }
        }
    }

    private func showPopup(label: String, for keyID: String, isFlick: Bool) {
        guard let keyView = keyViews[keyID],
              let host = actionDelegate?.layoutPopupHostView() else { return }
        if popupBubble.superview !== host {
            host.addSubview(popupBubble)
        }
        let convertedFrame = keyView.convert(keyView.bounds, to: host)
        popupBubble.show(text: label, above: convertedFrame, in: host.bounds, isAccent: isFlick, theme: currentTheme)
    }

    private func showDirectionalPopup(
        options: DirectionalLongPressOptions,
        selected: DirectionalLongPressDirection?,
        for keyID: String
    ) {
        guard let keyView = keyViews[keyID],
              let host = actionDelegate?.layoutPopupHostView() else { return }
        if popupBubble.superview !== host {
            host.addSubview(popupBubble)
        }
        let convertedFrame = keyView.convert(keyView.bounds, to: host)
        popupBubble.showDirectional(
            options: options,
            selected: selected,
            centerTitle: directionalCenterTitle(for: keyID),
            above: convertedFrame,
            in: host.bounds,
            theme: currentTheme
        )
    }

    private func scheduleDirectionalLongPress(for press: KeyTouch, touchID: ObjectIdentifier) {
        let timer = Timer(timeInterval: press.gesture.config.directionalLongPressDuration, repeats: false) { [weak self, weak press] timer in
            Task { @MainActor in
                guard let self, let press, press.longPressTimer === timer,
                      self.activeTouches[touchID] === press else { return }
                press.longPressTimer = nil
                guard self.allowsDirectionalLongPress(for: press.keyID) else { return }
                let feedback = press.gesture.activateDirectionalLongPress()
                if case let .showDirectionalPopup(options, selected) = feedback {
                    self.haptic.triggerCursorStep(hapticsEnabled: self.hapticsEnabled)
                    self.popupTouchID = touchID
                    self.showDirectionalPopup(options: options, selected: selected, for: press.keyID)
                }
            }
        }
        press.longPressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// A passive early delivery path for edge touches on BaseTouchKeyboardView.
@MainActor
final class KeyboardTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var trackedTouches: Set<ObjectIdentifier> = []

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view === view
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let owned = touches.filter { $0.view === view }
        guard !owned.isEmpty else { return }
        for touch in owned { trackedTouches.insert(ObjectIdentifier(touch)) }
        (view as? BaseTouchKeyboardView)?.handleImmediateTouchesBegan(owned, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        (view as? BaseTouchKeyboardView)?.handleImmediateTouchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        (view as? BaseTouchKeyboardView)?.handleImmediateTouchesEnded(touches, with: event)
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        (view as? BaseTouchKeyboardView)?.handleImmediateTouchesCancelled(touches, with: event)
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        for touch in touches {
            trackedTouches.remove(ObjectIdentifier(touch))
        }
        if trackedTouches.isEmpty { state = .failed }
    }

    override func reset() {
        if !trackedTouches.isEmpty {
            (view as? BaseTouchKeyboardView)?.cancelInterruptedTouches(trackedTouches)
            trackedTouches.removeAll(keepingCapacity: true)
        }
        super.reset()
    }
}

// MARK: - iOS 26 Customized 5x4 T9 Layout

@MainActor
public final class T9KeyboardView: BaseTouchKeyboardView {
    private let cells = LayoutDefinitions.t9Cells
    private let pinyinSidebar = T9PinyinSidebarView()
    private var activePunctuation: String?
    private var isComposing: Bool = false
    private var returnKeyType: UIReturnKeyType = .default
    private var pinyinCandidates: [T9SyllableCandidate] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        for cell in cells {
            let isLetter: Bool
            if case .digit = cell.action { isLetter = true } else { isLetter = false }
            let cap = KeyCapView(id: cell.id, isLetterKey: isLetter)
            addSubview(cap)
            keyViews[cell.id] = cap
        }
        pinyinSidebar.isHidden = true
        pinyinSidebar.onSelectSyllable = { [weak self] candidate in
            guard let self else { return }
            self.haptic.triggerKeyTap(
                hapticsEnabled: self.hapticsEnabled,
                hapticStrength: self.hapticStrength,
                soundEnabled: self.soundEnabled,
                soundVolume: self.soundVolume,
                kind: .character,
                hasFullAccess: self.hasFullAccess
            )
            self.actionDelegate?.layoutDidSelectT9Syllable(candidate)
        }
        addSubview(pinyinSidebar)
        refreshKeys()
    }

    public func updateState(
        activePunctuation: String?,
        isComposing: Bool,
        pinyinCandidates: [T9SyllableCandidate],
        returnKeyType: UIReturnKeyType = .default,
        theme: KeyboardThemeTokens
    ) {
        let themeChanged = currentTheme != theme
        let keyAppearanceChanged = themeChanged || self.activePunctuation != activePunctuation
            || self.isComposing != isComposing
            || self.returnKeyType != returnKeyType
        let candidatesChanged = self.pinyinCandidates != pinyinCandidates
        let wasShowingSidebar = shouldShowPinyinSidebar
        self.activePunctuation = activePunctuation
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.pinyinCandidates = pinyinCandidates
        self.currentTheme = theme

        let showSidebar = shouldShowPinyinSidebar
        let sidebarVisibilityChanged = wasShowingSidebar != showSidebar
        if sidebarVisibilityChanged || themeChanged {
            pinyinSidebar.isHidden = !showSidebar
            setNeedsLayout()
        }
        if showSidebar && (candidatesChanged || themeChanged || sidebarVisibilityChanged) {
            pinyinSidebar.update(
                candidates: pinyinCandidates,
                theme: currentTheme,
                animated: !sidebarVisibilityChanged && !themeChanged
            )
        }
        if !wasShowingSidebar && showSidebar {
            pinyinSidebar.layer.removeAllAnimations()
            if !themeChanged && !UIAccessibility.isReduceMotionEnabled && window != nil {
                pinyinSidebar.alpha = 0
                pinyinSidebar.transform = CGAffineTransform(translationX: -4, y: 0)
                UIView.animate(
                    withDuration: 0.11,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.pinyinSidebar.alpha = 1
                    self.pinyinSidebar.transform = .identity
                }
            } else {
                pinyinSidebar.alpha = 1
                pinyinSidebar.transform = .identity
            }
        } else if wasShowingSidebar && !showSidebar {
            pinyinSidebar.layer.removeAllAnimations()
            pinyinSidebar.alpha = 1
            pinyinSidebar.transform = .identity
        }
        if keyAppearanceChanged || sidebarVisibilityChanged {
            refreshKeys(full: themeChanged)
        }
    }

    private var shouldShowPinyinSidebar: Bool {
        isComposing && !pinyinCandidates.isEmpty
    }

    private func refreshKeys(full: Bool = true) {
        let showSidebar = shouldShowPinyinSidebar
        let t9Radius = CGFloat(currentTheme.t9CornerRadius)

        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            if cell.col == 0 { cap.isHidden = showSidebar }
            if !full {
                switch cell.action {
                case .multiTapPunctuation, .returnKey, .segment: break
                default: continue
                }
            }

            var title = cell.title
            var attributedTitle: NSAttributedString?
            var sfSymbolName = cell.sfSymbolName
            var pressedSymbol: String?
            var symbolSize: CGFloat = 19
            var symbolWeight: UIImage.SymbolWeight = .regular
            var cornerHint: String?
            var isAccent = false
            var isDimmed = false
            var fontSize: CGFloat = 16.5
            var fontWeight: UIFont.Weight = .regular
            var opticalOffset: CGPoint = .zero

            switch cell.action {
            case .multiTapPunctuation:
                if let active = activePunctuation {
                    title = active
                    fontSize = 19
                    if active == "，" || active == "。" {
                        opticalOffset = CGPoint(x: 3.5, y: 0)
                    }
                } else {
                    attributedTitle = makeOpticalPunctuationTitle(theme: currentTheme)
                }
            case .digit(let digit, let label):
                attributedTitle = makeTrackedT9Title(label, fontSize: label.count >= 4 ? 15.5 : 16.5, theme: currentTheme)
                if currentTheme.showsT9DigitIndex {
                    cornerHint = digit
                }
            case .delete:
                pressedSymbol = "delete.left.fill"
                symbolSize = 19.5
                symbolWeight = .medium
            case .returnKey:
                let appearance = ReturnKeyAppearance.resolve(
                    returnKeyType: returnKeyType,
                    isComposing: isComposing,
                    isEnglish: false
                )
                title = appearance.title
                sfSymbolName = appearance.sfSymbolName
                fontSize = appearance.fontSize
                fontWeight = appearance.fontWeight
                isAccent = appearance.isAccent
                symbolSize = 20
                symbolWeight = .medium
                cap.accessibilityLabel = appearance.accessibilityLabel
            case .openEmoji:
                cap.accessibilityLabel = "表情"
            case .segment:
                title = "分词"
                fontSize = 14.5
                isDimmed = !isComposing
                cap.accessibilityLabel = "分词"
            case .space:
                fontSize = 15.5
            case .switchToEnglish:
                if cell.id == "t9.lang" {
                    title = nil
                    attributedTitle = Self.makeLanguageToggleTitle(isEnglish: false, theme: currentTheme)
                    cap.accessibilityLabel = "中英文切换"
                } else if cell.col == 0 {
                    fontSize = 15
                }
            default:
                if cell.col == 0 {
                    fontSize = 15
                }
            }

            cap.configure(
                title: title,
                attributedTitle: attributedTitle,
                sfSymbolName: sfSymbolName,
                pressedSfSymbolName: pressedSymbol,
                symbolPointSize: symbolSize,
                symbolWeight: symbolWeight,
                cornerHint: cornerHint,
                fontSize: fontSize,
                fontWeight: fontWeight,
                opticalOffset: opticalOffset,
                cornerRadius: t9Radius,
                isFunction: cell.isFunctionStyle,
                isAccent: isAccent,
                isDimmed: isDimmed,
                matchesLetters: cell.action == .space || cell.action == .multiTapPunctuation,
                animateAccentTransition: cell.action == .returnKey,
                theme: currentTheme
            )
        }
    }

    private func makeOpticalPunctuationTitle(theme: KeyboardThemeTokens) -> NSAttributedString {
        let font = UIFont.systemFont(ofSize: 15.5, weight: .regular)
        let color = UIColor(theme.primaryText)
        let result = NSMutableAttributedString()
        // Negative kern compensates for full-width Chinese punctuation's built-in trailing em whitespace
        result.append(NSAttributedString(string: "，", attributes: [.font: font, .foregroundColor: color, .kern: -4.5]))
        result.append(NSAttributedString(string: "。", attributes: [.font: font, .foregroundColor: color, .kern: -5.2]))
        result.append(NSAttributedString(string: "?!", attributes: [.font: font, .foregroundColor: color, .kern: 0.6]))
        return result
    }

    private func makeTrackedT9Title(_ text: String, fontSize: CGFloat, theme: KeyboardThemeTokens) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: UIColor(theme.primaryText),
            .kern: 0.5
        ])
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 28, bounds.height > 21 else { return }
        let isSeamless = currentTheme.isSeamlessGrid
        let gap: CGFloat = isSeamless ? 0 : KeyboardGrid.gap
        let grid = KeyboardGrid(size: bounds.size, scale: resolvedScale, gap: gap)
        let sidebarFrame = grid.frame(row: 0, col: 0, rowSpan: 4)
        pinyinSidebar.bounds = CGRect(origin: .zero, size: sidebarFrame.size)
        pinyinSidebar.center = CGPoint(x: sidebarFrame.midX, y: sidebarFrame.midY)

        // Align T9's bottom-row 中/英 left edge with QWERTY's 中/英 while keeping the right edge flush before Return.
        let row3CenterSpan = grid.frame(row: 3, col: 1, rowSpan: 1, colSpan: 3)
        let qwertyLang = KeyboardGrid.qwertyLangRange(width: bounds.width, isSeamless: isSeamless)
        let langMinX = min(qwertyLang.minX, row3CenterSpan.maxX - KeyboardGrid.qwertyMinInnerKeyWidth)
        let langRect = KeyboardThemeResolver.pixelAlign(
            CGRect(x: langMinX, y: row3CenterSpan.minY,
                   width: row3CenterSpan.maxX - langMinX, height: row3CenterSpan.height),
            scale: resolvedScale
        )
        let spaceRect = KeyboardThemeResolver.pixelAlign(
            CGRect(x: row3CenterSpan.minX, y: row3CenterSpan.minY,
                   width: langRect.minX - gap - row3CenterSpan.minX, height: row3CenterSpan.height),
            scale: resolvedScale
        )

        let showSidebar = shouldShowPinyinSidebar
        hitRects.removeAll(keepingCapacity: true)
        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            let rect: CGRect
            switch cell.id {
            case "t9.space": rect = spaceRect
            case "t9.lang": rect = langRect
            default: rect = grid.frame(row: cell.row, col: cell.col, rowSpan: cell.rowSpan, colSpan: cell.colSpan)
            }
            cap.setLayoutFrame(rect)
            if isSeamless {
                var edges: SeamlessGridEdges = [.bottom]
                if cell.col + cell.colSpan < 5 { edges.insert(.right) }
                cap.seamlessGridEdges = edges
            } else {
                cap.seamlessGridEdges = []
            }
            if !(cell.col == 0 && showSidebar) {
                hitRects.append(KeyHitRect(id: cell.id, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
            }
        }
    }

    override func isKeyEnabled(_ keyID: String) -> Bool {
        keyID == "t9.seg" ? isComposing : true
    }

    override func isTextControl(_ keyID: String) -> Bool {
        keyID == "t9.seg"
    }

    func sidebarEdgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard shouldShowPinyinSidebar, !pinyinSidebar.isHidden,
              point.x < pinyinSidebar.frame.maxX + 4 else { return nil }
        let clamped = CGPoint(
            x: min(max(point.x, pinyinSidebar.frame.minX), max(pinyinSidebar.frame.minX, pinyinSidebar.frame.maxX - 0.5)),
            y: min(max(point.y, pinyinSidebar.frame.minY), max(pinyinSidebar.frame.minY, pinyinSidebar.frame.maxY - 0.5))
        )
        return pinyinSidebar.hitTest(pinyinSidebar.convert(clamped, from: self), with: event)
    }

    override func allowsDirectionalLongPress(for keyID: String) -> Bool {
        !isComposing
    }

    override func directionalCenterTitle(for keyID: String) -> String? {
        cells.first(where: { $0.id == keyID })?.title
    }

    override func popupLabelAfterCommit(for keyID: String, defaultLabel: String) -> String {
        if keyID == "t9.punc", let active = activePunctuation {
            return active
        }
        return defaultLabel
    }

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        guard let cell = cells.first(where: { $0.id == keyID }) else { return .custom }
        switch cell.action {
        case .space: return .space
        case .delete: return .delete
        case .multiTapPunctuation:
            let primary = activePunctuation ?? "，"
            if !isComposing, let options = cell.action.directionalLongPressOptions {
                return .directionalCharacter(primary: primary, options: options)
            }
            return .character(primary: primary, flickUp: nil)
        case let .digit(_, label):
            if !isComposing, let options = cell.action.directionalLongPressOptions {
                return .directionalCharacter(primary: label, options: options)
            }
            return .character(primary: label, flickUp: nil)
        default: return .custom
        }
    }

    override func setSpaceTrackpadVisual(active: Bool, keyID: String) {
        guard keyID == "t9.space", let cap = keyViews[keyID] else { return }
        if active {
            cap.configure(
                title: "← 移动光标 →",
                fontSize: 13.5,
                fontWeight: .medium,
                cornerRadius: CGFloat(currentTheme.t9CornerRadius),
                isAccent: true,
                theme: currentTheme
            )
        } else {
            refreshKeys(full: true)
        }
        animateTrackpadFocus(active: active, spaceKeyID: keyID, extraViews: [pinyinSidebar])
    }

    override func executePrimaryAction(for keyID: String) {
        executePrimaryAction(for: keyID, touch: nil)
    }

    override func executePrimaryAction(for keyID: String, touch: LetterTouch?) {
        guard let cell = cells.first(where: { $0.id == keyID }) else { return }
        switch cell.action {
        case .openNumbers: actionDelegate?.layoutDidTapOpenDrawer(.numbers)
        case .openSymbols: actionDelegate?.layoutDidTapOpenDrawer(.symbols)
        case .switchToEnglish:
            if cell.id == "t9.lang" {
                actionDelegate?.layoutDidToggleLanguage()
            } else {
                actionDelegate?.layoutDidRequestMode(.english)
            }
        case .openEmoji: actionDelegate?.layoutDidTapOpenDrawer(.emoji)
        case .multiTapPunctuation: actionDelegate?.layoutDidTapMultiTapPunctuation()
        case let .digit(d, _): actionDelegate?.layoutDidTapCharacter(d, isFlick: false, touch: touch)
        case .delete: actionDelegate?.layoutDidDeleteSingle()
        case .segment: actionDelegate?.layoutDidTapSegment()
        case .returnKey: actionDelegate?.layoutDidTapReturn()
        case .space: actionDelegate?.layoutDidTapSpace()
        }
    }
}

// MARK: - 26-Key QWERTY Layout (全拼26 / 纯86五笔 / 英文26)

public enum EnglishShiftState: Int {
    case off = 0
    case shifted = 1
    case capsLock = 2
}

@MainActor
public final class QwertyKeyboardView: BaseTouchKeyboardView {
    private var hasConfiguredKeys = false
    private var lastFlickEnabled: Bool?
    private var mode: InputMode = .pinyin26
    private var shiftState: EnglishShiftState = .off
    private var isComposing: Bool = false
    private var returnKeyType: UIReturnKeyType = .default
    private var composingText: String = ""
    private var pinyinScheme: PinyinScheme = .full
    private var activePunctuation: String?
    private var homeRowBounds = CGRect.zero

    private let qwertySpecs = LayoutDefinitions.qwertyRows
    private let shiftID = "fn.shift"
    private let deleteID = "fn.delete"
    private let symID = "fn.sym"
    private let puncID = "fn.punc"
    private let spaceID = "fn.space"
    private let langID = "fn.lang"
    private let returnID = "fn.return"

    public override init(frame: CGRect) {
        super.init(frame: frame)
        buildKeyViews()
    }

    private func buildKeyViews() {
        for row in qwertySpecs {
            for spec in row {
                let v = KeyCapView(id: spec.id, isLetterKey: true)
                addSubview(v)
                keyViews[spec.id] = v
            }
        }
        for id in [shiftID, deleteID, symID, puncID, spaceID, langID, returnID] {
            let v = KeyCapView(id: id)
            addSubview(v)
            keyViews[id] = v
        }
    }

    public override var flickEnabled: Bool {
        didSet {
            if oldValue != flickEnabled, hasConfiguredKeys {
                lastFlickEnabled = flickEnabled
                refreshLettersAndShift()
            }
        }
    }

    public func updateState(
        mode: InputMode,
        shiftState: EnglishShiftState,
        isComposing: Bool,
        composingText: String = "",
        pinyinScheme: PinyinScheme = .full,
        activePunctuation: String? = nil,
        returnKeyType: UIReturnKeyType = .default,
        theme: KeyboardThemeTokens
    ) {
        let themeChanged = currentTheme != theme
        let initial = !hasConfiguredKeys || themeChanged
        let flickChanged = lastFlickEnabled != flickEnabled
        let modeChanged = self.mode != mode
        let languageChanged = (self.mode == .english) != (mode == .english)
        let previousShiftState = self.shiftState
        let shiftChanged = previousShiftState != shiftState
        let returnChanged = self.isComposing != isComposing
            || self.returnKeyType != returnKeyType
            || languageChanged
        let puncChanged = self.activePunctuation != activePunctuation
        if modeChanged { cancelActiveTouches() }
        self.mode = mode
        self.shiftState = shiftState
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.composingText = composingText
        self.pinyinScheme = pinyinScheme
        self.activePunctuation = activePunctuation
        self.currentTheme = theme
        self.lastFlickEnabled = flickEnabled
        hasConfiguredKeys = true

        // The letter rows are identical across all three QWERTY modes.
        if initial || shiftChanged || flickChanged {
            refreshLettersAndShift()
            if !initial && previousShiftState != .capsLock && shiftState == .capsLock {
                keyViews[shiftID]?.pulseIcon()
            }
        }
        if initial { refreshFixedKeys() }
        if initial || languageChanged {
            refreshLanguageKeys(animated: !initial && languageChanged && !themeChanged)
        }
        if initial || languageChanged || puncChanged { refreshPunctuationKey() }
        if initial || returnChanged { refreshReturnKey() }
        if themeChanged { setNeedsLayout() }
    }

    private func refreshLettersAndShift() {
        let keyRadius = CGFloat(currentTheme.qwertyCornerRadius)
        let isUppercase = (shiftState != .off)

        // Optical height compensation: lowercase letters sit 1.5pt larger than uppercase
        let letterFontSize: CGFloat = isUppercase ? 19.0 : 20.5

        let showsFlickHints = flickEnabled
        let offsetY: CGFloat = showsFlickHints ? 2.5 : 0

        for (rowIndex, row) in qwertySpecs.enumerated() {
            for (colIndex, spec) in row.enumerated() {
                guard let cap = keyViews[spec.id] else { continue }
                let main = isUppercase ? spec.letter.uppercased() : spec.letter
                var offsetX: CGFloat = 0
                if rowIndex == 1 {
                    if colIndex == 0 { offsetX = 5 }
                    else if colIndex == row.count - 1 { offsetX = -5 }
                }
                cap.configure(
                    title: main,
                    cornerHint: showsFlickHints ? spec.flickPunctuation : nil,
                    fontSize: letterFontSize,
                    opticalOffset: CGPoint(x: offsetX, y: offsetY),
                    cornerRadius: keyRadius,
                    theme: currentTheme
                )
            }
        }

        if let shiftCap = keyViews[shiftID] {
            let symbol = (shiftState == .capsLock) ? "capslock.fill" : (shiftState == .shifted ? "shift.fill" : "shift")
            shiftCap.configure(
                title: nil,
                sfSymbolName: symbol,
                symbolPointSize: 17,
                symbolWeight: .medium,
                cornerRadius: keyRadius,
                isFunction: true,
                isAccent: shiftState != .off,
                theme: currentTheme
            )
        }
    }

    private func refreshFixedKeys() {
        let keyRadius = CGFloat(currentTheme.qwertyCornerRadius)
        keyViews[deleteID]?.configure(
            title: nil,
            sfSymbolName: "delete.left",
            pressedSfSymbolName: "delete.left.fill",
            symbolPointSize: 17.5,
            symbolWeight: .medium,
            cornerRadius: keyRadius,
            isFunction: true,
            theme: currentTheme
        )
        keyViews[symID]?.configure(
            title: "123",
            fontSize: 14.5,
            cornerRadius: keyRadius,
            isFunction: true,
            theme: currentTheme
        )
    }

    private func refreshLanguageKeys(animated: Bool = false) {
        let isEn = mode == .english
        let keyRadius = CGFloat(currentTheme.qwertyCornerRadius)
        keyViews[spaceID]?.configure(
            title: isEn ? "space" : "空格",
            fontSize: 15,
            cornerRadius: keyRadius,
            isFunction: false,
            matchesLetters: true,
            theme: currentTheme
        )
        let configureLang: () -> Void = {
            self.keyViews[self.langID]?.configure(
                title: nil,
                attributedTitle: Self.makeLanguageToggleTitle(isEnglish: isEn, theme: self.currentTheme),
                cornerRadius: keyRadius,
                isFunction: true,
                theme: self.currentTheme
            )
        }
        if animated && !UIAccessibility.isReduceMotionEnabled, let langCap = keyViews[langID], langCap.window != nil {
            UIView.transition(
                with: langCap,
                duration: 0.09,
                options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                animations: configureLang
            )
        } else {
            configureLang()
        }
    }

    private func refreshPunctuationKey() {
        let isEn = (mode == .english)
        let keyRadius = CGFloat(currentTheme.qwertyCornerRadius)
        if let active = activePunctuation {
            let offset: CGPoint = (active == "，" || active == "。") ? CGPoint(x: 3.5, y: 0) : .zero
            keyViews[puncID]?.configure(
                title: active,
                cornerHint: nil,
                fontSize: 19,
                opticalOffset: offset,
                cornerRadius: keyRadius,
                isFunction: false,
                isAccent: false,
                theme: currentTheme
            )
        } else {
            keyViews[puncID]?.configure(
                title: isEn ? ",." : "，。",
                cornerHint: nil,
                fontSize: isEn ? 17 : 15.5,
                opticalOffset: isEn ? .zero : CGPoint(x: 2.5, y: 0),
                cornerRadius: keyRadius,
                isFunction: false,
                isAccent: false,
                theme: currentTheme
            )
        }
    }

    private func refreshReturnKey() {
        let appearance = ReturnKeyAppearance.resolve(
            returnKeyType: returnKeyType,
            isComposing: isComposing,
            isEnglish: mode == .english,
            compact: true
        )
        keyViews[returnID]?.configure(
            title: appearance.title,
            sfSymbolName: appearance.sfSymbolName,
            symbolPointSize: 17.5,
            symbolWeight: .medium,
            fontSize: appearance.fontSize,
            fontWeight: appearance.fontWeight,
            cornerRadius: CGFloat(currentTheme.qwertyCornerRadius),
            isFunction: true,
            isAccent: appearance.isAccent,
            animateAccentTransition: true,
            theme: currentTheme
        )
        keyViews[returnID]?.accessibilityLabel = appearance.accessibilityLabel
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 20, h > 20 else { return }

        hitRects.removeAll(keepingCapacity: true)

        if currentTheme.isSeamlessGrid {
            let rowH = h / 4
            let keyW10 = w / 10
            var y: CGFloat = 0

            // Row 0 (10 equal keys, zero gap)
            for (i, spec) in qwertySpecs[0].enumerated() {
                let x = CGFloat(i) * keyW10
                let nextX = (i == 9) ? w : CGFloat(i + 1) * keyW10
                let edges: SeamlessGridEdges = i < 9 ? [.right, .bottom] : [.bottom]
                place(id: spec.id, rect: CGRect(x: x, y: y, width: nextX - x, height: rowH), edges: edges)
            }
            y += rowH

            // Row 1 (9 keys spanning full width: A & L extend 0.5 key width to eliminate side gaps)
            homeRowBounds = CGRect(x: 0, y: y, width: w, height: rowH)
            let row1Units: [CGFloat] = [1.5, 1, 1, 1, 1, 1, 1, 1, 1.5]
            var cursorX: CGFloat = 0
            for (i, spec) in qwertySpecs[1].enumerated() {
                let nextX = (i == 8) ? w : cursorX + row1Units[i] * keyW10
                let edges: SeamlessGridEdges = i < 8 ? [.right, .bottom] : [.bottom]
                place(id: spec.id, rect: CGRect(x: cursorX, y: y, width: nextX - cursorX, height: rowH), edges: edges)
                cursorX = nextX
            }
            y += rowH

            // Row 2 (Shift 1.5 + 7 keys x 1.0 + Delete 1.5)
            let sideW = 1.5 * keyW10
            place(id: shiftID, rect: CGRect(x: 0, y: y, width: sideW, height: rowH), edges: [.right, .bottom])
            for (i, spec) in qwertySpecs[2].enumerated() {
                let x = sideW + CGFloat(i) * keyW10
                place(id: spec.id, rect: CGRect(x: x, y: y, width: keyW10, height: rowH), edges: [.right, .bottom])
            }
            place(id: deleteID, rect: CGRect(x: w - sideW, y: y, width: sideW, height: rowH), edges: [.bottom])
            y += rowH

            // Row 3 (123: 1.75 | 。: 1.25 | Space: 4.0 | 中/英: 1.25 | Return: 1.75)
            let row3H = h - y
            let symW = 1.75 * keyW10
            let innerW = 1.25 * keyW10
            let spaceW = 4.0 * keyW10
            place(id: symID, rect: CGRect(x: 0, y: y, width: symW, height: row3H), edges: [.right, .bottom])
            place(id: puncID, rect: CGRect(x: symW, y: y, width: innerW, height: row3H), edges: [.right, .bottom])
            place(id: spaceID, rect: CGRect(x: 3 * keyW10, y: y, width: spaceW, height: row3H), edges: [.right, .bottom])
            place(id: langID, rect: CGRect(x: 7 * keyW10, y: y, width: innerW, height: row3H), edges: [.right, .bottom])
            place(id: returnID, rect: CGRect(x: w - symW, y: y, width: symW, height: row3H), edges: [.bottom])
            return
        }

        let hGap: CGFloat = 5
        let vGap: CGFloat = 6
        let rowH = (h - vGap * 3) / 4

        var y: CGFloat = 0

        // Row 0 (10 keys)
        let keyW10 = (w - hGap * 9) / 10
        for (i, spec) in qwertySpecs[0].enumerated() {
            let rect = CGRect(x: CGFloat(i) * (keyW10 + hGap), y: y, width: keyW10, height: rowH)
            place(id: spec.id, rect: rect)
        }
        y += rowH + vGap

        // Row 1 (9 keys: S–K stay centered; A & L extend outward to the left/right edges for larger touch targets)
        let row1TotalW = keyW10 * 9 + hGap * 8
        let row1OffsetX = (w - row1TotalW) * 0.5
        homeRowBounds = CGRect(x: 0, y: y - vGap / 2, width: w, height: rowH + vGap)
        for (i, spec) in qwertySpecs[1].enumerated() {
            let rect: CGRect
            if i == 0 {
                rect = CGRect(x: 0, y: y, width: row1OffsetX + keyW10, height: rowH)
            } else if i == qwertySpecs[1].count - 1 {
                let x = row1OffsetX + CGFloat(i) * (keyW10 + hGap)
                rect = CGRect(x: x, y: y, width: w - x, height: rowH)
            } else {
                rect = CGRect(x: row1OffsetX + CGFloat(i) * (keyW10 + hGap), y: y, width: keyW10, height: rowH)
            }
            place(id: spec.id, rect: rect)
        }
        y += rowH + vGap

        // Row 2 (Shift + 7 keys + Delete)
        let sideW = max(42, (w - (keyW10 * 7 + hGap * 8)) * 0.5)
        place(id: shiftID, rect: CGRect(x: 0, y: y, width: sideW, height: rowH))
        let midStartX = sideW + hGap
        let midAvailW = w - sideW * 2 - hGap * 2
        let midKeyW = (midAvailW - hGap * 6) / 7
        for (i, spec) in qwertySpecs[2].enumerated() {
            let rect = CGRect(x: midStartX + CGFloat(i) * (midKeyW + hGap), y: y, width: midKeyW, height: rowH)
            place(id: spec.id, rect: rect)
        }
        place(id: deleteID, rect: CGRect(x: w - sideW, y: y, width: sideW, height: rowH))
        y += rowH + vGap

        // Row 3 (123 | ,/. | Space | 中/英 | Return)
        // The space bar spans the central four columns of the top row.
        let pitch = keyW10 + hGap
        let innerW = max(39, pitch * 1.25 - hGap)
        let outerW = 3 * pitch - innerW - 2 * hGap
        place(id: symID, rect: CGRect(x: 0, y: y, width: outerW, height: rowH))
        place(id: puncID, rect: CGRect(x: outerW + hGap, y: y, width: innerW, height: rowH))
        place(id: spaceID, rect: CGRect(x: 3 * pitch, y: y, width: 4 * pitch - hGap, height: rowH))
        place(id: langID, rect: CGRect(x: 7 * pitch, y: y, width: innerW, height: rowH))
        place(id: returnID, rect: CGRect(x: w - outerW, y: y, width: outerW, height: rowH))
    }

    private func place(id: String, rect: CGRect, edges: SeamlessGridEdges = []) {
        let aligned = KeyboardThemeResolver.pixelAlign(rect, scale: resolvedScale)
        if let cap = keyViews[id] {
            cap.setLayoutFrame(aligned)
            cap.seamlessGridEdges = edges
        }
        hitRects.append(KeyHitRect(id: id, x: aligned.minX, y: aligned.minY, width: aligned.width, height: aligned.height))
    }

    override func keyID(at point: CGPoint) -> String? {
        // Extend the indented row to the edges without shifting key centers used
        // for correction or enlarging the targets for intentional slides.
        if point.y >= homeRowBounds.minY, point.y < homeRowBounds.maxY {
            if point.x < homeRowBounds.minX { return qwertySpecs[1].first?.id }
            if point.x > homeRowBounds.maxX { return qwertySpecs[1].last?.id }
        }
        return super.keyID(at: point)
    }

    private func spec(for id: String) -> QwertyKeySpec? {
        for row in qwertySpecs {
            if let found = row.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    override func isTextControl(_ keyID: String) -> Bool {
        keyID == shiftID
    }

    override func allowsDirectionalLongPress(for keyID: String) -> Bool {
        false
    }

    override func popupLabelAfterCommit(for keyID: String, defaultLabel: String) -> String {
        if keyID == puncID, let active = activePunctuation {
            return active
        }
        return defaultLabel
    }

    override func preferredHitKeyIDs() -> Set<String> {
        guard !composingText.isEmpty else { return [] }
        switch mode {
        case .pinyin26 where !pinyinScheme.isDoublePinyin:
            return PinyinNextKeyPredictor.preferredKeyIDs(for: composingText)
        case .english:
            return EnglishNextKeyPredictor.preferredKeyIDs(for: composingText)
        default:
            return []
        }
    }

    override func guardedHitKeyIDs() -> Set<String> {
        var guarded: Set<String> = [returnID, langID, symID, shiftID]
        if !composingText.isEmpty {
            guarded.insert(spaceID)
            guarded.insert(deleteID)
        }
        return guarded
    }

    override func verticalThumbBias() -> Double {
        1.5
    }

    override func setSpaceTrackpadVisual(active: Bool, keyID: String) {
        guard keyID == spaceID, let cap = keyViews[spaceID] else { return }
        if active {
            cap.configure(
                title: "← 移动光标 →",
                fontSize: 13.5,
                fontWeight: .medium,
                cornerRadius: CGFloat(currentTheme.qwertyCornerRadius),
                isAccent: true,
                theme: currentTheme
            )
        } else {
            refreshLanguageKeys()
        }
        animateTrackpadFocus(active: active, spaceKeyID: keyID)
    }

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        if keyID == spaceID { return .space }
        if keyID == deleteID { return .delete }
        if keyID == puncID {
            let isEn = (mode == .english)
            return .character(primary: activePunctuation ?? (isEn ? "," : "，"), flickUp: nil)
        }
        if let spec = spec(for: keyID) {
            let label = (shiftState != .off) ? spec.letter.uppercased() : spec.letter
            return .character(primary: label, flickUp: flickEnabled ? spec.flickPunctuation : nil)
        }
        return .custom
    }

    override func executePrimaryAction(for keyID: String) {
        executePrimaryAction(for: keyID, touch: nil)
    }

    override func executePrimaryAction(for keyID: String, touch: LetterTouch?) {
        if keyID == puncID {
            actionDelegate?.layoutDidTapMultiTapPunctuation()
            return
        }
        if let spec = spec(for: keyID) {
            let out = (shiftState != .off) ? spec.letter.uppercased() : spec.letter
            actionDelegate?.layoutDidTapCharacter(out, isFlick: false, touch: touch)
            return
        }
        switch keyID {
        case shiftID:
            actionDelegate?.layoutDidToggleShift()
        case deleteID: actionDelegate?.layoutDidDeleteSingle()
        case symID: actionDelegate?.layoutDidTapOpenDrawer(.numbers)
        case langID: actionDelegate?.layoutDidToggleLanguage()
        case spaceID: actionDelegate?.layoutDidTapSpace()
        case returnID: actionDelegate?.layoutDidTapReturn()
        default: break
        }
    }
}
