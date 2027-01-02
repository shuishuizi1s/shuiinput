import UIKit
import ShuiShuiLogic

/// Vertical scrollable candidate pinyin column replacing Col 0 in T9 mode while composing.
/// Backed by GlassSurfaceView matching T9's exact outer corner radius, with recycled lightweight row views.
@MainActor
public final class T9PinyinSidebarView: UIView {
    public var onSelectSyllable: ((T9SyllableCandidate) -> Void)?
    public var onToggleSingleCharFilter: (() -> Void)?
    public private(set) var showsSingleCharFilter: Bool = false
    public private(set) var isSingleCharFilterActive: Bool = false

    private final class SidebarRow {
        let container = UIView()
        let button = UIButton(type: .custom)
        let divider = UIView()

        init(target: Any, action: Selector) {
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.titleLabel?.lineBreakMode = .byClipping
            button.addTarget(target, action: action, for: .touchUpInside)
            container.addSubview(button)

            divider.isUserInteractionEnabled = false
            container.addSubview(divider)
        }
    }

    private let glassView = GlassSurfaceView(usesLiveGlass: false)
    private let scrollView = SidebarScrollView()
    private let selectionPill = UIView()
    private let footerDivider = UIView()
    private let singleCharButton = UIButton(type: .custom)
    private var rowPool: [SidebarRow] = []
    private var candidates: [T9SyllableCandidate] = []
    private var currentTheme: KeyboardThemeTokens = .light
    private let itemHeight: CGFloat = 42
    private let footerHeight: CGFloat = 42

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerCurve = .continuous

        addSubview(glassView)

        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.layer.cornerCurve = .continuous
        scrollView.clipsToBounds = true
        addSubview(scrollView)

        selectionPill.isUserInteractionEnabled = false
        selectionPill.layer.cornerCurve = .continuous
        selectionPill.isHidden = true
        scrollView.addSubview(selectionPill)

        footerDivider.isUserInteractionEnabled = false
        footerDivider.isHidden = true
        addSubview(footerDivider)

        singleCharButton.setTitle("单字", for: .normal)
        singleCharButton.titleLabel?.adjustsFontSizeToFitWidth = true
        singleCharButton.titleLabel?.minimumScaleFactor = 0.8
        singleCharButton.titleLabel?.lineBreakMode = .byClipping
        singleCharButton.layer.cornerCurve = .continuous
        singleCharButton.accessibilityLabel = "筛选单字"
        singleCharButton.isHidden = true
        singleCharButton.addTarget(self, action: #selector(handleSingleCharFilterTap), for: .touchUpInside)
        addSubview(singleCharButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        if showsSingleCharFilter {
            let footerH = min(footerHeight, bounds.height)
            let scrollH = max(0, bounds.height - footerH)
            scrollView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: scrollH)
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
            let hairline = 1.0 / scale
            footerDivider.frame = CGRect(x: 8, y: scrollH, width: max(0, bounds.width - 16), height: hairline)
            let inset = CGFloat(currentTheme.sidebarInset)
            singleCharButton.frame = CGRect(
                x: inset,
                y: scrollH + inset * 0.65,
                width: max(0, bounds.width - inset * 2),
                height: max(0, footerH - inset * 1.3)
            )
        } else {
            scrollView.frame = bounds
            footerDivider.frame = .zero
            singleCharButton.frame = .zero
        }
        layoutRows()
    }

    public func update(
        candidates: [T9SyllableCandidate],
        theme: KeyboardThemeTokens,
        animated: Bool = true,
        showsSingleCharFilter: Bool = false,
        isSingleCharFilterActive: Bool = false
    ) {
        let prevPinyins = self.candidates.map(\.pinyin)
        let nextPinyins = candidates.map(\.pinyin)
        let pinyinsChanged = (prevPinyins != nextPinyins)
        let changed = (self.candidates != candidates)
        let themeChanged = self.currentTheme != theme
        let filterVisibilityChanged = self.showsSingleCharFilter != showsSingleCharFilter
        let filterStateChanged = self.isSingleCharFilterActive != isSingleCharFilterActive
        let hadSelection = !selectionPill.isHidden && selectionPill.bounds.width > 0
        self.candidates = candidates
        self.currentTheme = theme
        self.showsSingleCharFilter = showsSingleCharFilter
        self.isSingleCharFilterActive = isSingleCharFilterActive
        footerDivider.isHidden = !showsSingleCharFilter
        singleCharButton.isHidden = !showsSingleCharFilter

        let radius = CGFloat(theme.t9CornerRadius)
        layer.cornerRadius = radius
        scrollView.layer.cornerRadius = radius
        glassView.apply(
            style: .function,
            theme: theme,
            cornerRadius: radius,
            gridEdges: theme.isSeamlessGrid ? [.right, .bottom] : [],
            showsFlatFill: false // Each scrollable button paints its own area.
        )

        if changed {
            syncRowPool()
            if pinyinsChanged {
                scrollView.setContentOffset(.zero, animated: false)
            }
        }
        restyleItems()
        let shouldAnimateFooter = animated && filterStateChanged && !themeChanged
            && !UIAccessibility.isReduceMotionEnabled && window != nil
        restyleFooter(animated: shouldAnimateFooter)
        if filterVisibilityChanged {
            setNeedsLayout()
        }
        let shouldAnimatePill = animated && hadSelection && !pinyinsChanged && !themeChanged
            && !UIAccessibility.isReduceMotionEnabled && window != nil
        layoutRows(animateSelectionPill: shouldAnimatePill)
    }

    private func syncRowPool() {
        while rowPool.count < candidates.count {
            let row = SidebarRow(target: self, action: #selector(handleButtonTap(_:)))
            scrollView.addSubview(row.container)
            rowPool.append(row)
        }
        for (idx, row) in rowPool.enumerated() {
            if idx < candidates.count {
                row.container.isHidden = false
                row.button.tag = idx
                row.button.setTitle(candidates[idx].pinyin, for: .normal)
                row.button.accessibilityLabel = candidates[idx].pinyin
            } else {
                row.container.isHidden = true
            }
        }
    }

    private func layoutRows(animateSelectionPill: Bool = false) {
        let w = scrollView.bounds.width
        let inset = CGFloat(currentTheme.sidebarInset)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairline = 1.0 / scale
        for idx in 0..<candidates.count {
            guard idx < rowPool.count else { break }
            let row = rowPool[idx]
            row.container.frame = CGRect(x: 0, y: CGFloat(idx) * itemHeight, width: w, height: itemHeight)
            row.button.frame = row.container.bounds
            row.divider.frame = CGRect(x: 8, y: itemHeight - hairline, width: max(0, w - 16), height: hairline)
        }
        scrollView.contentSize = CGSize(width: w, height: CGFloat(candidates.count) * itemHeight)

        if let selectedIdx = candidates.firstIndex(where: \.isSelected), w > 0 {
            let targetFrame = CGRect(
                x: inset,
                y: CGFloat(selectedIdx) * itemHeight + inset * 0.65,
                width: max(0, w - inset * 2),
                height: max(0, itemHeight - inset * 1.3)
            )
            selectionPill.isHidden = false
            scrollView.sendSubviewToBack(selectionPill)
            if animateSelectionPill && selectionPill.frame != targetFrame {
                UIView.animate(
                    withDuration: 0.18,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.3,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.selectionPill.frame = targetFrame
                }
            } else {
                selectionPill.layer.removeAllAnimations()
                selectionPill.frame = targetFrame
            }
        } else {
            selectionPill.layer.removeAllAnimations()
            selectionPill.isHidden = true
        }
    }

    private func restyleItems() {
        let pillRadius = CGFloat(currentTheme.sidebarPillCornerRadius)
        let fill = currentTheme.controlUnderlay
        let invertedFunctionSurface = !currentTheme.isSeamlessGrid && currentTheme.functionKeyText != currentTheme.primaryText
        selectionPill.layer.cornerRadius = pillRadius
        selectionPill.backgroundColor = invertedFunctionSurface
            ? UIColor(currentTheme.functionKeyText)
            : UIColor(currentTheme.accentBackground).withAlphaComponent(currentTheme.isDark ? 0.22 : 0.14)

        for idx in 0..<candidates.count {
            guard idx < rowPool.count else { break }
            let row = rowPool[idx]
            let candidate = candidates[idx]
            row.button.backgroundColor = fill

            if candidate.isSelected {
                row.button.titleLabel?.font = .systemFont(ofSize: 15.5, weight: .semibold)
                if invertedFunctionSurface {
                    let fg = UIColor(currentTheme.functionKeyBackground)
                    row.button.setTitleColor(fg, for: .normal)
                    row.button.setTitleColor(fg.withAlphaComponent(0.72), for: .highlighted)
                } else {
                    let fg = UIColor(currentTheme.accentBackground)
                    row.button.setTitleColor(fg, for: .normal)
                    row.button.setTitleColor(fg.withAlphaComponent(0.72), for: .highlighted)
                }
            } else {
                row.button.titleLabel?.font = .systemFont(ofSize: 15.5, weight: .regular)
                let normalColor = invertedFunctionSurface ? currentTheme.functionKeyText : currentTheme.primaryText
                let fg = UIColor(normalColor)
                row.button.setTitleColor(fg, for: .normal)
                row.button.setTitleColor(fg.withAlphaComponent(0.55), for: .highlighted)
            }

            let isLast = idx >= candidates.count - 1
            let nextSelected = !isLast && candidates[idx + 1].isSelected
            row.divider.isHidden = isLast || candidate.isSelected || nextSelected
            row.divider.backgroundColor = invertedFunctionSurface
                ? UIColor(currentTheme.functionKeyText).withAlphaComponent(0.22)
                : UIColor(currentTheme.hairlineDivider)
        }
    }

    private func restyleFooter(animated: Bool = false) {
        let pillRadius = CGFloat(currentTheme.sidebarPillCornerRadius)
        let invertedFunctionSurface = !currentTheme.isSeamlessGrid && currentTheme.functionKeyText != currentTheme.primaryText
        singleCharButton.layer.cornerRadius = pillRadius
        footerDivider.backgroundColor = invertedFunctionSurface
            ? UIColor(currentTheme.functionKeyText).withAlphaComponent(0.22)
            : UIColor(currentTheme.hairlineDivider)
        singleCharButton.accessibilityTraits = isSingleCharFilterActive ? [.button, .selected] : [.button]

        let applyColors = { [weak self] in
            guard let self else { return }
            if self.isSingleCharFilterActive {
                self.singleCharButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
                let bg = invertedFunctionSurface
                    ? UIColor(self.currentTheme.functionKeyText)
                    : UIColor(self.currentTheme.accentBackground)
                let fg = invertedFunctionSurface
                    ? UIColor(self.currentTheme.functionKeyBackground)
                    : UIColor(self.currentTheme.accentText)
                self.singleCharButton.backgroundColor = bg
                self.singleCharButton.setTitleColor(fg, for: .normal)
                self.singleCharButton.setTitleColor(fg.withAlphaComponent(0.75), for: .highlighted)
            } else {
                self.singleCharButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .medium)
                let fg = UIColor(invertedFunctionSurface ? self.currentTheme.functionKeyText : self.currentTheme.primaryText)
                self.singleCharButton.backgroundColor = self.currentTheme.controlUnderlay
                self.singleCharButton.setTitleColor(fg, for: .normal)
                self.singleCharButton.setTitleColor(fg.withAlphaComponent(0.55), for: .highlighted)
            }
        }

        if animated {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState],
                animations: applyColors
            )
        } else {
            applyColors()
        }
    }

    @objc private func handleButtonTap(_ sender: UIButton) {
        guard candidates.indices.contains(sender.tag) else { return }
        onSelectSyllable?(candidates[sender.tag])
    }

    @objc private func handleSingleCharFilterTap() {
        onToggleSingleCharFilter?()
    }
}

@MainActor
private final class SidebarScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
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
