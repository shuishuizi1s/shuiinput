import UIKit
import ShuiShuiLogic

public enum TopBarDrawerKind: Equatable {
    case candidates
    case clipboard
    case phrases
    case symbols
    case emoji
    case numbers
    case quickSettings
}

@MainActor
public protocol TopBarViewDelegate: AnyObject {
    func topBarDidDismissPredictions()
    func topBarDidSelectMode(_ mode: InputMode)
    func topBarDidToggleDrawer(_ drawer: TopBarDrawerKind)
    func topBarDidTapDismissKeyboard()
    func topBarDidSelectCandidate(at index: Int)
    func topBarDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect)
    func topBarDidTapUndoClear()
    func topBarDidDismissUndoClear()
    func topBarDidTapVerificationCode(_ code: String)
    func topBarDidDismissVerificationCode()
    func topBarDidTapT9PreeditSegment(at index: Int)
}

public extension TopBarViewDelegate {
    func topBarDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect) {}
    func topBarDidTapUndoClear() {}
    func topBarDidDismissUndoClear() {}
    func topBarDidTapVerificationCode(_ code: String) {}
    func topBarDidDismissVerificationCode() {}
    func topBarDidTapT9PreeditSegment(at index: Int) {}
}

@MainActor
public final class TopBarView: UIView {
    public weak var delegate: TopBarViewDelegate? {
        didSet { switcher.delegate = delegate }
    }

    private let toolbar = UIView()
    private let switcher = ModeSwitcherView()
    private var enabledModes = InputMode.allCases
    private let clipboardButton = TopBarSquircleButton()
    private let phraseButton = TopBarSquircleButton()
    private let settingsButton = TopBarSquircleButton()
    private let dismissButton = TopBarSquircleButton()

    private let candidateContainer = UIView()
    private let preeditLabel = UILabel()
    private let preeditSegmentScrollView = UIScrollView()
    private var preeditSegmentButtons: [UIButton] = []
    private var t9PreeditSegments: [T9PreeditSegment] = []
    private let collectionMaskContainer = UIView()
    private let collectionFadeMask = CAGradientLayer()
    private let collectionView: UICollectionView
    let firstCandidateUnderline = TopBarSelectionView()
    private var lastUnderlineTargetFrame: CGRect?
    let firstCandidatePill = UIView()
    private var lastPillTargetFrame: CGRect?
    private let expandButton = UIButton(type: .custom)
    private let undoContainer = UIView()
    private let undoActionButton = UIButton(type: .custom)
    private let undoIconView = UIImageView()
    private let undoTitleLabel = UILabel()
    private let undoPreviewLabel = UILabel()
    private let undoDismissButton = UIButton(type: .custom)
    private let undoDivider = CALayer()
    private let otpContainer = UIView()
    private let otpActionButton = UIButton(type: .custom)
    private let otpIconView = UIImageView()
    private let otpCodeLabel = UILabel()
    private let otpSourceLabel = UILabel()
    private let otpDismissButton = UIButton(type: .custom)
    private let otpDivider = CALayer()
    private var currentVerificationCode: SMSVerificationCode?
    private let bottomHairline = CALayer()
    private let expandDivider = CALayer()
    private var lastCandidateRowHeight: CGFloat = 0
    private var undoDismissGeneration: UInt64 = 0
    private var otpDismissGeneration: UInt64 = 0

    private var predicting = false
    var acceptsSuggestions: Bool {
        candidateContainer.isHidden || (!collectionView.isTracking && !collectionView.isDecelerating && collectionView.contentOffset.x <= 0)
    }

    var displayedCandidates: [Candidate] { candidates }

    var visibleCandidateCount: Int {
        guard !candidateContainer.isHidden, !candidateWidths.isEmpty else { return 0 }
        let viewportWidth = collectionView.bounds.width
        guard viewportWidth > 0 else { return candidateWidths.count }
        let spacing: CGFloat = 4
        var used: CGFloat = 0
        var count = 0
        for width in candidateWidths {
            let next = count == 0 ? width : used + spacing + width
            used = next
            count += 1
            if used >= viewportWidth { break }
        }
        return count
    }

    private var candidates: [Candidate] = []
    private var pinnedTexts: Set<String> = []
    private var candidateWidths: [CGFloat] = []
    private var candidateFontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize)
    private var currentTheme: KeyboardThemeTokens = .light
    private var currentMode: InputMode = .t9
    private var activeDrawer: TopBarDrawerKind?

    private static let expandSymbolConfig = UIImage.SymbolConfiguration(pointSize: 17.5, weight: .medium)
    private static let undoSymbolConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)

    public override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        self.collectionView = CandidateStripView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: frame)
        setupToolbar()
        setupCandidateBar()
        setupUndoBar()
        setupOTPBar()
        bottomHairline.isHidden = true
        layer.addSublayer(bottomHairline)
        apply(theme: .light)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupToolbar() {
        addSubview(toolbar)
        toolbar.addSubview(switcher)

        clipboardButton.installKeyboardPress { [weak self] in self?.handleClipboardTap() }
        phraseButton.installKeyboardPress { [weak self] in self?.handlePhraseTap() }
        settingsButton.installKeyboardPress { [weak self] in self?.handleSettingsTap() }
        dismissButton.installKeyboardPress { [weak self] in self?.handleDismissTap() }

        clipboardButton.accessibilityLabel = "剪贴板"
        phraseButton.accessibilityLabel = "常用短语"
        settingsButton.accessibilityLabel = "快捷设置"
        dismissButton.accessibilityLabel = "收起键盘"
        for button in [clipboardButton, phraseButton, settingsButton, dismissButton] {
            toolbar.addSubview(button)
        }
    }

    private func setupCandidateBar() {
        candidateContainer.isHidden = true
        addSubview(candidateContainer)

        preeditLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        preeditLabel.adjustsFontSizeToFitWidth = false
        preeditLabel.lineBreakMode = .byTruncatingHead
        preeditLabel.textAlignment = .left
        candidateContainer.addSubview(preeditLabel)

        preeditSegmentScrollView.isHidden = true
        preeditSegmentScrollView.showsHorizontalScrollIndicator = false
        preeditSegmentScrollView.showsVerticalScrollIndicator = false
        preeditSegmentScrollView.delaysContentTouches = false
        preeditSegmentScrollView.backgroundColor = .clear
        candidateContainer.addSubview(preeditSegmentScrollView)

        collectionFadeMask.colors = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor
        ]
        collectionFadeMask.locations = [0.0, 0.94, 1.0]
        collectionFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        collectionFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        collectionMaskContainer.layer.mask = collectionFadeMask
        candidateContainer.addSubview(collectionMaskContainer)

        collectionView.backgroundColor = .clear
        collectionView.isPrefetchingEnabled = false
        collectionView.delaysContentTouches = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 14)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(CandidateChipCell.self, forCellWithReuseIdentifier: CandidateChipCell.reuseID)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleCandidateLongPress(_:)))
        longPress.minimumPressDuration = 0.36
        collectionView.addGestureRecognizer(longPress)
        collectionMaskContainer.addSubview(collectionView)

        firstCandidatePill.isUserInteractionEnabled = false
        firstCandidatePill.layer.cornerCurve = .continuous
        firstCandidatePill.layer.cornerRadius = 10
        firstCandidatePill.layer.zPosition = -1
        firstCandidatePill.isHidden = true
        collectionView.insertSubview(firstCandidatePill, at: 0)

        firstCandidateUnderline.isUserInteractionEnabled = false
        firstCandidateUnderline.layer.cornerCurve = .continuous
        firstCandidateUnderline.layer.zPosition = 10
        firstCandidateUnderline.isHidden = true
        collectionView.addSubview(firstCandidateUnderline)

        expandButton.setPreferredSymbolConfiguration(Self.expandSymbolConfig, forImageIn: .normal)
        expandButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        expandButton.layer.cornerCurve = .continuous
        expandButton.installKeyboardPress { [weak self] in self?.handleExpandTap() }
        candidateContainer.addSubview(expandButton)

        expandDivider.isHidden = true
        candidateContainer.layer.addSublayer(expandDivider)
    }

    private func setupUndoBar() {
        undoContainer.isHidden = true
        addSubview(undoContainer)

        undoActionButton.layer.cornerCurve = .continuous
        undoActionButton.accessibilityLabel = "撤回清空"
        undoActionButton.installKeyboardPress { [weak self] in self?.delegate?.topBarDidTapUndoClear() }
        undoContainer.addSubview(undoActionButton)

        undoIconView.image = UIImage(systemName: "arrow.uturn.backward", withConfiguration: Self.undoSymbolConfig)
        undoIconView.contentMode = .scaleAspectFit
        undoIconView.isUserInteractionEnabled = false
        undoActionButton.addSubview(undoIconView)

        undoTitleLabel.text = "撤回"
        undoTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        undoTitleLabel.isUserInteractionEnabled = false
        undoActionButton.addSubview(undoTitleLabel)

        undoPreviewLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        undoPreviewLabel.lineBreakMode = .byTruncatingTail
        undoPreviewLabel.isUserInteractionEnabled = false
        undoActionButton.addSubview(undoPreviewLabel)

        undoDismissButton.setPreferredSymbolConfiguration(Self.expandSymbolConfig, forImageIn: .normal)
        undoDismissButton.setImage(UIImage(systemName: "xmark", withConfiguration: Self.expandSymbolConfig), for: .normal)
        undoDismissButton.layer.cornerCurve = .continuous
        undoDismissButton.accessibilityLabel = "关闭撤回"
        undoDismissButton.installKeyboardPress { [weak self] in self?.delegate?.topBarDidDismissUndoClear() }
        undoContainer.addSubview(undoDismissButton)

        undoDivider.isHidden = true
        undoContainer.layer.addSublayer(undoDivider)
    }

    private func setupOTPBar() {
        otpContainer.isHidden = true
        addSubview(otpContainer)

        otpActionButton.layer.cornerCurve = .continuous
        otpActionButton.installKeyboardPress { [weak self] in
            guard let code = self?.currentVerificationCode?.code else { return }
            self?.delegate?.topBarDidTapVerificationCode(code)
        }
        otpContainer.addSubview(otpActionButton)

        otpIconView.image = UIImage(systemName: "message.badge.filled.fill", withConfiguration: Self.undoSymbolConfig)
            ?? UIImage(systemName: "message.fill", withConfiguration: Self.undoSymbolConfig)
        otpIconView.contentMode = .scaleAspectFit
        otpIconView.isUserInteractionEnabled = false
        otpActionButton.addSubview(otpIconView)

        otpCodeLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .bold)
        otpCodeLabel.isUserInteractionEnabled = false
        otpActionButton.addSubview(otpCodeLabel)

        otpSourceLabel.font = .systemFont(ofSize: 13, weight: .regular)
        otpSourceLabel.lineBreakMode = .byTruncatingTail
        otpSourceLabel.isUserInteractionEnabled = false
        otpActionButton.addSubview(otpSourceLabel)

        otpDismissButton.setPreferredSymbolConfiguration(Self.expandSymbolConfig, forImageIn: .normal)
        otpDismissButton.setImage(UIImage(systemName: "xmark", withConfiguration: Self.expandSymbolConfig), for: .normal)
        otpDismissButton.layer.cornerCurve = .continuous
        otpDismissButton.accessibilityLabel = "忽略验证码"
        otpDismissButton.installKeyboardPress { [weak self] in self?.delegate?.topBarDidDismissVerificationCode() }
        otpContainer.addSubview(otpDismissButton)

        otpDivider.isHidden = true
        otpContainer.layer.addSublayer(otpDivider)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let w = bounds.width
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let px = scale >= 3.0 ? (2.0 / scale) : (1.0 / scale)
        let isSeamless = currentTheme.isSeamlessGrid

        toolbar.bounds = bounds
        toolbar.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let icons = [clipboardButton, phraseButton, settingsButton, dismissButton]

        if isSeamless {
            let baseSwitcherW = CGFloat(max(1, enabledModes.count)) * 48 + 4
            let baseIconW: CGFloat = 44
            let totalIconsW = CGFloat(icons.count) * baseIconW + 4
            let fit = min(1, max(0.75, w / max(1, baseSwitcherW + totalIconsW + 8)))
            let switcherW = baseSwitcherW * fit
            let iconW = baseIconW * fit

            switcher.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: 0, width: switcherW, height: h), scale: scale)

            var rightCursor = w - 4
            for button in icons.reversed() {
                rightCursor -= iconW
                button.frame = KeyboardThemeResolver.pixelAlign(
                    CGRect(x: rightCursor, y: 0, width: iconW, height: h), scale: scale)
            }
        } else {
            let rowItemH: CGFloat = 40
            let rowItemY = KeyboardThemeResolver.pixelAlign((h - rowItemH) * 0.5, scale: scale)
            let edgeInset: CGFloat = 2
            let iconGap: CGFloat = 6
            let baseIconW: CGFloat = 40
            let baseSwitcherW = CGFloat(max(1, enabledModes.count)) * 44 + 6
            let totalIconsW = CGFloat(icons.count) * baseIconW + CGFloat(icons.count - 1) * iconGap
            let preferredTotal = baseSwitcherW + totalIconsW + 10 + edgeInset * 2
            let fit = min(1, max(0.75, w / max(1, preferredTotal)))

            let switcherW = baseSwitcherW * fit
            let iconW = baseIconW * fit
            let gap = iconGap * fit

            switcher.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: edgeInset, y: 0, width: switcherW, height: h), scale: scale)

            var rightCursor = w - edgeInset
            for button in icons.reversed() {
                rightCursor -= iconW
                button.frame = KeyboardThemeResolver.pixelAlign(
                    CGRect(x: rightCursor, y: rowItemY, width: iconW, height: rowItemH), scale: scale)
                rightCursor -= gap
            }
        }

        // Split actual gaps at their midpoints and extend the outermost
        // button to the toolbar edge. Only the artwork layout varies by theme.
        let switcherIconMid = (switcher.frame.maxX + icons[0].frame.minX) * 0.5
        switcher.hitTestEdgeInsets = UIEdgeInsets(
            top: -switcher.frame.minY - 6,
            left: -switcher.frame.minX - 8,
            bottom: switcher.frame.maxY - h - 4,
            right: switcher.frame.maxX - switcherIconMid
        )
        for (index, button) in icons.enumerated() {
            let frame = button.frame
            let next = index + 1
            let right = next < icons.count ? (frame.maxX + icons[next].frame.minX) * 0.5 : w + 8
            let left = index > 0
                ? (icons[index - 1].frame.maxX + frame.minX) * 0.5
                : switcherIconMid
            button.hitTestEdgeInsets = UIEdgeInsets(
                top: -frame.minY - 6, left: left - frame.minX,
                bottom: frame.maxY - h - 4, right: frame.maxX - right
            )
        }

        // Use a compact dual-row layout (preedit above candidates) without shifting keyboard keys.
        candidateContainer.bounds = bounds
        candidateContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let expandW: CGFloat = isSeamless ? 42 : 36
        let useInteractiveSegments = !t9PreeditSegments.isEmpty
        let preeditTextEmpty = !useInteractiveSegments && (preeditLabel.text?.isEmpty != false)
        preeditLabel.isHidden = preeditTextEmpty || useInteractiveSegments
        preeditSegmentScrollView.isHidden = !useInteractiveSegments

        let preeditRowH: CGFloat = preeditTextEmpty ? 0 : min(19, floor(h * 0.34))
        let candY = preeditRowH
        let candH = max(0, h - candY)

        if !preeditTextEmpty {
            let preeditInsetX: CGFloat = isSeamless ? 10 : 8
            let preeditFrame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: preeditInsetX, y: 2, width: max(0, w - preeditInsetX * 2), height: max(0, preeditRowH - 2)),
                scale: scale)
            preeditLabel.frame = preeditFrame
            preeditSegmentScrollView.frame = preeditFrame
            if useInteractiveSegments {
                layoutPreeditSegments(height: preeditFrame.height)
            }
        } else {
            preeditLabel.frame = .zero
            preeditSegmentScrollView.frame = .zero
        }

        if isSeamless {
            expandButton.frame = CGRect(x: w - expandW, y: candY, width: expandW, height: candH)
        } else {
            let btnH = max(28, min(36, candH - 4))
            let btnY = candY + (candH - btnH) * 0.5
            expandButton.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: w - expandW - 2, y: btnY, width: expandW, height: btnH),
                scale: scale
            )
        }
        let cvW = max(0, expandButton.frame.minX - (isSeamless ? 0 : 4))
        collectionMaskContainer.frame = CGRect(x: 0, y: candY, width: cvW, height: candH)
        collectionView.frame = collectionMaskContainer.bounds
        let rowHeightChanged = abs(lastCandidateRowHeight - candH) > 0.5
        if rowHeightChanged {
            lastCandidateRowHeight = candH
            collectionView.collectionViewLayout.invalidateLayout()
        }
        let activeIndicatorMissingWidth = currentTheme.isSeamlessGrid
            ? firstCandidateUnderline.bounds.width == 0
            : firstCandidatePill.bounds.width == 0
        if rowHeightChanged || activeIndicatorMissingWidth {
            updateFirstCandidateIndicator(animated: false)
        }

        undoContainer.bounds = bounds
        undoContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        undoDismissButton.frame = CGRect(x: w - expandW, y: 0, width: expandW, height: h)
        let undoActionW = max(0, undoDismissButton.frame.minX)
        undoActionButton.frame = CGRect(x: 0, y: 0, width: undoActionW, height: h)
        let undoInsetX: CGFloat = isSeamless ? 12 : 8
        let iconSize: CGFloat = 15
        let titleW = ceil(undoTitleLabel.intrinsicContentSize.width)
        undoIconView.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: undoInsetX, y: (h - iconSize) * 0.5, width: iconSize, height: iconSize), scale: scale)
        let titleX = undoIconView.frame.maxX + 5
        undoTitleLabel.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: titleX, y: 0, width: titleW, height: h), scale: scale)
        let previewX = undoTitleLabel.frame.maxX + 10
        let previewW = max(0, undoActionW - previewX - 10)
        undoPreviewLabel.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: previewX, y: 0, width: previewW, height: h), scale: scale)

        otpContainer.bounds = bounds
        otpContainer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        otpDismissButton.frame = CGRect(x: w - expandW, y: 0, width: expandW, height: h)
        let otpActionW = max(0, otpDismissButton.frame.minX)
        otpActionButton.frame = CGRect(x: 0, y: 0, width: otpActionW, height: h)
        let otpIconSize: CGFloat = 16
        otpIconView.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: undoInsetX, y: (h - otpIconSize) * 0.5, width: otpIconSize, height: otpIconSize), scale: scale)
        let codeW = ceil(otpCodeLabel.intrinsicContentSize.width)
        let codeX = otpIconView.frame.maxX + 8
        otpCodeLabel.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: codeX, y: 0, width: codeW, height: h), scale: scale)
        let sourceX = otpCodeLabel.frame.maxX + 10
        let sourceW = max(0, otpActionW - sourceX - 10)
        otpSourceLabel.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: sourceX, y: 0, width: sourceW, height: h), scale: scale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        collectionFadeMask.frame = collectionMaskContainer.bounds
        bottomHairline.isHidden = !isSeamless
        if isSeamless {
            bottomHairline.frame = CGRect(x: 0, y: max(0, h - px), width: w, height: px)
            expandDivider.isHidden = false
            expandDivider.frame = CGRect(x: expandButton.frame.minX, y: candY, width: px, height: candH)
            undoDivider.isHidden = false
            undoDivider.frame = CGRect(x: undoDismissButton.frame.minX, y: 0, width: px, height: h)
            otpDivider.isHidden = false
            otpDivider.frame = CGRect(x: otpDismissButton.frame.minX, y: 0, width: px, height: h)
        } else {
            expandDivider.isHidden = true
            undoDivider.isHidden = true
            otpDivider.isHidden = true
        }
        CATransaction.commit()
    }

    public func update(
        mode: InputMode,
        enabledModes: [InputMode] = InputMode.allCases,
        composition: CompositionState,
        items: [Candidate],
        predicting: Bool,
        activeDrawer: TopBarDrawerKind?,
        theme: KeyboardThemeTokens,
        candidateFontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize),
        animateModeChange: Bool = false,
        animateCloudArrival: Bool = false,
        undoClearPreview: String? = nil,
        verificationCode: SMSVerificationCode? = nil,
        pinnedTexts: Set<String> = [],
        t9PreeditSegments: [T9PreeditSegment] = []
    ) {
        let modeChanged = currentMode != mode
        let enabledModesChanged = self.enabledModes != enabledModes
        let drawerChanged = self.activeDrawer != activeDrawer
        let fontSizeChanged = abs(self.candidateFontSize - candidateFontSize) > 0.01
        let themeChanged = currentTheme != theme
        let wasShowingToolbar = !toolbar.isHidden
        let wasShowingCandidates = !candidateContainer.isHidden
        let wasShowingUndo = !undoContainer.isHidden && undoContainer.alpha > 0.01
        let wasShowingOTP = !otpContainer.isHidden && otpContainer.alpha > 0.01
        let otpChanged = currentVerificationCode != verificationCode
        let wasPreeditEmpty = t9PreeditSegments.isEmpty && (preeditLabel.text?.isEmpty != false)
        let prevInteractiveSegments = self.t9PreeditSegments
        let actionChanged = candidateContainer.isHidden || self.predicting != predicting
            || self.activeDrawer != activeDrawer
        self.currentMode = mode
        self.enabledModes = enabledModes
        self.activeDrawer = activeDrawer
        self.candidateFontSize = candidateFontSize
        self.currentVerificationCode = verificationCode

        self.predicting = predicting
        let showCandidates = composition.isComposing || (predicting && !items.isEmpty)
        let showUndo = !showCandidates && (undoClearPreview?.isEmpty == false)
        let showOTP = !showCandidates && !showUndo && activeDrawer == nil && (verificationCode != nil)
        let showToolbar = !showCandidates && !showUndo && !showOTP
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let canAnimateBoundary = !themeChanged && !reduceMotion && window != nil

        toolbar.isHidden = !showToolbar
        candidateContainer.isHidden = !showCandidates
        if showUndo {
            undoDismissGeneration &+= 1
            undoContainer.isHidden = false
        }
        if showOTP {
            otpDismissGeneration &+= 1
            otpContainer.isHidden = false
        }
        if showUndo, let preview = undoClearPreview {
            let singleLine = preview.replacingOccurrences(of: "\n", with: " ")
            if undoPreviewLabel.text != singleLine {
                undoPreviewLabel.text = singleLine
            }
        }
        if showOTP, let otp = verificationCode {
            if otpCodeLabel.text != otp.code {
                otpCodeLabel.text = otp.code
            }
            let sourceText = otp.source.map { "来自 \($0)" } ?? "验证码"
            if otpSourceLabel.text != sourceText {
                otpSourceLabel.text = sourceText
            }
            otpActionButton.accessibilityLabel = "填入验证码 \(otp.code)"
        }
        if themeChanged {
            apply(theme: theme)
        } else {
            if modeChanged || enabledModesChanged {
                switcher.update(mode: mode, enabled: enabledModes, theme: theme, animated: animateModeChange && !enabledModesChanged)
            }
            if drawerChanged { updateDrawerButtons(theme: theme) }
        }

        var preeditEmptinessChanged = false
        if showCandidates {
            let nextSegments = (!predicting && mode == .t9) ? t9PreeditSegments : []
            let nextPreedit = predicting ? "" : composition.preedit
            if preeditLabel.text != nextPreedit {
                preeditLabel.text = nextPreedit
            }
            let segmentsChanged = prevInteractiveSegments != nextSegments || themeChanged
            self.t9PreeditSegments = nextSegments
            if segmentsChanged {
                updatePreeditSegments(
                    previous: prevInteractiveSegments,
                    animated: wasShowingCandidates && !themeChanged && !reduceMotion
                )
            }
            let isNowEmpty = nextSegments.isEmpty && nextPreedit.isEmpty
            preeditEmptinessChanged = wasPreeditEmpty != isNowEmpty || (prevInteractiveSegments.isEmpty != nextSegments.isEmpty)
            let pinnedChanged = self.pinnedTexts != pinnedTexts
            self.pinnedTexts = pinnedTexts
            updateCandidateStrip(
                items,
                forceReconfigure: fontSizeChanged || pinnedChanged,
                animateIndicator: wasShowingCandidates && !themeChanged && !fontSizeChanged,
                animateCloudArrival: animateCloudArrival && wasShowingCandidates && !themeChanged
            )
            if actionChanged {
                let chevron = predicting ? "xmark" : (activeDrawer == .candidates ? "chevron.up" : "chevron.down")
                expandButton.accessibilityLabel = predicting ? "关闭联想" : (activeDrawer == .candidates ? "收起候选" : "展开候选")
                expandButton.setImage(UIImage(systemName: chevron, withConfiguration: Self.expandSymbolConfig), for: .normal)
            }
        } else {
            updateFirstCandidateIndicator(animated: false)
        }

        if themeChanged || enabledModesChanged || drawerChanged || wasShowingCandidates != showCandidates || wasShowingUndo != showUndo || wasShowingOTP != showOTP || otpChanged || preeditEmptinessChanged {
            setNeedsLayout()
        }

        // #1 Restrained boundary transition between idle toolbar and candidate bar
        if !wasShowingCandidates && showCandidates {
            candidateContainer.layer.removeAllAnimations()
            if canAnimateBoundary {
                candidateContainer.alpha = 0
                candidateContainer.transform = CGAffineTransform(translationX: 0, y: 2.5)
                UIView.animate(
                    withDuration: 0.12,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.candidateContainer.alpha = 1
                    self.candidateContainer.transform = .identity
                }
            } else {
                candidateContainer.alpha = 1
                candidateContainer.transform = .identity
            }
        } else if wasShowingCandidates && !showCandidates {
            candidateContainer.layer.removeAllAnimations()
            candidateContainer.alpha = 1
            candidateContainer.transform = .identity
        }

        if !wasShowingToolbar && showToolbar {
            toolbar.layer.removeAllAnimations()
            if canAnimateBoundary && (wasShowingCandidates || wasShowingUndo || wasShowingOTP) {
                toolbar.alpha = 0
                toolbar.transform = CGAffineTransform(translationX: 0, y: -2.0)
                UIView.animate(
                    withDuration: 0.12,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.toolbar.alpha = 1
                    self.toolbar.transform = .identity
                }
            } else {
                toolbar.alpha = 1
                toolbar.transform = .identity
            }
        } else if wasShowingToolbar && !showToolbar {
            toolbar.layer.removeAllAnimations()
            toolbar.alpha = 1
            toolbar.transform = .identity
        }

        // #7 Undo & OTP bar enter + graceful exit when dismissed to toolbar
        if !wasShowingUndo && showUndo {
            undoContainer.layer.removeAllAnimations()
            if canAnimateBoundary {
                undoContainer.alpha = 0
                undoContainer.transform = CGAffineTransform(translationX: 16, y: 0)
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.3,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.undoContainer.alpha = 1
                    self.undoContainer.transform = .identity
                }
            } else {
                undoContainer.alpha = 1
                undoContainer.transform = .identity
            }
        } else if wasShowingUndo && !showUndo {
            undoContainer.layer.removeAllAnimations()
            if canAnimateBoundary && showToolbar {
                undoDismissGeneration &+= 1
                let gen = undoDismissGeneration
                undoContainer.isHidden = false
                UIView.animate(
                    withDuration: 0.10,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.undoContainer.alpha = 0
                    self.undoContainer.transform = CGAffineTransform(translationX: 8, y: 0)
                } completion: { [weak self] _ in
                    guard let self, self.undoDismissGeneration == gen else { return }
                    self.undoContainer.isHidden = true
                    self.undoContainer.alpha = 1
                    self.undoContainer.transform = .identity
                }
            } else {
                undoContainer.isHidden = true
                undoContainer.alpha = 1
                undoContainer.transform = .identity
            }
        } else if !showUndo {
            undoContainer.isHidden = true
        }

        if !wasShowingOTP && showOTP {
            otpContainer.layer.removeAllAnimations()
            if canAnimateBoundary {
                otpContainer.alpha = 0
                otpContainer.transform = CGAffineTransform(translationX: 16, y: 0)
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.3,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.otpContainer.alpha = 1
                    self.otpContainer.transform = .identity
                }
            } else {
                otpContainer.alpha = 1
                otpContainer.transform = .identity
            }
        } else if wasShowingOTP && !showOTP {
            otpContainer.layer.removeAllAnimations()
            if canAnimateBoundary && showToolbar {
                otpDismissGeneration &+= 1
                let gen = otpDismissGeneration
                otpContainer.isHidden = false
                UIView.animate(
                    withDuration: 0.10,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.otpContainer.alpha = 0
                    self.otpContainer.transform = CGAffineTransform(translationX: 8, y: 0)
                } completion: { [weak self] _ in
                    guard let self, self.otpDismissGeneration == gen else { return }
                    self.otpContainer.isHidden = true
                    self.otpContainer.alpha = 1
                    self.otpContainer.transform = .identity
                }
            } else {
                otpContainer.isHidden = true
                otpContainer.alpha = 1
                otpContainer.transform = .identity
            }
        } else if !showOTP {
            otpContainer.isHidden = true
        }
    }

    private func updatePreeditSegments(previous: [T9PreeditSegment] = [], animated: Bool = false) {
        while preeditSegmentButtons.count < t9PreeditSegments.count {
            let btn = UIButton(type: .custom)
            btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            btn.layer.cornerCurve = .continuous
            btn.layer.cornerRadius = 4
            btn.addTarget(self, action: #selector(handlePreeditSegmentTap(_:)), for: .touchUpInside)
            preeditSegmentScrollView.addSubview(btn)
            preeditSegmentButtons.append(btn)
        }
        let accent = UIColor(currentTheme.accentBackground)
        let lockedBg = accent.withAlphaComponent(currentTheme.isDark ? 0.20 : 0.12)
        for (idx, btn) in preeditSegmentButtons.enumerated() {
            if idx < t9PreeditSegments.count {
                let seg = t9PreeditSegments[idx]
                let prev = idx < previous.count ? previous[idx] : nil
                let stateChanged = prev != nil && (prev?.isEditing != seg.isEditing || prev?.isLocked != seg.isLocked)
                let enteredEditing = prev?.isEditing != true && seg.isEditing

                btn.isHidden = false
                btn.tag = idx
                btn.setTitle(seg.text, for: .normal)
                btn.accessibilityLabel = seg.text

                let applyColors = {
                    if seg.isEditing {
                        btn.backgroundColor = accent
                        btn.setTitleColor(.white, for: .normal)
                    } else if seg.isLocked {
                        btn.backgroundColor = lockedBg
                        btn.setTitleColor(accent, for: .normal)
                    } else {
                        btn.backgroundColor = .clear
                        btn.setTitleColor(accent, for: .normal)
                    }
                }

                if animated && stateChanged {
                    UIView.transition(
                        with: btn,
                        duration: 0.11,
                        options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                        animations: applyColors
                    )
                    if enteredEditing {
                        btn.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
                        UIView.animate(
                            withDuration: 0.14,
                            delay: 0,
                            usingSpringWithDamping: 0.80,
                            initialSpringVelocity: 0.3,
                            options: [.allowUserInteraction, .beginFromCurrentState]
                        ) {
                            btn.transform = .identity
                        }
                    }
                } else {
                    applyColors()
                }
            } else {
                btn.isHidden = true
            }
        }
        if !preeditSegmentScrollView.bounds.isEmpty {
            layoutPreeditSegments(height: preeditSegmentScrollView.bounds.height)
        }
    }

    private func layoutPreeditSegments(height: CGFloat) {
        let h = max(14, height)
        var cursorX: CGFloat = 0
        let font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        for (idx, seg) in t9PreeditSegments.enumerated() where idx < preeditSegmentButtons.count {
            let btn = preeditSegmentButtons[idx]
            let textW = ceil((seg.text as NSString).size(withAttributes: [.font: font]).width)
            let padX: CGFloat = (seg.isEditing || seg.isLocked) ? 5 : 2
            let w = textW + padX * 2
            btn.frame = CGRect(x: cursorX, y: 0, width: w, height: h)
            cursorX += w + 3
        }
        let contentW = max(0, cursorX - 3)
        preeditSegmentScrollView.contentSize = CGSize(width: contentW, height: h)
        let maxOffset = max(0, contentW - preeditSegmentScrollView.bounds.width)
        if preeditSegmentScrollView.contentOffset.x > maxOffset {
            preeditSegmentScrollView.setContentOffset(CGPoint(x: maxOffset, y: 0), animated: false)
        }
    }

    @objc private func handlePreeditSegmentTap(_ sender: UIButton) {
        guard t9PreeditSegments.indices.contains(sender.tag) else { return }
        delegate?.topBarDidTapT9PreeditSegment(at: sender.tag)
    }

    private func updateCandidateStrip(
        _ items: [Candidate],
        forceReconfigure: Bool = false,
        animateIndicator: Bool = false,
        animateCloudArrival: Bool = false
    ) {
        let previousTexts = animateCloudArrival ? candidates.map(\.text) : []
        let countChanged = candidates.count != items.count
        let fontSize = candidateFontSize
        candidates = items
        let widths = items.enumerated().map { index, item in
            CandidateChipCell.width(for: item.text, isFirst: !predicting && index == 0, fontSize: fontSize)
        }
        let widthsChanged = widths != candidateWidths
        candidateWidths = widths
        if countChanged || forceReconfigure {
            collectionView.reloadData()
            if animateCloudArrival && !UIAccessibility.isReduceMotionEnabled {
                collectionView.layoutIfNeeded()
                for case let cell as CandidateChipCell in collectionView.visibleCells {
                    guard let index = collectionView.indexPath(for: cell)?.item, items.indices.contains(index) else { continue }
                    let oldText = index < previousTexts.count ? previousTexts[index] : nil
                    if oldText != items[index].text {
                        cell.animateCloudArrival()
                    }
                }
            }
        } else {
            for selected in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: selected, animated: false)
            }
            // Rime normally returns a full page on every keystroke. Keep the existing
            // cells and their layout when only the candidate text has changed.
            for case let cell as CandidateChipCell in collectionView.visibleCells {
                guard let index = collectionView.indexPath(for: cell)?.item, items.indices.contains(index) else { continue }
                let item = items[index]
                cell.configure(
                    item: item,
                    isFirst: !predicting && index == 0,
                    isPinned: !predicting && pinnedTexts.contains(item.text),
                    fontSize: fontSize,
                    theme: currentTheme
                )
                if animateCloudArrival && !UIAccessibility.isReduceMotionEnabled {
                    let oldText = index < previousTexts.count ? previousTexts[index] : nil
                    if oldText != item.text {
                        cell.animateCloudArrival()
                    }
                }
            }
            if widthsChanged { collectionView.collectionViewLayout.invalidateLayout() }
        }
        if collectionView.contentOffset != .zero {
            collectionView.setContentOffset(.zero, animated: false)
        }
        updateFirstCandidateIndicator(animated: animateIndicator)
    }

    private func updateFirstCandidateIndicator(animated: Bool) {
        updateFirstCandidateUnderline(animated: animated)
        updateFirstCandidatePill(animated: animated)
    }

    private func updateFirstCandidatePill(animated: Bool) {
        let shouldShow = !currentTheme.isSeamlessGrid && !candidateContainer.isHidden && !predicting && !candidateWidths.isEmpty
        guard shouldShow else {
            firstCandidatePill.layer.removeAllAnimations()
            firstCandidatePill.isHidden = true
            lastPillTargetFrame = nil
            return
        }

        let rowHeight = collectionView.bounds.height > 0 ? collectionView.bounds.height : lastCandidateRowHeight
        guard rowHeight > 0 else {
            firstCandidatePill.isHidden = true
            lastPillTargetFrame = nil
            return
        }

        let itemHeight = max(24, rowHeight - 4)
        let targetFrame = CGRect(
            x: 0,
            y: (rowHeight - itemHeight) * 0.5,
            width: candidateWidths[0],
            height: itemHeight
        )

        let wasVisible = !firstCandidatePill.isHidden && firstCandidatePill.bounds.width > 0
        if wasVisible, let previousTarget = lastPillTargetFrame,
           abs(previousTarget.minX - targetFrame.minX) < 0.5,
           abs(previousTarget.minY - targetFrame.minY) < 0.5,
           abs(previousTarget.width - targetFrame.width) < 0.5,
           abs(previousTarget.height - targetFrame.height) < 0.5 {
            return
        }

        firstCandidatePill.isHidden = false
        let verticalAligned = abs(firstCandidatePill.frame.minY - targetFrame.minY) < 0.5
            && abs(firstCandidatePill.frame.height - targetFrame.height) < 0.5
        lastPillTargetFrame = targetFrame

        if animated && wasVisible && verticalAligned && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0.3,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.firstCandidatePill.frame = targetFrame
            }
        } else {
            firstCandidatePill.layer.removeAllAnimations()
            firstCandidatePill.frame = targetFrame
        }
    }

    private func updateFirstCandidateUnderline(animated: Bool) {
        let shouldShow = currentTheme.isSeamlessGrid && !candidateContainer.isHidden && !predicting && !candidateWidths.isEmpty
        guard shouldShow else {
            firstCandidateUnderline.layer.removeAllAnimations()
            firstCandidateUnderline.isHidden = true
            lastUnderlineTargetFrame = nil
            return
        }

        let rowHeight = collectionView.bounds.height > 0 ? collectionView.bounds.height : lastCandidateRowHeight
        guard rowHeight > 0 else {
            firstCandidateUnderline.isHidden = true
            lastUnderlineTargetFrame = nil
            return
        }

        let h: CGFloat = 2
        let inset: CGFloat = 8
        let cellW = candidateWidths[0]
        let w = max(12, cellW - inset * 2)
        let targetFrame = CGRect(
            x: (cellW - w) * 0.5,
            y: max(0, rowHeight - h),
            width: w,
            height: h
        )

        let wasVisible = !firstCandidateUnderline.isHidden && firstCandidateUnderline.bounds.width > 0
        if wasVisible, let previousTarget = lastUnderlineTargetFrame,
           abs(previousTarget.minX - targetFrame.minX) < 0.5,
           abs(previousTarget.minY - targetFrame.minY) < 0.5,
           abs(previousTarget.width - targetFrame.width) < 0.5 {
            return
        }

        firstCandidateUnderline.isHidden = false
        let verticalAligned = abs(firstCandidateUnderline.frame.minY - targetFrame.minY) < 0.5
        lastUnderlineTargetFrame = targetFrame

        if animated && wasVisible && verticalAligned && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.30,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.firstCandidateUnderline.frame = targetFrame
            }
        } else {
            firstCandidateUnderline.layer.removeAllAnimations()
            firstCandidateUnderline.frame = targetFrame
        }
    }

    public func apply(theme: KeyboardThemeTokens) {
        let wasSeamless = self.currentTheme.isSeamlessGrid
        self.currentTheme = theme
        let isSeamless = theme.isSeamlessGrid

        backgroundColor = isSeamless ? UIColor(theme.topBarBackground) : KeyboardThemeResolver.touchUnderlay
        let lineColor = UIColor(theme.hairlineDivider).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomHairline.backgroundColor = lineColor
        expandDivider.backgroundColor = lineColor
        undoDivider.backgroundColor = lineColor
        otpDivider.backgroundColor = lineColor
        CATransaction.commit()

        switcher.update(mode: currentMode, enabled: enabledModes, theme: theme)

        updateDrawerButtons(theme: theme)
        dismissButton.configure(
            icon: .dismiss,
            active: false,
            theme: theme
        )
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairlineW = 1.0 / scale
        let floatingBtnBg = isSeamless ? theme.controlUnderlay : UIColor(theme.functionKeyBackground)
        let floatingBtnIcon = isSeamless ? UIColor(theme.toolbarIcon) : UIColor(theme.functionKeyText)
        let hasFloatingBorder = !isSeamless && theme.functionKeyBorderWidth > 0 && theme.keyBorderAlpha > 0
        let floatingBtnBorder = hasFloatingBorder ? UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor : UIColor.clear.cgColor
        let floatingBtnBorderW: CGFloat = hasFloatingBorder
            ? (theme.isPureFlat ? (CGFloat(theme.functionKeyBorderWidth) * scale).rounded() / scale : hairlineW)
            : 0

        expandButton.backgroundColor = floatingBtnBg
        expandButton.tintColor = floatingBtnIcon
        expandButton.layer.cornerRadius = isSeamless ? 0 : (theme.isPureFlat ? 6 : 9.5)
        expandButton.layer.borderWidth = floatingBtnBorderW
        expandButton.layer.borderColor = floatingBtnBorder

        undoActionButton.backgroundColor = theme.controlUnderlay
        undoActionButton.layer.cornerRadius = isSeamless ? 0 : (theme.isPureFlat ? 6 : 9.5)
        undoIconView.tintColor = UIColor(theme.accentBackground)
        undoTitleLabel.textColor = UIColor(theme.accentBackground)
        undoPreviewLabel.textColor = UIColor(theme.secondaryText)
        undoDismissButton.backgroundColor = floatingBtnBg
        undoDismissButton.tintColor = floatingBtnIcon
        undoDismissButton.layer.cornerRadius = isSeamless ? 0 : (theme.isPureFlat ? 6 : 9.5)
        undoDismissButton.layer.borderWidth = floatingBtnBorderW
        undoDismissButton.layer.borderColor = floatingBtnBorder

        otpActionButton.backgroundColor = theme.controlUnderlay
        otpActionButton.layer.cornerRadius = isSeamless ? 0 : (theme.isPureFlat ? 6 : 9.5)
        otpIconView.tintColor = UIColor(theme.accentBackground)
        otpCodeLabel.textColor = UIColor(theme.topBarText)
        otpSourceLabel.textColor = UIColor(theme.secondaryText)
        otpDismissButton.backgroundColor = floatingBtnBg
        otpDismissButton.tintColor = floatingBtnIcon
        otpDismissButton.layer.cornerRadius = isSeamless ? 0 : (theme.isPureFlat ? 6 : 9.5)
        otpDismissButton.layer.borderWidth = floatingBtnBorderW
        otpDismissButton.layer.borderColor = floatingBtnBorder

        preeditLabel.layer.cornerRadius = 0
        preeditLabel.backgroundColor = .clear
        preeditLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        preeditLabel.textColor = UIColor(theme.accentBackground)
        firstCandidateUnderline.applyUnderline(theme: theme)
        firstCandidatePill.backgroundColor = UIColor(theme.accentBackground).withAlphaComponent(theme.isDark ? 0.20 : 0.12)
        if !t9PreeditSegments.isEmpty {
            updatePreeditSegments()
        }

        if wasSeamless != isSeamless {
            updateCandidateStrip(candidates)
            collectionView.collectionViewLayout.invalidateLayout()
            setNeedsLayout()
        } else {
            updateFirstCandidateIndicator(animated: false)
        }
    }

    private func updateDrawerButtons(theme: KeyboardThemeTokens) {
        clipboardButton.configure(
            icon: .clipboard,
            active: activeDrawer == .clipboard,
            theme: theme
        )
        phraseButton.configure(
            icon: .phrases,
            active: activeDrawer == .phrases,
            theme: theme
        )
        settingsButton.configure(
            icon: .settings,
            active: activeDrawer == .quickSettings,
            theme: theme
        )
    }

    private func handleClipboardTap() { delegate?.topBarDidToggleDrawer(.clipboard) }
    private func handlePhraseTap() { delegate?.topBarDidToggleDrawer(.phrases) }
    private func handleSettingsTap() { delegate?.topBarDidToggleDrawer(.quickSettings) }
    private func handleDismissTap() { delegate?.topBarDidTapDismissKeyboard() }
    private func handleExpandTap() {
        if predicting { delegate?.topBarDidDismissPredictions() }
        else { delegate?.topBarDidToggleDrawer(.candidates) }
    }

    @objc private func handleCandidateLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, !predicting else { return }
        let point = gesture.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point),
              candidates.indices.contains(indexPath.item),
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        let rectInTopBar = convert(cell.bounds, from: cell)
        delegate?.topBarDidLongPressCandidate(candidates[indexPath.item], sourceRect: rectInTopBar)
    }
}

extension TopBarView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                               sizeForItemAt indexPath: IndexPath) -> CGSize {
        let rowHeight = collectionView.bounds.height > 0 ? collectionView.bounds.height : bounds.height
        let itemHeight = currentTheme.isSeamlessGrid ? rowHeight : max(24, rowHeight - 4)
        return CGSize(width: candidateWidths[indexPath.item], height: itemHeight)
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CandidateChipCell.reuseID, for: indexPath) as? CandidateChipCell else {
            return UICollectionViewCell()
        }
        let item = candidates[indexPath.item]
        cell.configure(
            item: item,
            isFirst: !predicting && indexPath.item == 0,
            isPinned: !predicting && pinnedTexts.contains(item.text),
            fontSize: candidateFontSize,
            theme: currentTheme
        )
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard candidates.indices.contains(indexPath.item) else { return }
        delegate?.topBarDidSelectCandidate(at: candidates[indexPath.item].index)
    }
}

@MainActor
private final class CandidateStripView: UICollectionView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Stop before UIScrollView can consume the first tap just to brake.
        // UICollectionView still decides whether the touch selects or starts another drag.
        if isDecelerating, event?.type == .touches, bounds.contains(point) {
            if #available(iOS 17.4, *) {
                stopScrollingAndZooming()
            } else {
                setContentOffset(contentOffset, animated: false)
            }
        }
        return super.hitTest(point, with: event)
    }
}

@MainActor
private final class CandidateChipCell: UICollectionViewCell {
    static let reuseID = "CandidateChipCell"
    private static let firstFont = UIFont.systemFont(ofSize: 20, weight: .semibold)
    private static let regularFont = UIFont.systemFont(ofSize: 20, weight: .regular)
    private let label = UILabel()
    private let pinBadge = UIImageView()
    private static let pinSymbolConfig = UIImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        contentView.addSubview(label)
        pinBadge.image = UIImage(systemName: "pin.fill", withConfiguration: Self.pinSymbolConfig)
        pinBadge.contentMode = .scaleAspectFit
        pinBadge.isHidden = true
        pinBadge.isUserInteractionEnabled = false
        contentView.addSubview(pinBadge)
        contentView.layer.cornerRadius = 11
        contentView.layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static var fontCache: [Int: UIFont] = [:]

    static func font(for size: CGFloat, isFirst: Bool) -> UIFont {
        let key = Int((size * 10).rounded()) * 2 + (isFirst ? 1 : 0)
        if let cached = fontCache[key] { return cached }
        let created = UIFont.systemFont(ofSize: size, weight: isFirst ? .semibold : .regular)
        fontCache[key] = created
        return created
    }

    static func width(for text: String, isFirst: Bool, fontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize)) -> CGFloat {
        let font = Self.font(for: fontSize, isFirst: isFirst)
        let pad: CGFloat = 18
        // Each full-width Han character occupies one em in the system font.
        if text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
            return CGFloat(text.unicodeScalars.count) * font.pointSize + pad
        }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + pad
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        let badgeSize: CGFloat = 8.5
        pinBadge.frame = CGRect(
            x: max(0, contentView.bounds.width - badgeSize - 3),
            y: 3,
            width: badgeSize,
            height: badgeSize
        )
    }

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            if isHighlighted {
                contentView.layer.removeAnimation(forKey: "transform")
                label.layer.removeAnimation(forKey: "opacity")
                if !reduceMotion {
                    contentView.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
                }
                label.alpha = 0.62
            } else {
                UIView.animate(
                    withDuration: 0.055,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.contentView.transform = .identity
                    self.label.alpha = 1.0
                }
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.layer.removeAllAnimations()
        label.layer.removeAllAnimations()
        contentView.transform = .identity
        label.alpha = 1.0
    }

    func animateCloudArrival() {
        label.layer.removeAnimation(forKey: "opacity")
        label.alpha = 0.32
        UIView.animate(
            withDuration: 0.11,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            self.label.alpha = 1.0
        }
    }

    func configure(
        item: Candidate,
        isFirst: Bool,
        isPinned: Bool = false,
        fontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize),
        theme: KeyboardThemeTokens
    ) {
        label.text = item.text
        label.font = Self.font(for: fontSize, isFirst: isFirst)
        label.textColor = isFirst ? UIColor(theme.accentBackground) : UIColor(theme.topBarText)
        pinBadge.isHidden = !isPinned
        pinBadge.tintColor = UIColor(theme.accentBackground)
        if theme.isSeamlessGrid {
            contentView.backgroundColor = theme.controlUnderlay
            contentView.layer.cornerRadius = 0
        } else {
            contentView.layer.cornerRadius = 10
            contentView.backgroundColor = .clear
        }
    }
}

/// Top-bar icon button: renders liquid-glass squircle in floating themes, or flat frameless icon in seamlessGrid.
@MainActor
private final class TopBarSquircleButton: UIControl {
    var hitTestEdgeInsets: UIEdgeInsets = .zero

    private let glassView = GlassSurfaceView(usesLiveGlass: false)
    private let selection = TopBarSelectionView()
    private let iconView = UIImageView()
    private var currentTheme: KeyboardThemeTokens = .light
    private var isActiveState = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitTestEdgeInsets).contains(point)
    }

    private static let floatingIconSize: CGFloat = 22
    private static let seamlessIconSize: CGFloat = 23.5

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted, !currentTheme.isSeamlessGrid {
                updatePressAppearance(scale: 0.92)
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        addSubview(glassView)

        selection.isUserInteractionEnabled = false
        selection.layer.cornerCurve = .continuous
        selection.isHidden = true
        addSubview(selection)

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .center
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        if currentTheme.isSeamlessGrid {
            selection.layoutUnderline(in: bounds)
            iconView.frame = bounds
        } else {
            selection.frame = bounds
            iconView.frame = bounds
        }
    }

    func configure(icon: TopBarIconKind, active: Bool, theme: KeyboardThemeTokens) {
        guard iconView.image == nil || currentTheme != theme || isActiveState != active else { return }
        self.currentTheme = theme
        self.isActiveState = active
        let isSeamless = theme.isSeamlessGrid

        if isSeamless {
            layer.sublayerTransform = CATransform3DIdentity
            glassView.isHidden = true
            selection.isHidden = !active
            selection.layer.borderWidth = 0
            selection.layer.borderColor = nil
            iconView.contentMode = .center
            iconView.image = TopBarIcons.image(for: icon, active: active, pointSize: Self.seamlessIconSize)
            iconView.tintColor = active ? UIColor(theme.accentBackground) : UIColor(theme.toolbarIcon)
            selection.applyUnderline(theme: theme)
            backgroundColor = theme.controlUnderlay
            setNeedsLayout()
            return
        }

        backgroundColor = KeyboardThemeResolver.touchUnderlay
        glassView.isHidden = true
        selection.isHidden = true
        selection.layer.borderWidth = 0
        selection.layer.borderColor = nil
        iconView.contentMode = .center
        iconView.image = TopBarIcons.image(for: icon, active: active, pointSize: Self.floatingIconSize)
        iconView.tintColor = active ? UIColor(theme.accentBackground) : UIColor(theme.toolbarIcon)
        setNeedsLayout()
    }
}
