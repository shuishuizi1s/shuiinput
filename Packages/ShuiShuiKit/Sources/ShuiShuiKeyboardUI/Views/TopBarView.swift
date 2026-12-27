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
    private let collectionMaskContainer = UIView()
    private let collectionFadeMask = CAGradientLayer()
    private let collectionView: UICollectionView
    private let expandButton = UIButton(type: .system)
    private let bottomHairline = CALayer()
    private let preeditDivider = CALayer()
    private let expandDivider = CALayer()

    private var predicting = false
    var acceptsSuggestions: Bool {
        candidateContainer.isHidden || (!collectionView.isTracking && !collectionView.isDecelerating && collectionView.contentOffset.x <= 0)
    }

    private var candidates: [Candidate] = []
    private var candidateWidths: [CGFloat] = []
    private var currentTheme: KeyboardThemeTokens = .light
    private var currentMode: InputMode = .t9
    private var activeDrawer: TopBarDrawerKind?

    private static let toolbarSymbolConfig = UIImage.SymbolConfiguration(pointSize: 16.5, weight: .medium)
    private static let expandSymbolConfig = UIImage.SymbolConfiguration(pointSize: 15.5, weight: .medium)

    public override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        self.collectionView = CandidateStripView(frame: .zero, collectionViewLayout: layout)

        super.init(frame: frame)
        setupToolbar()
        setupCandidateBar()
        bottomHairline.isHidden = true
        layer.addSublayer(bottomHairline)
        apply(theme: .light)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupToolbar() {
        addSubview(toolbar)
        toolbar.addSubview(switcher)

        clipboardButton.setInstantTapHandler { [weak self] in self?.handleClipboardTap() }
        phraseButton.setInstantTapHandler { [weak self] in self?.handlePhraseTap() }
        settingsButton.setInstantTapHandler { [weak self] in self?.handleSettingsTap() }
        dismissButton.setInstantTapHandler { [weak self] in self?.handleDismissTap() }

        clipboardButton.accessibilityLabel = "剪贴板"
        phraseButton.accessibilityLabel = "常用短语"
        settingsButton.accessibilityLabel = "快捷设置"
        dismissButton.accessibilityLabel = "收起键盘"
        for button in [clipboardButton, phraseButton, settingsButton, dismissButton] {
            toolbar.addSubview(button)
        }
    }

    private func configureIconButton(_ button: UIButton, symbol: String, action: Selector) {
        button.setPreferredSymbolConfiguration(button === expandButton ? Self.expandSymbolConfig : Self.toolbarSymbolConfig, forImageIn: .normal)
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.layer.cornerRadius = 9
        button.layer.cornerCurve = .continuous
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func setupCandidateBar() {
        candidateContainer.isHidden = true
        addSubview(candidateContainer)

        preeditLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        preeditLabel.adjustsFontSizeToFitWidth = true
        preeditLabel.minimumScaleFactor = 0.85
        preeditLabel.lineBreakMode = .byTruncatingMiddle
        preeditLabel.layer.cornerCurve = .continuous
        preeditLabel.layer.masksToBounds = true
        preeditLabel.textAlignment = .center
        candidateContainer.addSubview(preeditLabel)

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
        collectionMaskContainer.addSubview(collectionView)

        configureIconButton(expandButton, symbol: "chevron.down", action: #selector(handleExpandTap))
        candidateContainer.addSubview(expandButton)

        preeditDivider.isHidden = true
        expandDivider.isHidden = true
        candidateContainer.layer.addSublayer(preeditDivider)
        candidateContainer.layer.addSublayer(expandDivider)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let w = bounds.width
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let px = scale >= 3.0 ? (2.0 / scale) : (1.0 / scale)
        let isSeamless = currentTheme.isSeamlessGrid

        toolbar.frame = bounds
        let icons = [clipboardButton, phraseButton, settingsButton, dismissButton]

        if isSeamless {
            let baseSwitcherW = CGFloat(max(1, enabledModes.count)) * 36 + 4
            let baseIconW: CGFloat = 40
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
                button.hitTestEdgeInsets = UIEdgeInsets(
                    top: -4,
                    left: 0,
                    bottom: 0,
                    right: button === dismissButton ? -6 : 0
                )
            }
        } else {
            let rowItemH: CGFloat = 31
            let rowItemY = KeyboardThemeResolver.pixelAlign((h - rowItemH) * 0.5, scale: scale)
            let iconGap: CGFloat = 6
            let baseIconW: CGFloat = 33
            let baseSwitcherW = CGFloat(max(1, enabledModes.count)) * 31 + 6
            let totalIconsW = CGFloat(icons.count) * baseIconW + CGFloat(icons.count - 1) * iconGap
            let preferredTotal = baseSwitcherW + totalIconsW + 10
            let fit = min(1, max(0.75, w / max(1, preferredTotal)))

            let switcherW = baseSwitcherW * fit
            let iconW = baseIconW * fit
            let gap = iconGap * fit

            switcher.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: 0, width: switcherW, height: h), scale: scale)

            var rightCursor = w
            let halfGap = gap * 0.5
            for button in icons.reversed() {
                rightCursor -= iconW
                button.frame = KeyboardThemeResolver.pixelAlign(
                    CGRect(x: rightCursor, y: rowItemY, width: iconW, height: rowItemH), scale: scale)
                button.hitTestEdgeInsets = UIEdgeInsets(
                    top: -(rowItemY + 4),
                    left: -halfGap,
                    bottom: -(rowItemY + 2),
                    right: button === dismissButton ? -8 : -halfGap
                )
                rightCursor -= gap
            }
        }

        // Use the full top row without moving the keys when composition starts.
        candidateContainer.frame = bounds
        let expandW: CGFloat = isSeamless ? 42 : 36
        expandButton.frame = CGRect(x: w - expandW, y: 0, width: expandW, height: h)
        let preeditTextEmpty = preeditLabel.text?.isEmpty != false
        preeditLabel.isHidden = preeditTextEmpty

        if isSeamless {
            let preeditWidth = min(124, w * 0.30, max(38, preeditLabel.intrinsicContentSize.width + 20))
            preeditLabel.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: 0, width: preeditWidth, height: h), scale: scale)
        } else {
            let rowItemH: CGFloat = 31
            let rowItemY = KeyboardThemeResolver.pixelAlign((h - rowItemH) * 0.5, scale: scale)
            let preeditWidth = min(120, w * 0.30, max(32, preeditLabel.intrinsicContentSize.width + 14))
            preeditLabel.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: rowItemY, width: preeditWidth, height: rowItemH), scale: scale)
        }

        let cvX = preeditLabel.isHidden ? 0 : (preeditLabel.frame.maxX + (isSeamless ? 2 : 4))
        let cvW = max(0, expandButton.frame.minX - cvX)
        collectionMaskContainer.frame = CGRect(x: cvX, y: 0, width: cvW, height: h)
        collectionView.frame = collectionMaskContainer.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        collectionFadeMask.frame = collectionMaskContainer.bounds
        bottomHairline.isHidden = !isSeamless
        if isSeamless {
            bottomHairline.frame = CGRect(x: 0, y: max(0, h - px), width: w, height: px)
            preeditDivider.isHidden = preeditTextEmpty
            preeditDivider.frame = CGRect(x: preeditLabel.frame.maxX, y: 0, width: px, height: h)
            expandDivider.isHidden = false
            expandDivider.frame = CGRect(x: expandButton.frame.minX, y: 0, width: px, height: h)
        } else {
            preeditDivider.isHidden = true
            expandDivider.isHidden = true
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
        theme: KeyboardThemeTokens
    ) {
        let styleChanged = currentMode != mode || self.enabledModes != enabledModes
            || currentTheme != theme || self.activeDrawer != activeDrawer
        let actionChanged = candidateContainer.isHidden || self.predicting != predicting
            || self.activeDrawer != activeDrawer
        self.currentMode = mode
        self.enabledModes = enabledModes
        self.activeDrawer = activeDrawer

        self.predicting = predicting
        let showCandidates = composition.isComposing || (predicting && !items.isEmpty)
        toolbar.isHidden = showCandidates
        candidateContainer.isHidden = !showCandidates
        if styleChanged { apply(theme: theme) }

        if showCandidates {
            preeditLabel.text = predicting ? "联想" : composition.preedit
            updateCandidateStrip(items)
            if actionChanged {
                let chevron = predicting ? "xmark" : (activeDrawer == .candidates ? "chevron.up" : "chevron.down")
                expandButton.accessibilityLabel = predicting ? "关闭联想" : (activeDrawer == .candidates ? "收起候选" : "展开候选")
                expandButton.setImage(UIImage(systemName: chevron, withConfiguration: Self.expandSymbolConfig), for: .normal)
            }
        }

        setNeedsLayout()
    }

    private func updateCandidateStrip(_ items: [Candidate]) {
        let countChanged = candidates.count != items.count
        candidates = items
        let widths = items.enumerated().map { index, item in
            CandidateChipCell.width(for: item.text, isFirst: !predicting && index == 0, isSeamless: currentTheme.isSeamlessGrid)
        }
        let widthsChanged = widths != candidateWidths
        candidateWidths = widths
        if countChanged {
            collectionView.reloadData()
        } else {
            // Rime normally returns a full page on every keystroke. Keep the existing
            // cells and their layout when only the candidate text has changed.
            for case let cell as CandidateChipCell in collectionView.visibleCells {
                guard let index = collectionView.indexPath(for: cell)?.item, items.indices.contains(index) else { continue }
                cell.configure(item: items[index], isFirst: !predicting && index == 0, theme: currentTheme)
            }
            if widthsChanged { collectionView.collectionViewLayout.invalidateLayout() }
        }
        if collectionView.contentOffset != .zero {
            collectionView.setContentOffset(.zero, animated: false)
        }
    }

    public func apply(theme: KeyboardThemeTokens) {
        let wasSeamless = self.currentTheme.isSeamlessGrid
        self.currentTheme = theme
        let isSeamless = theme.isSeamlessGrid

        backgroundColor = isSeamless ? UIColor(theme.topBarBackground) : .clear
        let lineColor = UIColor(theme.hairlineDivider).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomHairline.backgroundColor = lineColor
        preeditDivider.backgroundColor = lineColor
        expandDivider.backgroundColor = lineColor
        CATransaction.commit()

        switcher.update(mode: currentMode, enabled: enabledModes, theme: theme)

        clipboardButton.configure(
            symbol: "doc.on.clipboard",
            activeSymbol: "doc.on.clipboard.fill",
            active: activeDrawer == .clipboard,
            theme: theme
        )
        phraseButton.configure(
            symbol: "text.bubble",
            activeSymbol: "text.bubble.fill",
            active: activeDrawer == .phrases,
            theme: theme
        )
        settingsButton.configure(
            symbol: "gearshape",
            activeSymbol: "gearshape.fill",
            active: activeDrawer == .quickSettings,
            theme: theme
        )
        dismissButton.configure(
            symbol: "keyboard.chevron.compact.down",
            activeSymbol: "keyboard.chevron.compact.down",
            active: false,
            theme: theme
        )
        expandButton.tintColor = UIColor(theme.toolbarIcon)
        expandButton.layer.cornerRadius = isSeamless ? 0 : 9

        if isSeamless {
            preeditLabel.layer.cornerRadius = 0
            preeditLabel.backgroundColor = .clear
            preeditLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            preeditLabel.textColor = UIColor(theme.accentBackground)
        } else {
            preeditLabel.layer.cornerRadius = theme.usesCapsuleBrand ? 10 : 8
            preeditLabel.backgroundColor = UIColor(theme.accentBackground).withAlphaComponent(theme.isDark ? 0.22 : 0.14)
            preeditLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
            preeditLabel.textColor = UIColor(theme.accentBackground)
        }

        if wasSeamless != isSeamless {
            updateCandidateStrip(candidates)
            setNeedsLayout()
        }
    }

    @objc private func handleClipboardTap() { delegate?.topBarDidToggleDrawer(.clipboard) }
    @objc private func handlePhraseTap() { delegate?.topBarDidToggleDrawer(.phrases) }
    @objc private func handleSettingsTap() { delegate?.topBarDidToggleDrawer(.quickSettings) }
    @objc private func handleDismissTap() { delegate?.topBarDidTapDismissKeyboard() }
    @objc private func handleExpandTap() {
        if predicting { delegate?.topBarDidDismissPredictions() }
        else { delegate?.topBarDidToggleDrawer(.candidates) }
    }
}

extension TopBarView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                               sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: candidateWidths[indexPath.item], height: currentTheme.isSeamlessGrid ? bounds.height : 40)
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CandidateChipCell.reuseID, for: indexPath) as? CandidateChipCell else {
            return UICollectionViewCell()
        }
        let item = candidates[indexPath.item]
        cell.configure(item: item, isFirst: !predicting && indexPath.item == 0, theme: currentTheme)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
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
    private static let firstFont = UIFont.systemFont(ofSize: 22, weight: .bold)
    private static let regularFont = UIFont.systemFont(ofSize: 22, weight: .semibold)
    private static let seamlessFirstFont = UIFont.systemFont(ofSize: 19.5, weight: .semibold)
    private static let seamlessRegularFont = UIFont.systemFont(ofSize: 19.5, weight: .regular)
    private let label = UILabel()
    private let underline = CALayer()
    private var showsUnderline = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        contentView.addSubview(label)
        contentView.layer.cornerRadius = 11
        contentView.layer.cornerCurve = .continuous
        underline.isHidden = true
        contentView.layer.addSublayer(underline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func width(for text: String, isFirst: Bool, isSeamless: Bool = false) -> CGFloat {
        let font: UIFont = isSeamless
            ? (isFirst ? seamlessFirstFont : seamlessRegularFont)
            : (isFirst ? firstFont : regularFont)
        let pad: CGFloat = isSeamless ? 20 : 16
        // Each full-width Han character occupies one em in the system font.
        if text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
            return CGFloat(text.unicodeScalars.count) * font.pointSize + pad
        }
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + pad
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        if showsUnderline {
            let h: CGFloat = 2
            let inset: CGFloat = 8
            let w = max(12, contentView.bounds.width - inset * 2)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            underline.frame = CGRect(
                x: (contentView.bounds.width - w) * 0.5,
                y: contentView.bounds.height - h,
                width: w,
                height: h
            )
            CATransaction.commit()
        }
    }

    func configure(item: Candidate, isFirst: Bool, theme: KeyboardThemeTokens) {
        label.text = item.text
        if theme.isSeamlessGrid {
            label.font = isFirst ? Self.seamlessFirstFont : Self.seamlessRegularFont
            label.textColor = isFirst ? UIColor(theme.accentBackground) : UIColor(theme.primaryText)
            contentView.backgroundColor = .clear
            contentView.layer.cornerRadius = 0
            showsUnderline = isFirst
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            underline.isHidden = !isFirst
            underline.backgroundColor = UIColor(theme.accentBackground).cgColor
            CATransaction.commit()
            setNeedsLayout()
        } else {
            label.font = isFirst ? Self.firstFont : Self.regularFont
            label.textColor = isFirst ? UIColor(theme.accentBackground) : UIColor(theme.primaryText)
            contentView.layer.cornerRadius = 11
            contentView.backgroundColor = isFirst
                ? UIColor(theme.accentBackground).withAlphaComponent(theme.isDark ? 0.18 : 0.11)
                : .clear
            showsUnderline = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            underline.isHidden = true
            CATransaction.commit()
        }
    }
}

/// Top-bar icon button: renders liquid-glass squircle in floating themes, or flat frameless icon in seamlessGrid.
@MainActor
private final class TopBarSquircleButton: UIControl {
    var hitTestEdgeInsets: UIEdgeInsets = .zero

    private let glassView = GlassSurfaceView()
    private let activeFillView = UIView()
    private let iconView = UIImageView()
    private var currentTheme: KeyboardThemeTokens = .light
    private var isActiveState: Bool = false
    private var cornerRadius: CGFloat = 10
    private var onInstantTap: (() -> Void)?
    private var lastImmediateBeginUptime: TimeInterval = -1
    private var immediateRecognizer: ImmediateControlTapRecognizer?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitTestEdgeInsets).contains(point)
    }

    func setInstantTapHandler(_ handler: @escaping () -> Void) {
        onInstantTap = handler
        if immediateRecognizer == nil {
            let recognizer = ImmediateControlTapRecognizer { [weak self] _ in
                guard let self, self.isEnabled else { return }
                self.lastImmediateBeginUptime = ProcessInfo.processInfo.systemUptime
                self.isHighlighted = true
                self.onInstantTap?()
            } onEnd: { [weak self] in
                self?.isHighlighted = false
            }
            addGestureRecognizer(recognizer)
            immediateRecognizer = recognizer
        }
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastImmediateBeginUptime < 0.35 { return }
            self.onInstantTap?()
        }, for: .touchUpInside)
    }

    private static let iconConfig = UIImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
    private static let seamlessIconConfig = UIImage.SymbolConfiguration(pointSize: 16.0, weight: .regular)

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted {
                if currentTheme.isSeamlessGrid {
                    updateSeamlessBackground()
                    return
                }
                let target: CGAffineTransform = isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
                if isHighlighted {
                    transform = target
                } else {
                    UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) {
                        self.transform = target
                    }
                }
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        addSubview(glassView)

        activeFillView.isUserInteractionEnabled = false
        activeFillView.layer.cornerCurve = .continuous
        activeFillView.isHidden = true
        addSubview(activeFillView)

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .center
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        activeFillView.frame = bounds
        activeFillView.layer.cornerRadius = cornerRadius
        if currentTheme.isSeamlessGrid {
            iconView.frame = bounds
        } else {
            iconView.frame = bounds.insetBy(dx: 7, dy: 6)
        }
    }

    private func updateSeamlessBackground() {
        if isHighlighted {
            activeFillView.isHidden = false
            activeFillView.backgroundColor = UIColor(currentTheme.keyPressedBackground)
        } else if isActiveState {
            activeFillView.isHidden = false
            activeFillView.backgroundColor = UIColor(currentTheme.accentBackground)
                .withAlphaComponent(currentTheme.isDark ? 0.20 : 0.11)
        } else {
            activeFillView.isHidden = true
        }
    }

    func configure(symbol: String, activeSymbol: String, active: Bool, theme: KeyboardThemeTokens) {
        self.currentTheme = theme
        self.isActiveState = active
        let isSeamless = theme.isSeamlessGrid
        let iconName = active ? activeSymbol : symbol

        if isSeamless {
            self.cornerRadius = 0
            transform = .identity
            glassView.isHidden = true
            iconView.contentMode = .center
            iconView.image = UIImage(systemName: iconName, withConfiguration: Self.seamlessIconConfig)
            iconView.tintColor = active ? UIColor(theme.accentBackground) : UIColor(theme.toolbarIcon)
            activeFillView.layer.cornerRadius = 0
            updateSeamlessBackground()
            setNeedsLayout()
            return
        }

        self.cornerRadius = theme.usesCapsuleBrand ? 10 : 8
        glassView.isHidden = false
        iconView.contentMode = .scaleAspectFit
        iconView.image = UIImage(systemName: iconName, withConfiguration: Self.iconConfig)
        glassView.apply(style: .primary, theme: theme, cornerRadius: cornerRadius)

        if active {
            activeFillView.isHidden = false
            activeFillView.layer.cornerRadius = cornerRadius
            if theme.isDark {
                activeFillView.backgroundColor = UIColor(white: 0.96, alpha: 1.0)
                iconView.tintColor = UIColor(white: 0.11, alpha: 1.0)
            } else {
                activeFillView.backgroundColor = UIColor(white: 0.11, alpha: 1.0)
                iconView.tintColor = .white
            }
        } else {
            activeFillView.isHidden = true
            iconView.tintColor = UIColor(theme.toolbarIcon)
        }
        setNeedsLayout()
    }
}
