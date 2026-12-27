import UIKit
import ShuiShuiLogic

/// Single reusable popup bubble shown above pressed keycaps (zero view allocation churn),
/// featuring continuous superellipse curvature, exact shadowPath, and crisp micro-pop animation.
@MainActor
public final class KeyPopupBubbleView: UIView {
    private let glassView = GlassSurfaceView()
    private let label = UILabel()
    private let directionalContainer = UIView()
    private let selectionPill = UIView()
    private let leftLabel = UILabel()
    private let upLabel = UILabel()
    private let rightLabel = UILabel()
    private let downLabel = UILabel()

    private var currentRadius: CGFloat = 14
    private var lastShadowBounds: CGRect = .zero
    private var appliedTheme: KeyboardThemeTokens?
    private var activeDirectionalOptions: DirectionalLongPressOptions?
    private var activeDirection: DirectionalLongPressDirection?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        backgroundColor = .clear
        layer.cornerCurve = .continuous
        layer.cornerRadius = currentRadius
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.20
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 5)

        addSubview(glassView)

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.65
        addSubview(label)

        directionalContainer.isHidden = true
        addSubview(directionalContainer)

        selectionPill.isHidden = true
        selectionPill.layer.cornerCurve = .continuous
        selectionPill.layer.cornerRadius = 8
        directionalContainer.addSubview(selectionPill)

        for dirLabel in [leftLabel, upLabel, rightLabel, downLabel] {
            dirLabel.textAlignment = .center
            dirLabel.adjustsFontSizeToFitWidth = true
            dirLabel.minimumScaleFactor = 0.72
            directionalContainer.addSubview(dirLabel)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        label.frame = bounds
        directionalContainer.frame = bounds
        layoutDirectionalSlots()
        if bounds != lastShadowBounds {
            lastShadowBounds = bounds
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: currentRadius).cgPath
        }
    }

    public func apply(theme: KeyboardThemeTokens) {
        guard appliedTheme != theme else { return }
        appliedTheme = theme
        currentRadius = CGFloat(theme.popupCornerRadius)
        layer.cornerRadius = currentRadius
        layer.shadowOpacity = theme.isDark ? 0.45 : 0.18
        glassView.apply(style: .primary, theme: theme, cornerRadius: currentRadius, showsShadow: false)
        label.textColor = UIColor(theme.primaryText)
        selectionPill.backgroundColor = UIColor(theme.accentBackground)
    }

    public func show(text: String, above keyFrame: CGRect, in containerBounds: CGRect, isAccent: Bool = false, theme: KeyboardThemeTokens) {
        apply(theme: theme)
        activeDirectionalOptions = nil
        activeDirection = nil
        directionalContainer.isHidden = true
        label.isHidden = false

        label.text = text
        label.textColor = isAccent ? UIColor(theme.accentBackground) : UIColor(theme.primaryText)
        // The first row has only the toolbar above it. Keep the entire cap visible.
        let width = min(max(0, containerBounds.width - 8), max(66, keyFrame.width + 22))
        let height = min(68, max(0, keyFrame.minY - containerBounds.minY - 6))
        let originX = max(containerBounds.minX + 4, min(containerBounds.maxX - width - 4, keyFrame.midX - width / 2))
        let originY = keyFrame.minY - height - 4
        let fontSize = min(text.count > 1 ? 24 : 36, height * 0.76)
        label.font = .systemFont(ofSize: fontSize, weight: .medium)

        layer.removeAllAnimations()
        transform = .identity
        frame = CGRect(x: originX, y: originY, width: width, height: height)
        isHidden = false
        alpha = 1
    }

    public func showDirectional(
        options: DirectionalLongPressOptions,
        selected: DirectionalLongPressDirection?,
        above keyFrame: CGRect,
        in containerBounds: CGRect,
        theme: KeyboardThemeTokens
    ) {
        let wasDirectional = !isHidden && activeDirectionalOptions != nil
        apply(theme: theme)
        activeDirectionalOptions = options
        activeDirection = selected
        label.isHidden = true
        directionalContainer.isHidden = false

        let hasDown = options.down != nil
        let targetWidth = max(keyFrame.width + 26, 98)
        let width = min(max(0, containerBounds.width - 8), targetWidth)
        let targetHeight: CGFloat = hasDown ? 94 : 74
        let height = min(max(0, containerBounds.height - 8), targetHeight)
        let originX = max(containerBounds.minX + 4, min(containerBounds.maxX - width - 4, keyFrame.midX - width / 2))
        let idealY = keyFrame.minY - height - 4
        let originY = max(containerBounds.minY + 4, min(containerBounds.maxY - height - 4, idealY))

        frame = CGRect(x: originX, y: originY, width: width, height: height)
        isHidden = false
        alpha = 1

        updateDirectionalLabels(options: options, selected: selected, theme: theme)
        layoutDirectionalSlots()

        if !wasDirectional {
            transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.transform = .identity
            }
        }
    }

    private func updateDirectionalLabels(
        options: DirectionalLongPressOptions,
        selected: DirectionalLongPressDirection?,
        theme: KeyboardThemeTokens
    ) {
        let primaryColor = UIColor(theme.primaryText)
        let accentTextColor = UIColor(theme.accentText)
        let pairs: [(UILabel, String?, DirectionalLongPressDirection)] = [
            (leftLabel, options.left, .left),
            (upLabel, options.up, .up),
            (rightLabel, options.right, .right),
            (downLabel, options.down, .down),
        ]

        for (dirLabel, text, dir) in pairs {
            guard let text else {
                dirLabel.isHidden = true
                dirLabel.text = nil
                continue
            }
            dirLabel.isHidden = false
            dirLabel.text = text
            let isSelected = (selected == dir)
            dirLabel.textColor = isSelected ? accentTextColor : primaryColor
            dirLabel.font = .systemFont(ofSize: isSelected ? 20 : 18, weight: isSelected ? .semibold : .medium)
        }
    }

    private func layoutDirectionalSlots() {
        guard let options = activeDirectionalOptions,
              directionalContainer.bounds.width > 12,
              directionalContainer.bounds.height > 12 else {
            selectionPill.isHidden = true
            return
        }

        let insetRect = directionalContainer.bounds.insetBy(dx: 6, dy: 6)
        let hasDown = options.down != nil
        let cellW = insetRect.width / 3.0
        let cellH = insetRect.height / (hasDown ? 3.0 : 2.0)

        func slotFrame(col: Int, row: Int) -> CGRect {
            CGRect(
                x: insetRect.minX + CGFloat(col) * cellW,
                y: insetRect.minY + CGFloat(row) * cellH,
                width: cellW,
                height: cellH
            )
        }

        let upFrame = slotFrame(col: 1, row: 0)
        let leftFrame = slotFrame(col: 0, row: 1)
        let rightFrame = slotFrame(col: 2, row: 1)
        let downFrame = hasDown ? slotFrame(col: 1, row: 2) : .zero

        func opticalFrame(_ base: CGRect, text: String?) -> CGRect {
            guard text == "，" || text == "。" else { return base }
            return base.offsetBy(dx: 2.5, dy: 0)
        }

        upLabel.frame = opticalFrame(upFrame, text: options.up)
        leftLabel.frame = opticalFrame(leftFrame, text: options.left)
        rightLabel.frame = opticalFrame(rightFrame, text: options.right)
        downLabel.frame = opticalFrame(downFrame, text: options.down)

        guard let selected = activeDirection else {
            selectionPill.isHidden = true
            return
        }

        let targetSlot: CGRect
        switch selected {
        case .left: targetSlot = leftFrame
        case .up: targetSlot = upFrame
        case .right: targetSlot = rightFrame
        case .down: targetSlot = downFrame
        }
        guard !targetSlot.isEmpty else {
            selectionPill.isHidden = true
            return
        }
        selectionPill.isHidden = false
        selectionPill.frame = targetSlot.insetBy(dx: 1, dy: 1)
    }

    public func hide() {
        isHidden = true
        activeDirectionalOptions = nil
        activeDirection = nil
        directionalContainer.isHidden = true
        selectionPill.isHidden = true
        label.isHidden = false
        transform = .identity
    }
}
