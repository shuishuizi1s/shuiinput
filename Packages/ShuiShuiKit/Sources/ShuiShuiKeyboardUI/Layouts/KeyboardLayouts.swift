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
    func layoutDidMoveCursor(delta: Int)
    func layoutDidDeleteSingle()
    func layoutDidDeleteClearAll()
    func layoutDidTapReturn()
    func layoutDidTapOpenDrawer(_ drawer: TopBarDrawerKind)
    func layoutDidRequestMode(_ mode: InputMode)
    func layoutDidToggleShift()
    func layoutPopupHostView() -> UIView
}

public extension KeyboardLayoutActionDelegate {
    func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?) {
        layoutDidTapCharacter(text, isFlick: isFlick)
    }
}

private extension KeyGestureKind {
    var isTypingKey: Bool {
        switch self {
        case .character, .directionalCharacter, .space: return true
        case .delete, .custom: return false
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
    public var soundEnabled: Bool = false
    public var hasFullAccess: Bool = false

    let popupBubble = KeyPopupBubbleView()
    let haptic = HapticController()
    let hitTestEngine = HitTestBiasEngine()

    var keyViews: [String: KeyCapView] = [:]
    var hitRects: [KeyHitRect] = []
    var currentTheme: KeyboardThemeTokens = .light

    private final class KeyTouch {
        let sequenceNumber: Int
        var keyID: String
        var letterTouch: LetterTouch?
        let kind: KeyGestureKind
        let beganAt: TimeInterval
        let gesture = TouchGestureStateMachine()
        var committedOnPress = false
        var didRepeatDelete = false
        var repeatTimer: Timer?
        var longPressTimer: Timer?

        init(sequenceNumber: Int, keyID: String, kind: KeyGestureKind, beganAt: TimeInterval) {
            self.sequenceNumber = sequenceNumber
            self.keyID = keyID
            self.kind = kind
            self.beganAt = beganAt
        }
    }

    private var activeTouches: [ObjectIdentifier: KeyTouch] = [:]
    private var immediateBeganTimestamps: [ObjectIdentifier: TimeInterval] = [:]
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
        haptic.prepare()
        let immediateRecognizer = BaseTouchImmediateRecognizer(owner: self)
        addGestureRecognizer(immediateRecognizer)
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
            haptic.prepare()
        } else {
            cancelActiveTouches()
        }
    }

    func gestureKind(for keyID: String) -> KeyGestureKind { .custom }
    func isTextControl(_ keyID: String) -> Bool { false }
    func allowsDirectionalLongPress(for keyID: String) -> Bool { false }
    func commitsOnPress(for keyID: String, kind: KeyGestureKind) -> Bool {
        switch kind {
        case .character, .space, .delete, .custom: return true
        case .directionalCharacter: return false
        }
    }
    func popupLabelAfterCommit(for keyID: String, defaultLabel: String) -> String { defaultLabel }
    func executePrimaryAction(for keyID: String) {}
    func preferredHitKeyIDs() -> Set<String> { [] }

    var resolvedScale: CGFloat {
        let s = traitCollection.displayScale
        return s > 0 ? s : 3.0
    }

    private func letterTouch(for id: String, point: CGPoint) -> LetterTouch? {
        guard id.hasPrefix("qwerty."), let rect = hitRects.first(where: { $0.id == id }) else { return nil }
        return LetterTouch(x: (point.x - rect.midX) / (rect.width + 5),
                           y: (point.y - rect.midY) / (rect.height + 6))
    }

    func keyID(at point: CGPoint) -> String? {
        hitTestEngine.resolveKeyID(atX: point.x, y: point.y, in: hitRects, preferredKeyIDs: preferredHitKeyIDs())
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isHidden else { return }
        let unhandled = touches.filter { touch in
            immediateBeganTimestamps[ObjectIdentifier(touch)] != touch.timestamp
        }
        guard !unhandled.isEmpty else { return }
        processTouchesBegan(unhandled, with: event)
    }

    fileprivate func handleImmediateTouchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isHidden else { return }
        let owned = touches.filter { $0.view === self }
        guard !owned.isEmpty else { return }
        if immediateBeganTimestamps.count > 16 {
            let cutoff = ProcessInfo.processInfo.systemUptime - 2.0
            immediateBeganTimestamps = immediateBeganTimestamps.filter { $0.value >= cutoff }
        }
        for touch in owned {
            immediateBeganTimestamps[ObjectIdentifier(touch)] = touch.timestamp
        }
        processTouchesBegan(owned, with: event)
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
            let touchID = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            guard activeTouches[touchID] == nil,
                  let keyID = keyID(at: point) else { continue }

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
            let feedbackKind: KeyFeedbackKind = switch kind {
            case .delete: .delete
            case .custom: .modifier
            case .character, .directionalCharacter, .space: .character
            }
            haptic.triggerKeyTap(
                hapticsEnabled: hapticsEnabled,
                soundEnabled: soundEnabled,
                kind: feedbackKind,
                hasFullAccess: hasFullAccess
            )

            if commitsOnPress(for: keyID, kind: kind), pendingActions.firstTouchID == nil {
                // Zero-latency touch-down commit for letters, space, and punctuation.
                // Keep the key visually pressed until lift, never queuing a second commit or slide retarget.
                press.committedOnPress = true
                if case let .character(primary, _) = kind {
                    if let touch = press.letterTouch {
                        actionDelegate?.layoutDidTapCharacter(primary, isFlick: false, touch: touch)
                    } else {
                        executePrimaryAction(for: keyID)
                    }
                    popupTouchID = touchID
                    let label = popupLabelAfterCommit(for: keyID, defaultLabel: primary)
                    showPopup(label: label, for: keyID, isFlick: false)
                } else if kind == .delete {
                    actionDelegate?.layoutDidDeleteSingle()
                    scheduleDeleteRepeat(for: press, after: 0.30)
                } else {
                    executePrimaryAction(for: keyID)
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
        let unhandled = touches.filter { immediateBeganTimestamps[ObjectIdentifier($0)] == nil }
        guard !unhandled.isEmpty else { return }
        processTouchesMoved(unhandled, with: event)
    }

    private func processTouchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let touchID = ObjectIdentifier(touch)
            guard let press = activeTouches[touchID], !press.committedOnPress else { continue }
            let point = touch.location(in: self)
            var action = press.gesture.move(
                x: point.x,
                y: point.y,
                flickEnabled: flickEnabled,
                trackpadEnabled: trackpadEnabled
            )

            if action == .none,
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
                press.repeatTimer?.invalidate()
                press.repeatTimer = nil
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
        let unhandled = touches.filter { touch in
            let id = ObjectIdentifier(touch)
            if immediateBeganTimestamps[id] != nil {
                immediateBeganTimestamps.removeValue(forKey: id)
                return false
            }
            return true
        }
        guard !unhandled.isEmpty else { return }
        finishTouches(unhandled, cancelled: false)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let unhandled = touches.filter { touch in
            let id = ObjectIdentifier(touch)
            if immediateBeganTimestamps[id] != nil {
                immediateBeganTimestamps.removeValue(forKey: id)
                return false
            }
            return true
        }
        guard !unhandled.isEmpty else { return }
        finishTouches(unhandled, cancelled: true)
    }

    private func finishTouches(_ touches: Set<UITouch>, cancelled: Bool) {
        for touch in touches {
            finishTouch(ObjectIdentifier(touch), cancelled: cancelled)
        }
        deliverPendingActions()
    }

    private func finishTouch(_ touchID: ObjectIdentifier, cancelled: Bool) {
        guard let press = activeTouches.removeValue(forKey: touchID) else { return }
        press.repeatTimer?.invalidate()
        press.repeatTimer = nil
        press.longPressTimer?.invalidate()
        press.longPressTimer = nil
        if !activeTouches.values.contains(where: { $0.keyID == press.keyID }) {
            keyViews[press.keyID]?.isPressed = false
        }
        if popupTouchID == touchID {
            popupTouchID = nil
            popupBubble.hide()
        }

        if press.committedOnPress { return }
        if cancelled {
            pendingActions.cancel(press.sequenceNumber)
            return
        }
        let action = press.gesture.end()
        if action != .none && !press.didRepeatDelete {
            pendingActions.enqueue((press.keyID, action, press.letterTouch), for: press.sequenceNumber)
        }
        pendingActions.finish(press.sequenceNumber)
    }

    func cancelActiveTouches() {
        for press in activeTouches.values {
            press.repeatTimer?.invalidate()
            press.repeatTimer = nil
            press.longPressTimer?.invalidate()
            press.longPressTimer = nil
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
                if let touch, case let .character(primary, _) = gestureKind(for: keyID) {
                    actionDelegate?.layoutDidTapCharacter(primary, isFlick: false, touch: touch)
                } else {
                    executePrimaryAction(for: keyID)
                }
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
        startDeleteHoldIfNeeded()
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

    private func startDeleteHoldIfNeeded() {
        guard let firstID = pendingActions.firstTouchID,
              let press = activeTouches.values.first(where: { $0.sequenceNumber == firstID }),
              press.kind == .delete,
              !press.gesture.isDeleteSwipeTriggered,
              press.repeatTimer == nil else { return }
        let heldDuration = ProcessInfo.processInfo.systemUptime - press.beganAt
        scheduleDeleteRepeat(for: press, after: max(0, 0.34 - heldDuration))
    }

    private func scheduleDeleteRepeat(for press: KeyTouch, after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self, weak press] timer in
            Task { @MainActor in
                guard let self, let press, press.repeatTimer === timer else { return }
                press.didRepeatDelete = true
                self.actionDelegate?.layoutDidDeleteSingle()
                guard press.repeatTimer === timer else { return }
                let heldDuration = ProcessInfo.processInfo.systemUptime - press.beganAt
                let nextInterval = TouchGestureStateMachine.deleteRepeatInterval(heldDuration: heldDuration)
                self.scheduleDeleteRepeat(for: press, after: nextInterval)
            }
        }
        press.repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// Receives touch events at T=0ms before iOS's window-level `_UISystemGestureGateGestureRecognizer`
/// can delay or swallow idle edge/bottom-corner taps (e.g. Return, Delete, Shift, 123).
@MainActor
private final class BaseTouchImmediateRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var owner: BaseTouchKeyboardView?
    private var trackedTouches: Set<ObjectIdentifier> = []

    init(owner: BaseTouchKeyboardView) {
        self.owner = owner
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

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        for touch in touches where touch.view === owner {
            trackedTouches.insert(ObjectIdentifier(touch))
        }
        owner?.handleImmediateTouchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        owner?.handleImmediateTouchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        for touch in touches { trackedTouches.remove(ObjectIdentifier(touch)) }
        owner?.handleImmediateTouchesEnded(touches, with: event)
        if trackedTouches.isEmpty { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        for touch in touches { trackedTouches.remove(ObjectIdentifier(touch)) }
        owner?.handleImmediateTouchesCancelled(touches, with: event)
        if trackedTouches.isEmpty { state = .failed }
    }

    override func reset() {
        super.reset()
        trackedTouches.removeAll(keepingCapacity: true)
    }
}

// MARK: - iOS 26 Customized 5x4 T9 Layout

@MainActor
public final class T9KeyboardView: BaseTouchKeyboardView {
    private let cells = LayoutDefinitions.t9Cells
    private let pinyinSidebar = T9PinyinSidebarView()
    private var activePunctuation: String?
    private var isComposing: Bool = false
    private var pinyinCandidates: [T9SyllableCandidate] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        for cell in cells {
            let cap = KeyCapView(id: cell.id)
            addSubview(cap)
            keyViews[cell.id] = cap
        }
        pinyinSidebar.isHidden = true
        pinyinSidebar.onSelectSyllable = { [weak self] candidate in
            guard let self else { return }
            self.haptic.triggerKeyTap(
                hapticsEnabled: self.hapticsEnabled,
                soundEnabled: self.soundEnabled,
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
        theme: KeyboardThemeTokens
    ) {
        let themeChanged = currentTheme != theme
        let keyAppearanceChanged = themeChanged || self.activePunctuation != activePunctuation
            || self.isComposing != isComposing
        let candidatesChanged = self.pinyinCandidates != pinyinCandidates
        let wasShowingSidebar = shouldShowPinyinSidebar
        self.activePunctuation = activePunctuation
        self.isComposing = isComposing
        self.pinyinCandidates = pinyinCandidates
        self.currentTheme = theme

        let showSidebar = shouldShowPinyinSidebar
        let sidebarVisibilityChanged = wasShowingSidebar != showSidebar
        if sidebarVisibilityChanged || themeChanged {
            pinyinSidebar.isHidden = !showSidebar
            setNeedsLayout()
        }
        if showSidebar && (candidatesChanged || themeChanged || sidebarVisibilityChanged) {
            pinyinSidebar.update(candidates: pinyinCandidates, theme: currentTheme)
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
            var pressedSymbol: String?
            var symbolSize: CGFloat = 19
            var symbolWeight: UIImage.SymbolWeight = .regular
            var cornerHint: String?
            var isAccent = false
            var fontSize: CGFloat = 16.5
            var opticalOffset: CGPoint = .zero

            switch cell.action {
            case .multiTapPunctuation:
                if let active = activePunctuation {
                    title = active
                    isAccent = true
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
                symbolWeight = .regular
            case .returnKey:
                isAccent = isComposing
                symbolSize = 21
                symbolWeight = .medium
            case .openEmoji:
                cap.accessibilityLabel = "表情"
            case .segment:
                title = isComposing ? "分词" : "换行"
                fontSize = 14.5
            case .space:
                fontSize = 15.5
            default:
                if cell.col == 0 {
                    fontSize = 15
                }
            }

            cap.configure(
                title: title,
                attributedTitle: attributedTitle,
                sfSymbolName: cell.sfSymbolName,
                pressedSfSymbolName: pressedSymbol,
                symbolPointSize: symbolSize,
                symbolWeight: symbolWeight,
                cornerHint: cornerHint,
                fontSize: fontSize,
                fontWeight: .regular,
                opticalOffset: opticalOffset,
                cornerRadius: t9Radius,
                isFunction: cell.isFunctionStyle,
                isAccent: isAccent,
                theme: currentTheme
            )
        }
    }

    private func makeOpticalPunctuationTitle(theme: KeyboardThemeTokens) -> NSAttributedString {
        let font = UIFont.systemFont(ofSize: 16, weight: .regular)
        let color = UIColor(theme.primaryText)
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: ",", attributes: [.font: font, .foregroundColor: color, .kern: 0.8]))
        // Negative kern compensates for full-width Chinese period's built-in trailing em whitespace
        result.append(NSAttributedString(string: "。", attributes: [.font: font, .foregroundColor: color, .kern: -5.5]))
        result.append(NSAttributedString(string: "?!", attributes: [.font: font, .foregroundColor: color, .kern: 0.7]))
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
        let grid = KeyboardGrid(size: bounds.size, scale: resolvedScale, gap: isSeamless ? 0 : KeyboardGrid.gap)
        pinyinSidebar.frame = grid.frame(row: 0, col: 0, rowSpan: 4)

        let showSidebar = shouldShowPinyinSidebar
        hitRects.removeAll(keepingCapacity: true)
        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            let rect = grid.frame(row: cell.row, col: cell.col, rowSpan: cell.rowSpan, colSpan: cell.colSpan)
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

    override func isTextControl(_ keyID: String) -> Bool {
        keyID == "t9.ret" || keyID == "t9.seg"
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
        false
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
            return .character(primary: activePunctuation ?? "，", flickUp: nil)
        case let .digit(_, label):
            return .character(primary: label, flickUp: nil)
        default: return .custom
        }
    }

    override func executePrimaryAction(for keyID: String) {
        guard let cell = cells.first(where: { $0.id == keyID }) else { return }
        switch cell.action {
        case .openNumbers: actionDelegate?.layoutDidTapOpenDrawer(.numbers)
        case .openSymbols: actionDelegate?.layoutDidTapOpenDrawer(.symbols)
        case .switchToEnglish: actionDelegate?.layoutDidRequestMode(.english)
        case .openEmoji: actionDelegate?.layoutDidTapOpenDrawer(.emoji)
        case .multiTapPunctuation: actionDelegate?.layoutDidTapMultiTapPunctuation()
        case let .digit(d, _): actionDelegate?.layoutDidTapCharacter(d, isFlick: false)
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
    private var mode: InputMode = .pinyin26
    private var shiftState: EnglishShiftState = .off
    private var isComposing: Bool = false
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
                let v = KeyCapView(id: spec.id)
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

    public func updateState(
        mode: InputMode,
        shiftState: EnglishShiftState,
        isComposing: Bool,
        activePunctuation: String? = nil,
        theme: KeyboardThemeTokens
    ) {
        let themeChanged = currentTheme != theme
        let needsFullRefresh = self.mode != mode || self.shiftState != shiftState
            || themeChanged
        let puncChanged = self.activePunctuation != activePunctuation
        guard needsFullRefresh || self.isComposing != isComposing || puncChanged else { return }
        if self.mode != mode { cancelActiveTouches() }
        self.mode = mode
        self.shiftState = shiftState
        self.isComposing = isComposing
        self.activePunctuation = activePunctuation
        self.currentTheme = theme
        if needsFullRefresh {
            refreshKeys()
        } else if puncChanged {
            refreshPunctuationKey()
        }
        refreshReturnKey()
        if themeChanged { setNeedsLayout() }
    }

    private func refreshKeys() {
        let isEn = (mode == .english)
        let keyRadius = CGFloat(currentTheme.qwertyCornerRadius)
        let isUppercase = (shiftState != .off)

        // Optical height compensation: lowercase letters sit 1.5pt larger than uppercase
        let letterFontSize: CGFloat = isUppercase ? 19.0 : 20.5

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
                    cornerHint: nil,
                    fontSize: letterFontSize,
                    opticalOffset: CGPoint(x: offsetX, y: 0),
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

        keyViews[deleteID]?.configure(
            title: nil,
            sfSymbolName: "delete.left",
            pressedSfSymbolName: "delete.left.fill",
            symbolPointSize: 17.5,
            symbolWeight: .regular,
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
        refreshPunctuationKey()
        keyViews[spaceID]?.configure(
            title: isEn ? "space" : "空格",
            fontSize: 15,
            cornerRadius: keyRadius,
            isFunction: false,
            theme: currentTheme
        )
        keyViews[langID]?.configure(
            title: nil,
            attributedTitle: makeLanguageToggleTitle(isEnglish: isEn, theme: currentTheme),
            cornerRadius: keyRadius,
            isFunction: true,
            theme: currentTheme
        )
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
                isAccent: true,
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
        keyViews[returnID]?.configure(
            title: nil,
            sfSymbolName: "return",
            symbolPointSize: 17.5,
            symbolWeight: .medium,
            cornerRadius: CGFloat(currentTheme.qwertyCornerRadius),
            isFunction: true,
            isAccent: isComposing,
            theme: currentTheme
        )
    }

    private func makeLanguageToggleTitle(isEnglish: Bool, theme: KeyboardThemeTokens) -> NSAttributedString {
        let primaryColor = UIColor(theme.primaryText)
        let mutedColor = UIColor(theme.secondaryText)
        let activeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: primaryColor
        ]
        let inactiveAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: mutedColor
        ]
        let slashAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: mutedColor.withAlphaComponent(0.65)
        ]
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: "中", attributes: isEnglish ? inactiveAttrs : activeAttrs))
        result.append(NSAttributedString(string: "/", attributes: slashAttrs))
        result.append(NSAttributedString(string: "英", attributes: isEnglish ? activeAttrs : inactiveAttrs))
        return result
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
        keyID == shiftID || keyID == returnID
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

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        if keyID == spaceID { return .space }
        if keyID == deleteID { return .delete }
        if keyID == puncID {
            let isEn = (mode == .english)
            return .character(primary: activePunctuation ?? (isEn ? "," : "，"), flickUp: nil)
        }
        if let spec = spec(for: keyID) {
            let label = (shiftState != .off) ? spec.letter.uppercased() : spec.letter
            return .character(primary: label, flickUp: nil)
        }
        return .custom
    }

    override func executePrimaryAction(for keyID: String) {
        if keyID == puncID {
            actionDelegate?.layoutDidTapMultiTapPunctuation()
            return
        }
        if let spec = spec(for: keyID) {
            let out = (shiftState != .off) ? spec.letter.uppercased() : spec.letter
            actionDelegate?.layoutDidTapCharacter(out, isFlick: false)
            return
        }
        switch keyID {
        case shiftID:
            actionDelegate?.layoutDidToggleShift()
        case deleteID: actionDelegate?.layoutDidDeleteSingle()
        case symID: actionDelegate?.layoutDidTapOpenDrawer(.numbers)
        case langID: actionDelegate?.layoutDidRequestMode(mode == .english ? .pinyin26 : .english)
        case spaceID: actionDelegate?.layoutDidTapSpace()
        case returnID: actionDelegate?.layoutDidTapReturn()
        default: break
        }
    }
}
