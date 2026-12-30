import UIKit
import ShuiShuiLogic

@MainActor
final class TopBarSelectionView: UIView {
    func applyUnderline(theme: KeyboardThemeTokens) {
        layer.cornerRadius = 1
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        backgroundColor = UIColor(theme.accentBackground)
    }

    func layoutUnderline(in slot: CGRect) {
        let height: CGFloat = 2
        let width = max(10, slot.width - 2 * 7)
        frame = CGRect(x: slot.midX - width * 0.5, y: slot.maxY - height, width: width, height: height)
    }
}

@MainActor
private final class ModeSwitcherButton: UIButton {
    var usesPressScale: Bool = false

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted, usesPressScale {
                updatePressAppearance(scale: 0.94)
            }
        }
    }
}

/// Plan-C minimalist white squircle segmented mode switcher (no redundant brand dot).
@MainActor
final class ModeSwitcherView: UIView {
    weak var delegate: TopBarViewDelegate?
    var hitTestEdgeInsets: UIEdgeInsets = .zero
    private let surface = GlassSurfaceView(usesLiveGlass: false)
    private let selection = TopBarSelectionView()
    private let modes = InputMode.allCases.map { _ in ModeSwitcherButton(type: .custom) }
    private let dividers = (0..<max(0, InputMode.allCases.count - 1)).map { _ in CALayer() }
    private var currentTheme: KeyboardThemeTokens = .light
    private var lastEnabledModes: [InputMode] = []
    private var lastLaidOutBounds: CGRect = .zero
    private var lastLaidOutSeamless: Bool?
    private var selectionAnimationGeneration: UInt64 = 0
    private var isAnimatingSelection: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(surface)
        selection.isUserInteractionEnabled = false
        selection.layer.cornerCurve = .continuous
        addSubview(selection)
        for divider in dividers {
            divider.isHidden = true
            layer.addSublayer(divider)
        }

        for (mode, button) in zip(InputMode.allCases, modes) {
            button.setTitle(mode.shortTitle, for: .normal)
            button.accessibilityLabel = mode.displayName
            button.installKeyboardPress { [weak self] in
                self?.delegate?.topBarDidSelectMode(mode)
            }
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(mode: InputMode, enabled: [InputMode], theme: KeyboardThemeTokens, animated: Bool = false) {
        let wasSeamless = currentTheme.isSeamlessGrid
        let enabledChanged = lastEnabledModes != enabled
        let previouslyHadSelection = !selection.isHidden && selection.frame.width > 0
        self.currentTheme = theme
        self.lastEnabledModes = enabled
        let isSeamless = theme.isSeamlessGrid

        surface.isHidden = true
        if isSeamless {
            selection.layer.borderWidth = 0
            selection.layer.borderColor = nil
            selection.layer.shadowOpacity = 0
            selection.applyUnderline(theme: theme)
        } else {
            let pillRadius: CGFloat = theme.usesCapsuleBrand ? 9.0 : (theme.isPureFlat ? 6.0 : 8.0)
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
            selection.layer.cornerRadius = pillRadius
            selection.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            selection.backgroundColor = UIColor(theme.keyBackground)
            if theme.isPureFlat {
                if theme.keyBorderWidth > 0 && theme.keyBorderAlpha > 0 {
                    selection.layer.borderWidth = (CGFloat(theme.keyBorderWidth) * scale).rounded() / scale
                    selection.layer.borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor
                } else {
                    selection.layer.borderWidth = 0
                    selection.layer.borderColor = nil
                }
                selection.layer.shadowOpacity = 0
            } else {
                selection.layer.borderWidth = 1.0 / scale
                selection.layer.borderColor = theme.isDark
                    ? UIColor.white.withAlphaComponent(0.12).cgColor
                    : UIColor(theme.keyBorder).withAlphaComponent(0.08).cgColor
                selection.layer.shadowColor = UIColor.black.cgColor
                selection.layer.shadowOpacity = theme.isDark ? 0.36 : 0.12
                selection.layer.shadowRadius = 2.0
                selection.layer.shadowOffset = CGSize(width: 0, height: 1.0)
            }
        }

        let buttonFill = isSeamless ? theme.controlUnderlay : KeyboardThemeResolver.touchUnderlay
        backgroundColor = isSeamless ? .clear : KeyboardThemeResolver.touchUnderlay
        let activeColor = UIColor(theme.primaryText)
        let inactiveColor = UIColor(theme.secondaryText)

        for (item, button) in zip(InputMode.allCases, modes) {
            button.isHidden = !enabled.contains(item)
            button.backgroundColor = buttonFill
            button.usesPressScale = !isSeamless
            if isSeamless {
                button.layer.sublayerTransform = CATransform3DIdentity
            }
            button.isEnabled = !button.isHidden
            button.isSelected = !button.isHidden && item == mode
            if isSeamless {
                button.titleLabel?.font = .systemFont(ofSize: 16.5, weight: button.isSelected ? .semibold : .regular)
            } else {
                button.titleLabel?.font = .systemFont(ofSize: 16.0, weight: button.isSelected ? .semibold : .medium)
            }
            button.setTitleColor(inactiveColor, for: .normal)
            button.setTitleColor(activeColor, for: .selected)
            button.setTitleColor(activeColor, for: .highlighted)
        }

        let needsRelayout = enabledChanged || wasSeamless != isSeamless || lastLaidOutBounds != bounds || lastLaidOutSeamless != isSeamless
        if !needsRelayout && bounds.width > 0 {
            if animated && previouslyHadSelection && !UIAccessibility.isReduceMotionEnabled {
                selectionAnimationGeneration &+= 1
                let gen = selectionAnimationGeneration
                isAnimatingSelection = true
                UIView.animate(
                    withDuration: 0.14,
                    delay: 0,
                    usingSpringWithDamping: 0.92,
                    initialSpringVelocity: 0.6,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.layoutSelection()
                } completion: { [weak self] _ in
                    guard let self, self.selectionAnimationGeneration == gen else { return }
                    self.isAnimatingSelection = false
                }
            } else {
                selectionAnimationGeneration &+= 1
                isAnimatingSelection = false
                selection.layer.removeAllAnimations()
                layoutSelection()
            }
        } else {
            selectionAnimationGeneration &+= 1
            isAnimatingSelection = false
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let isSeamless = currentTheme.isSeamlessGrid
        let geometryChanged = lastLaidOutBounds != bounds || lastLaidOutSeamless != isSeamless
        lastLaidOutBounds = bounds
        lastLaidOutSeamless = isSeamless

        if !isSeamless {
            let barH: CGFloat = 40
            let barY = KeyboardThemeResolver.pixelAlign(bounds.midY - barH * 0.5, scale: scale)
            surface.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: barY, width: bounds.width, height: barH),
                scale: scale
            )
        }

        let visibleModes = modes.filter { !$0.isHidden }
        guard !visibleModes.isEmpty else {
            selection.isHidden = true
            layoutDividers(visibleModes: [], scale: scale)
            return
        }

        let inset: CGFloat = isSeamless ? 4 : 3
        let innerW = max(0, bounds.width - inset * (isSeamless ? 1 : 2))
        let slotW = innerW / CGFloat(visibleModes.count)
        for (index, button) in visibleModes.enumerated() {
            let x = inset + CGFloat(index) * slotW
            button.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: x, y: 0, width: slotW, height: bounds.height),
                scale: scale
            )
        }
        if !isAnimatingSelection || geometryChanged {
            layoutSelection()
        }
        layoutDividers(visibleModes: visibleModes, scale: scale)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitTestEdgeInsets).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
        guard self.point(inside: point, with: event) else { return nil }
        if let hit = super.hitTest(point, with: event), hit !== self {
            return hit
        }
        let visibleModes = modes.filter { !$0.isHidden }
        return visibleModes.min { abs($0.center.x - point.x) < abs($1.center.x - point.x) } ?? self
    }

    private func layoutSelection() {
        let visibleModes = modes.filter { !$0.isHidden }
        guard let selectedButton = visibleModes.first(where: { $0.isSelected }) else {
            selection.isHidden = true
            return
        }
        selection.isHidden = false
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        if currentTheme.isSeamlessGrid {
            selection.layoutUnderline(in: selectedButton.frame)
        } else {
            let insetX: CGFloat = 2
            let pillH: CGFloat = min(34, max(0, bounds.height - 6))
            let pillY = KeyboardThemeResolver.pixelAlign(bounds.midY - pillH * 0.5, scale: scale)
            selection.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(
                    x: selectedButton.frame.minX + insetX,
                    y: pillY,
                    width: max(0, selectedButton.frame.width - insetX * 2),
                    height: pillH
                ),
                scale: scale
            )
        }
        layoutDividers(visibleModes: visibleModes, scale: scale)
    }

    private func layoutDividers(visibleModes: [UIButton], scale: CGFloat) {
        let isSeamless = currentTheme.isSeamlessGrid
        let px = scale >= 3.0 ? (2.0 / scale) : (1.0 / scale)
        let dividerH: CGFloat = 15
        let dividerY = KeyboardThemeResolver.pixelAlign(bounds.midY - dividerH * 0.5, scale: scale)
        let baseColor = UIColor(currentTheme.hairlineDivider)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, divider) in dividers.enumerated() {
            let isVisible = isSeamless && index + 1 < visibleModes.count
            divider.isHidden = !isVisible
            guard isVisible else { continue }
            let x = KeyboardThemeResolver.pixelAlign(visibleModes[index].frame.maxX - px * 0.5, scale: scale)
            divider.frame = CGRect(x: x, y: dividerY, width: px, height: dividerH)
            divider.cornerRadius = px * 0.5
            divider.backgroundColor = baseColor.cgColor
            divider.opacity = 1.0
        }
        CATransaction.commit()
    }
}
