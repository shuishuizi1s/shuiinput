import UIKit
import ShuiShuiLogic

/// Plan-C minimalist white squircle segmented mode switcher (no redundant brand dot).
@MainActor
final class ModeSwitcherView: UIView {
    weak var delegate: TopBarViewDelegate?
    private let surface = GlassSurfaceView()
    private let selection = UIView()
    private let modes = InputMode.allCases.map { _ in UIButton(type: .custom) }
    private var currentTheme: KeyboardThemeTokens = .light

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(surface)
        selection.isUserInteractionEnabled = false
        selection.layer.cornerCurve = .continuous
        addSubview(selection)

        for (mode, button) in zip(InputMode.allCases, modes) {
            button.setTitle(mode.shortTitle, for: .normal)
            button.accessibilityLabel = mode.displayName
            button.addGestureRecognizer(ImmediateControlTapRecognizer { [weak self] _ in
                self?.delegate?.topBarDidSelectMode(mode)
            } onEnd: {})
            button.addAction(UIAction { [weak self] _ in
                self?.delegate?.topBarDidSelectMode(mode)
            }, for: .touchDown)
            button.addAction(UIAction { [weak self] _ in
                self?.delegate?.topBarDidSelectMode(mode)
            }, for: .touchUpInside)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(mode: InputMode, enabled: [InputMode], theme: KeyboardThemeTokens) {
        let wasHidden = selection.isHidden
        let wasSeamless = currentTheme.isSeamlessGrid
        self.currentTheme = theme
        let isSeamless = theme.isSeamlessGrid

        surface.isHidden = isSeamless
        if isSeamless {
            selection.layer.cornerRadius = 1
            selection.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            selection.backgroundColor = UIColor(theme.accentBackground)
        } else {
            let outerRadius: CGFloat = theme.usesCapsuleBrand ? 10 : 8
            let innerRadius: CGFloat = max(5, outerRadius - 3)
            surface.apply(style: .primary, theme: theme, cornerRadius: outerRadius)
            selection.layer.cornerRadius = innerRadius
            selection.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            selection.backgroundColor = theme.isDark
                ? UIColor.white.withAlphaComponent(0.18)
                : UIColor(theme.primaryText).withAlphaComponent(0.09)
        }

        let activeColor = UIColor(theme.primaryText)
        let inactiveColor = isSeamless
            ? UIColor(theme.secondaryText)
            : UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.56 : 0.52)

        for (item, button) in zip(InputMode.allCases, modes) {
            button.isHidden = !enabled.contains(item)
            button.isEnabled = !button.isHidden
            button.isSelected = !button.isHidden && item == mode
            if isSeamless {
                button.titleLabel?.font = .systemFont(ofSize: 14, weight: button.isSelected ? .semibold : .regular)
            } else {
                button.titleLabel?.font = .systemFont(ofSize: 13.5, weight: button.isSelected ? .semibold : .medium)
            }
            button.setTitleColor(inactiveColor, for: .normal)
            button.setTitleColor(activeColor, for: .selected)
            button.setTitleColor(activeColor, for: .highlighted)
        }

        if wasSeamless != isSeamless {
            setNeedsLayout()
        } else if !wasHidden && bounds.width > 10 {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.layoutSelection()
            }
        } else {
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let isSeamless = currentTheme.isSeamlessGrid

        if !isSeamless {
            let barH: CGFloat = 31
            let barY = KeyboardThemeResolver.pixelAlign(bounds.midY - barH * 0.5, scale: scale)
            surface.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: barY, width: bounds.width, height: barH),
                scale: scale
            )
        }

        let visibleModes = modes.filter { !$0.isHidden }
        guard !visibleModes.isEmpty else {
            selection.isHidden = true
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
        layoutSelection()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        let visibleModes = modes.filter { !$0.isHidden }
        guard let first = visibleModes.first, let last = visibleModes.last else { return hit }
        if point.x < first.frame.minX { return first }
        if point.x >= last.frame.maxX { return last }
        return hit
    }

    private func layoutSelection() {
        let visibleModes = modes.filter { !$0.isHidden }
        guard let selectedButton = visibleModes.first(where: { $0.isSelected }) else {
            selection.isHidden = true
            return
        }
        selection.isHidden = false
        if currentTheme.isSeamlessGrid {
            let barH: CGFloat = 2
            let hInset: CGFloat = 7
            let w = max(10, selectedButton.frame.width - hInset * 2)
            selection.frame = CGRect(
                x: selectedButton.frame.minX + (selectedButton.frame.width - w) * 0.5,
                y: bounds.height - barH,
                width: w,
                height: barH
            )
        } else {
            let inset: CGFloat = 3
            let barH = surface.frame.height
            let selH = max(0, barH - inset * 2)
            selection.frame = CGRect(
                x: selectedButton.frame.minX,
                y: surface.frame.minY + inset,
                width: selectedButton.frame.width,
                height: selH
            )
        }
    }
}
