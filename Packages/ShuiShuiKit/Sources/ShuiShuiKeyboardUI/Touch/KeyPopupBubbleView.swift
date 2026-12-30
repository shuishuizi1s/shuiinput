import UIKit
import ShuiShuiLogic

/// Single reusable popup bubble shown above pressed keycaps (zero view allocation churn),
/// featuring continuous superellipse curvature, theme-coherent glass/pure-flat surfaces,
/// exact shadowPath, and bottom-anchored spring micro-motion.
@MainActor
public final class KeyPopupBubbleView: UIView {
    private let glassView = GlassSurfaceView()
    private let flatSurfaceView = UIView()
    private let label = UILabel()
    private let statusContainer = UIView()
    private let statusIconView = UIImageView()
    private let statusLabel = UILabel()
    private let directionalContainer = UIView()
    private let directionalBackdropView = UIVisualEffectView(effect: nil)
    private let directionalTintView = UIView()
    private let directionalMaskLayer = CAShapeLayer()
    private let directionalBorderLayer = CAShapeLayer()
    private let centerRecessView = UIView()
    private let selectionHighlightView = UIView()
    private let centerLabel = UILabel()
    private let leftLabel = UILabel()
    private let upLabel = UILabel()
    private let rightLabel = UILabel()
    private let downLabel = UILabel()

    private var currentRadius: CGFloat = 14
    private var lastShadowBounds: CGRect = .zero
    private var appliedTheme: KeyboardThemeTokens?
    private var activeDirectionalOptions: DirectionalLongPressOptions?
    private var activeDirection: DirectionalLongPressDirection?
    private var activeCenterTitle: String?
    private var directionalCenterRect: CGRect = .zero
    private var directionalCenterVisualRect: CGRect = .zero
    private var directionalSlotRects: [DirectionalLongPressDirection: CGRect] = [:]
    private var isStatusPillActive = false
    private var statusCornerRadius: CGFloat = 11
    private var hideGeneration: UInt64 = 0
    private var highlightGeneration: UInt64 = 0
    private static let statusSymbolConfig = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)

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

        flatSurfaceView.isUserInteractionEnabled = false
        flatSurfaceView.isHidden = true
        flatSurfaceView.layer.cornerCurve = .continuous
        flatSurfaceView.layer.cornerRadius = currentRadius
        addSubview(flatSurfaceView)

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.65
        addSubview(label)

        statusContainer.isHidden = true
        statusContainer.isUserInteractionEnabled = false
        addSubview(statusContainer)

        statusIconView.contentMode = .scaleAspectFit
        statusContainer.addSubview(statusIconView)

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        statusLabel.textAlignment = .left
        statusLabel.lineBreakMode = .byClipping
        statusContainer.addSubview(statusLabel)

        directionalContainer.isHidden = true
        directionalContainer.backgroundColor = .clear
        directionalContainer.layer.mask = directionalMaskLayer
        addSubview(directionalContainer)

        directionalBackdropView.isUserInteractionEnabled = false
        directionalContainer.addSubview(directionalBackdropView)

        directionalTintView.isUserInteractionEnabled = false
        directionalContainer.addSubview(directionalTintView)

        centerRecessView.isUserInteractionEnabled = false
        centerRecessView.layer.cornerCurve = .continuous
        centerRecessView.layer.cornerRadius = 10
        directionalContainer.addSubview(centerRecessView)

        selectionHighlightView.isHidden = true
        selectionHighlightView.layer.cornerCurve = .continuous
        selectionHighlightView.layer.cornerRadius = 11
        directionalContainer.addSubview(selectionHighlightView)

        centerLabel.textAlignment = .center
        centerLabel.adjustsFontSizeToFitWidth = true
        centerLabel.minimumScaleFactor = 0.72
        directionalContainer.addSubview(centerLabel)

        for dirLabel in [leftLabel, upLabel, rightLabel, downLabel] {
            dirLabel.textAlignment = .center
            dirLabel.adjustsFontSizeToFitWidth = true
            dirLabel.minimumScaleFactor = 0.72
            directionalContainer.addSubview(dirLabel)
        }

        directionalBorderLayer.isHidden = true
        directionalBorderLayer.fillColor = nil
        layer.addSublayer(directionalBorderLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        flatSurfaceView.frame = bounds
        label.frame = bounds
        statusContainer.frame = bounds
        if isStatusPillActive {
            layoutStatusPillContent()
        }
        directionalContainer.frame = bounds
        directionalBackdropView.frame = bounds
        directionalTintView.frame = bounds
        directionalMaskLayer.frame = bounds
        directionalBorderLayer.frame = bounds
        if activeDirectionalOptions != nil {
            layoutDirectionalOverlay(animatedSelection: false, previousDirection: activeDirection)
        } else if bounds != lastShadowBounds {
            lastShadowBounds = bounds
            if appliedTheme?.isPureFlat == true {
                layer.shadowPath = nil
            } else {
                let radius = isStatusPillActive ? statusCornerRadius : currentRadius
                layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
            }
        }
    }

    public func apply(theme: KeyboardThemeTokens) {
        guard appliedTheme != theme else { return }
        appliedTheme = theme
        currentRadius = CGFloat(theme.popupCornerRadius)
        layer.cornerRadius = currentRadius
        flatSurfaceView.layer.cornerRadius = currentRadius
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        if theme.isPureFlat {
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.shadowOffset = .zero
            layer.shadowPath = nil
        } else {
            layer.shadowOpacity = theme.isDark ? 0.45 : 0.18
            glassView.apply(style: .primary, theme: theme, cornerRadius: currentRadius, showsShadow: false)
        }
        label.textColor = UIColor(theme.primaryText)

        if theme.isPureFlat {
            directionalBackdropView.effect = nil
            let isHighContrastMono = (theme.style == .pureMono || theme.style == .pianoBW)
            let flatDirectionalFill: RGBAColor = (!isHighContrastMono && theme.isDark)
                ? theme.keyPressedBackground
                : theme.keyBackground
            directionalTintView.backgroundColor = UIColor(flatDirectionalFill)
            if isHighContrastMono {
                directionalBorderLayer.strokeColor = UIColor(theme.keyBorder).cgColor
                directionalBorderLayer.lineWidth = KeyboardThemeResolver.pixelAlign(
                    max(1.25, CGFloat(theme.keyBorderWidth)),
                    scale: scale
                )
            } else {
                directionalBorderLayer.strokeColor = UIColor(theme.keyBorder)
                    .withAlphaComponent(theme.isDark ? 0.24 : 0.18).cgColor
                directionalBorderLayer.lineWidth = KeyboardThemeResolver.pixelAlign(1.0, scale: scale)
            }
        } else {
            directionalBackdropView.effect = UIBlurEffect(
                style: theme.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight
            )
            directionalTintView.backgroundColor = UIColor(theme.keyBackground)
                .withAlphaComponent(theme.isDark ? 0.62 : 0.78)
            directionalBorderLayer.strokeColor = UIColor(theme.keyBorder)
                .withAlphaComponent(theme.isDark ? 0.20 : 0.12).cgColor
            directionalBorderLayer.lineWidth = max(1.0 / scale, 0.67)
        }

        centerRecessView.backgroundColor = UIColor(theme.primaryText)
            .withAlphaComponent(theme.isDark ? 0.08 : 0.055)

        let accentColor = UIColor(theme.accentBackground)
        selectionHighlightView.backgroundColor = accentColor
        if theme.isPureFlat {
            selectionHighlightView.layer.shadowOpacity = 0
        } else {
            selectionHighlightView.layer.shadowColor = accentColor.cgColor
            selectionHighlightView.layer.shadowOpacity = theme.isDark ? 0.36 : 0.26
            selectionHighlightView.layer.shadowRadius = 6
            selectionHighlightView.layer.shadowOffset = CGSize(width: 0, height: 2)
        }
    }

    public func show(text: String, above keyFrame: CGRect, in containerBounds: CGRect, isAccent: Bool = false, theme: KeyboardThemeTokens) {
        apply(theme: theme)
        activeDirectionalOptions = nil
        activeDirection = nil
        activeCenterTitle = nil
        directionalCenterRect = .zero
        directionalCenterVisualRect = .zero
        directionalSlotRects.removeAll(keepingCapacity: true)
        isStatusPillActive = false
        statusContainer.isHidden = true
        layer.cornerRadius = currentRadius
        directionalBorderLayer.isHidden = true
        directionalContainer.isHidden = true
        label.isHidden = false

        label.text = text
        configureSurface(for: theme, cornerRadius: currentRadius, isAccent: isAccent, isStatusPill: false)
        // The first row has only the toolbar above it. Keep the entire cap visible.
        let width = min(max(0, containerBounds.width - 8), max(66, keyFrame.width + 22))
        let height = min(68, max(0, keyFrame.minY - containerBounds.minY - 6))
        let originX = max(containerBounds.minX + 4, min(containerBounds.maxX - width - 4, keyFrame.midX - width / 2))
        let originY = keyFrame.minY - height - 4
        let fontSize = min(text.count > 1 ? 24 : 36, height * 0.76)
        label.font = .systemFont(ofSize: fontSize, weight: .medium)

        hideGeneration &+= 1
        layer.removeAllAnimations()
        let newFrame = CGRect(x: originX, y: originY, width: width, height: height)
        let sizeChanged = frame.size != newFrame.size
        transform = .identity
        frame = newFrame
        if sizeChanged {
            lastShadowBounds = .zero
        }
        isHidden = false
        alpha = 1
        transform = bottomAnchoredTransform(height: height, scaleX: 0.88, scaleY: 0.84, extraY: 2.0)
        UIView.animate(
            withDuration: 0.11,
            delay: 0,
            usingSpringWithDamping: 0.78,
            initialSpringVelocity: 0.6,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.transform = .identity
        }
    }

    private func bottomAnchoredTransform(height: CGFloat, scaleX: CGFloat, scaleY: CGFloat, extraY: CGFloat) -> CGAffineTransform {
        let pivotShiftY = (1.0 - scaleY) * (height * 0.5) + extraY
        return CGAffineTransform(translationX: 0, y: pivotShiftY).scaledBy(x: scaleX, y: scaleY)
    }

    private func configureSurface(
        for theme: KeyboardThemeTokens,
        cornerRadius: CGFloat,
        isAccent: Bool,
        isStatusPill: Bool
    ) {
        if theme.isPureFlat {
            glassView.isHidden = true
            flatSurfaceView.isHidden = false
            flatSurfaceView.layer.cornerRadius = cornerRadius
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.shadowOffset = .zero
            layer.shadowPath = nil

            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
            let isHighContrastMono = (theme.style == .pureMono || theme.style == .pianoBW)
            if isStatusPill {
                let pillFill = theme.style == .pianoBW
                    ? theme.functionKeyBackground
                    : (theme.isDark && !isHighContrastMono ? theme.keyPressedBackground : theme.keyBackground)
                flatSurfaceView.backgroundColor = UIColor(pillFill)
                if isHighContrastMono {
                    flatSurfaceView.layer.borderColor = UIColor(theme.keyBorder).cgColor
                    flatSurfaceView.layer.borderWidth = KeyboardThemeResolver.pixelAlign(1.25, scale: scale)
                } else {
                    flatSurfaceView.layer.borderColor = UIColor(theme.keyBorder)
                        .withAlphaComponent(theme.isDark ? 0.22 : 0.18).cgColor
                    flatSurfaceView.layer.borderWidth = KeyboardThemeResolver.pixelAlign(1.0, scale: scale)
                }
            } else if isAccent {
                flatSurfaceView.backgroundColor = UIColor(theme.accentBackground)
                flatSurfaceView.layer.borderColor = UIColor(theme.accentBorder).cgColor
                flatSurfaceView.layer.borderWidth = isHighContrastMono
                    ? KeyboardThemeResolver.pixelAlign(1.25, scale: scale)
                    : 0
                label.textColor = UIColor(theme.accentText)
            } else if isHighContrastMono {
                // Invert against neighboring unpressed keys so the bubble separates cleanly with zero shadow.
                flatSurfaceView.backgroundColor = UIColor(theme.keyPressedBackground)
                flatSurfaceView.layer.borderColor = UIColor(theme.keyBorder).cgColor
                flatSurfaceView.layer.borderWidth = KeyboardThemeResolver.pixelAlign(1.25, scale: scale)
                label.textColor = UIColor(theme.keyPressedText ?? theme.primaryText)
            } else {
                let surfaceToken = theme.isDark ? theme.keyPressedBackground : theme.keyBackground
                flatSurfaceView.backgroundColor = UIColor(surfaceToken)
                flatSurfaceView.layer.borderColor = UIColor(theme.keyBorder)
                    .withAlphaComponent(theme.isDark ? 0.22 : 0.18).cgColor
                flatSurfaceView.layer.borderWidth = KeyboardThemeResolver.pixelAlign(1.0, scale: scale)
                label.textColor = UIColor(theme.primaryText)
            }
        } else {
            flatSurfaceView.isHidden = true
            glassView.isHidden = false
            layer.shadowOpacity = theme.isDark ? 0.45 : 0.18
            layer.shadowRadius = 10
            layer.shadowOffset = CGSize(width: 0, height: 5)
            glassView.apply(style: .primary, theme: theme, cornerRadius: cornerRadius, showsShadow: false)
            if !isStatusPill {
                label.textColor = isAccent ? UIColor(theme.accentBackground) : UIColor(theme.primaryText)
            }
        }
    }

    public func showDirectional(
        options: DirectionalLongPressOptions,
        selected: DirectionalLongPressDirection?,
        centerTitle: String? = nil,
        above keyFrame: CGRect,
        in containerBounds: CGRect,
        theme: KeyboardThemeTokens
    ) {
        let wasDirectional = !isHidden && activeDirectionalOptions != nil
        let previousDirection = wasDirectional ? activeDirection : nil
        apply(theme: theme)
        activeDirectionalOptions = options
        activeDirection = selected
        activeCenterTitle = centerTitle
        isStatusPillActive = false
        statusContainer.isHidden = true
        glassView.isHidden = true
        flatSurfaceView.isHidden = true
        label.isHidden = true
        directionalBorderLayer.isHidden = false
        directionalContainer.isHidden = false

        layer.shadowOpacity = theme.isPureFlat ? 0 : (theme.isDark ? 0.44 : 0.16)
        layer.shadowRadius = theme.isPureFlat ? 0 : 14
        layer.shadowOffset = theme.isPureFlat ? .zero : CGSize(width: 0, height: 6)

        // Sculpted arm proportions: noticeably slimmer than full key+gap so the cross
        // feels light and integrated while keeping generous thumb targets.
        let armW = max(46, (keyFrame.width * 0.78).rounded())
        let armH = max(40, (keyFrame.height * 0.94).rounded())
        let hasDown = options.down != nil

        let minX = max(containerBounds.minX + 2, keyFrame.minX - armW)
        let maxX = min(containerBounds.maxX - 2, keyFrame.maxX + armW)
        let minY = max(containerBounds.minY + 2, keyFrame.minY - armH)
        let maxY = hasDown
            ? min(containerBounds.maxY - 2, keyFrame.maxY + armH)
            : min(containerBounds.maxY - 2, keyFrame.maxY)

        let unionFrame = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
        directionalCenterRect = CGRect(
            x: keyFrame.minX - unionFrame.minX,
            y: keyFrame.minY - unionFrame.minY,
            width: keyFrame.width,
            height: keyFrame.height
        )

        hideGeneration &+= 1
        if !wasDirectional {
            layer.removeAllAnimations()
            transform = .identity
        }
        frame = unionFrame
        isHidden = false
        alpha = 1

        updateDirectionalLabels(
            options: options,
            selected: selected,
            centerTitle: centerTitle,
            theme: theme,
            animated: wasDirectional
        )
        layoutDirectionalOverlay(animatedSelection: wasDirectional, previousDirection: previousDirection)

        if !wasDirectional {
            alpha = 0
            transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
            UIView.animate(
                withDuration: 0.20,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.45,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.alpha = 1
                self.transform = .identity
            }
        }
    }

    private func updateDirectionalLabels(
        options: DirectionalLongPressOptions,
        selected: DirectionalLongPressDirection?,
        centerTitle: String?,
        theme: KeyboardThemeTokens,
        animated: Bool
    ) {
        let primaryColor = UIColor(theme.primaryText)
        let selectedTextColor = UIColor(theme.accentText)

        let hasSelection = (selected != nil)
        if let centerTitle, !centerTitle.isEmpty {
            centerLabel.isHidden = false
            centerLabel.attributedText = NSAttributedString(
                string: centerTitle,
                attributes: [
                    .font: UIFont.systemFont(ofSize: centerTitle.count >= 4 ? 11.5 : 12.5, weight: .medium),
                    .foregroundColor: UIColor(theme.secondaryText),
                    .kern: 0.5,
                ]
            )
            centerRecessView.isHidden = false
            let targetCenterAlpha: CGFloat = hasSelection ? 0.55 : 1.0
            if animated {
                UIView.animate(
                    withDuration: 0.14,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.centerLabel.alpha = targetCenterAlpha
                }
            } else {
                centerLabel.alpha = targetCenterAlpha
            }
        } else {
            centerLabel.isHidden = true
            centerLabel.attributedText = nil
            centerLabel.alpha = 1
            centerRecessView.isHidden = true
        }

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
                dirLabel.alpha = 1
                dirLabel.transform = .identity
                continue
            }
            dirLabel.isHidden = false
            dirLabel.text = text
            let isSelected = (selected == dir)
            dirLabel.textColor = isSelected ? selectedTextColor : primaryColor
            dirLabel.font = .systemFont(ofSize: isSelected ? 20.5 : 19.5, weight: isSelected ? .semibold : .regular)
            let targetTransform: CGAffineTransform = isSelected
                ? CGAffineTransform(scaleX: 1.08, y: 1.08)
                : (hasSelection ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity)
            let targetAlpha: CGFloat = (!hasSelection || isSelected) ? 1.0 : 0.46
            if animated {
                UIView.animate(
                    withDuration: 0.14,
                    delay: 0,
                    usingSpringWithDamping: 0.80,
                    initialSpringVelocity: 0.3,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    dirLabel.transform = targetTransform
                    dirLabel.alpha = targetAlpha
                }
            } else {
                dirLabel.transform = targetTransform
                dirLabel.alpha = targetAlpha
            }
        }
    }

    private func layoutDirectionalOverlay(
        animatedSelection: Bool,
        previousDirection: DirectionalLongPressDirection?
    ) {
        guard let options = activeDirectionalOptions,
              bounds.width > 12,
              bounds.height > 12 else {
            selectionHighlightView.isHidden = true
            return
        }

        let c = directionalCenterRect
        let hasDown = options.down != nil
        let x0: CGFloat = 0
        let x1 = max(x0, min(bounds.width, c.minX))
        let x2 = max(x1, min(bounds.width, c.maxX))
        let x3 = bounds.width
        let y0: CGFloat = 0
        let y1 = max(y0, min(bounds.height, c.minY))
        let y2 = max(y1, min(bounds.height, c.maxY))
        let y3 = hasDown ? bounds.height : y2

        // Use popupCornerRadius so seamlessGrid (t9CornerRadius == 0) still gets smooth rounded arms.
        let outerRadius = max(11, min(CGFloat(appliedTheme?.popupCornerRadius ?? 14), 14))
        let innerFilletRadius: CGFloat = 9.5
        let path = makeConnectedCrossPath(
            x0: x0, x1: x1, x2: x2, x3: x3,
            y0: y0, y1: y1, y2: y2, y3: y3,
            hasDown: hasDown,
            outerCornerRadius: outerRadius,
            innerFilletRadius: innerFilletRadius
        )

        directionalMaskLayer.path = path.cgPath
        directionalBorderLayer.path = path.cgPath
        layer.shadowPath = path.cgPath
        lastShadowBounds = bounds

        let leftRect = CGRect(x: x0 + 3, y: y1 + 3, width: max(0, (x1 - x0) - 5), height: max(0, (y2 - y1) - 6))
        let rightRect = CGRect(x: x2 + 2, y: y1 + 3, width: max(0, (x3 - x2) - 5), height: max(0, (y2 - y1) - 6))
        let upRect = CGRect(x: x1 + 4, y: y0 + 3, width: max(0, (x2 - x1) - 8), height: max(0, (y1 - y0) - 5))
        let downRect = hasDown
            ? CGRect(x: x1 + 4, y: y2 + 2, width: max(0, (x2 - x1) - 8), height: max(0, (y3 - y2) - 5))
            : .zero
        let centerRect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
        directionalCenterVisualRect = centerRect.insetBy(dx: 5, dy: 5)
        directionalSlotRects = [
            .left: leftRect,
            .up: upRect,
            .right: rightRect,
            .down: downRect,
        ]

        func opticalFrame(_ base: CGRect, text: String?) -> CGRect {
            guard text == "，" || text == "。" else { return base }
            return base.offsetBy(dx: 3.0, dy: 0)
        }

        centerRecessView.frame = directionalCenterVisualRect
        centerLabel.frame = directionalCenterVisualRect

        // Set center/bounds instead of frame so label scale transform stays intact.
        let labelBindings: [(UILabel, CGRect, String?)] = [
            (upLabel, upRect, options.up),
            (leftLabel, leftRect, options.left),
            (rightLabel, rightRect, options.right),
            (downLabel, downRect, options.down),
        ]
        for (dirLabel, rect, text) in labelBindings {
            let adjusted = opticalFrame(rect, text: text)
            dirLabel.bounds = CGRect(origin: .zero, size: adjusted.size)
            dirLabel.center = CGPoint(x: adjusted.midX, y: adjusted.midY)
        }

        updateSelectionHighlight(
            selected: activeDirection,
            previousDirection: previousDirection,
            animated: animatedSelection
        )
    }

    private func updateSelectionHighlight(
        selected: DirectionalLongPressDirection?,
        previousDirection: DirectionalLongPressDirection?,
        animated: Bool
    ) {
        highlightGeneration &+= 1
        let gen = highlightGeneration

        guard let selected, let targetSlot = directionalSlotRects[selected], !targetSlot.isEmpty else {
            guard !selectionHighlightView.isHidden else { return }
            if animated {
                UIView.animate(
                    withDuration: 0.11,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.selectionHighlightView.alpha = 0
                    self.selectionHighlightView.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
                } completion: { [weak self] _ in
                    guard let self, self.highlightGeneration == gen else { return }
                    self.selectionHighlightView.isHidden = true
                    self.selectionHighlightView.transform = .identity
                }
            } else {
                selectionHighlightView.isHidden = true
                selectionHighlightView.alpha = 0
                selectionHighlightView.transform = .identity
            }
            return
        }

        let targetBounds = CGRect(origin: .zero, size: targetSlot.size)
        let targetCenter = CGPoint(x: targetSlot.midX, y: targetSlot.midY)
        let shadowPath = UIBezierPath(roundedRect: targetBounds, cornerRadius: 11).cgPath

        if !animated {
            selectionHighlightView.layer.removeAllAnimations()
            selectionHighlightView.transform = .identity
            selectionHighlightView.bounds = targetBounds
            selectionHighlightView.center = targetCenter
            selectionHighlightView.layer.shadowPath = shadowPath
            selectionHighlightView.alpha = 1
            selectionHighlightView.isHidden = false
            return
        }

        if selectionHighlightView.isHidden || previousDirection == nil {
            let startRect = directionalCenterVisualRect.isEmpty ? targetSlot : directionalCenterVisualRect
            selectionHighlightView.layer.removeAllAnimations()
            selectionHighlightView.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
            selectionHighlightView.bounds = CGRect(origin: .zero, size: startRect.size)
            selectionHighlightView.center = CGPoint(x: startRect.midX, y: startRect.midY)
            selectionHighlightView.alpha = 0
            selectionHighlightView.isHidden = false
        }

        selectionHighlightView.layer.shadowPath = shadowPath
        UIView.animate(
            withDuration: 0.17,
            delay: 0,
            usingSpringWithDamping: 0.82,
            initialSpringVelocity: 0.35,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.selectionHighlightView.transform = .identity
            self.selectionHighlightView.bounds = targetBounds
            self.selectionHighlightView.center = targetCenter
            self.selectionHighlightView.alpha = 1
        }
    }

    private func makeConnectedCrossPath(
        x0: CGFloat, x1: CGFloat, x2: CGFloat, x3: CGFloat,
        y0: CGFloat, y1: CGFloat, y2: CGFloat, y3: CGFloat,
        hasDown: Bool,
        outerCornerRadius: CGFloat,
        innerFilletRadius: CGFloat
    ) -> UIBezierPath {
        let rUp = min(outerCornerRadius, (x2 - x1) * 0.45, (y1 - y0) * 0.45)
        let rLeft = min(outerCornerRadius, (x1 - x0) * 0.45, (y2 - y1) * 0.45)
        let rRight = min(outerCornerRadius, (x3 - x2) * 0.45, (y2 - y1) * 0.45)
        let rDown = hasDown ? min(outerCornerRadius, (x2 - x1) * 0.45, (y3 - y2) * 0.45) : 0

        let maxInnerTopLeft = min((x1 - x0) * 0.34, (y1 - y0) * 0.34)
        let maxInnerTopRight = min((x3 - x2) * 0.34, (y1 - y0) * 0.34)
        let riTopLeft = max(0, min(innerFilletRadius, maxInnerTopLeft))
        let riTopRight = max(0, min(innerFilletRadius, maxInnerTopRight))
        let riBottomRight = hasDown ? max(0, min(innerFilletRadius, min((x3 - x2) * 0.34, (y3 - y2) * 0.34))) : 0
        let riBottomLeft = hasDown ? max(0, min(innerFilletRadius, min((x1 - x0) * 0.34, (y3 - y2) * 0.34))) : 0

        let path = UIBezierPath()
        // Top of Up arm
        path.move(to: CGPoint(x: x1 + rUp, y: y0))
        path.addLine(to: CGPoint(x: x2 - rUp, y: y0))
        path.addQuadCurve(to: CGPoint(x: x2, y: y0 + rUp), controlPoint: CGPoint(x: x2, y: y0))

        // Top-right concave inner fillet
        path.addLine(to: CGPoint(x: x2, y: y1 - riTopRight))
        if riTopRight > 0.1 {
            path.addQuadCurve(to: CGPoint(x: x2 + riTopRight, y: y1), controlPoint: CGPoint(x: x2, y: y1))
        }

        // Right arm
        path.addLine(to: CGPoint(x: x3 - rRight, y: y1))
        path.addQuadCurve(to: CGPoint(x: x3, y: y1 + rRight), controlPoint: CGPoint(x: x3, y: y1))
        path.addLine(to: CGPoint(x: x3, y: y2 - rRight))
        path.addQuadCurve(to: CGPoint(x: x3 - rRight, y: y2), controlPoint: CGPoint(x: x3, y: y2))

        if hasDown && y3 > y2 {
            // Bottom-right concave inner fillet
            path.addLine(to: CGPoint(x: x2 + riBottomRight, y: y2))
            if riBottomRight > 0.1 {
                path.addQuadCurve(to: CGPoint(x: x2, y: y2 + riBottomRight), controlPoint: CGPoint(x: x2, y: y2))
            }
            // Down arm
            path.addLine(to: CGPoint(x: x2, y: y3 - rDown))
            path.addQuadCurve(to: CGPoint(x: x2 - rDown, y: y3), controlPoint: CGPoint(x: x2, y: y3))
            path.addLine(to: CGPoint(x: x1 + rDown, y: y3))
            path.addQuadCurve(to: CGPoint(x: x1, y: y3 - rDown), controlPoint: CGPoint(x: x1, y: y3))
            // Bottom-left concave inner fillet
            path.addLine(to: CGPoint(x: x1, y: y2 + riBottomLeft))
            if riBottomLeft > 0.1 {
                path.addQuadCurve(to: CGPoint(x: x1 - riBottomLeft, y: y2), controlPoint: CGPoint(x: x1, y: y2))
            }
        }

        // Bottom edge to Left arm
        path.addLine(to: CGPoint(x: x0 + rLeft, y: y2))
        path.addQuadCurve(to: CGPoint(x: x0, y: y2 - rLeft), controlPoint: CGPoint(x: x0, y: y2))
        path.addLine(to: CGPoint(x: x0, y: y1 + rLeft))
        path.addQuadCurve(to: CGPoint(x: x0 + rLeft, y: y1), controlPoint: CGPoint(x: x0, y: y1))

        // Top-left concave inner fillet
        path.addLine(to: CGPoint(x: x1 - riTopLeft, y: y1))
        if riTopLeft > 0.1 {
            path.addQuadCurve(to: CGPoint(x: x1, y: y1 - riTopLeft), controlPoint: CGPoint(x: x1, y: y1))
        }

        // Back up Left edge of Up arm
        path.addLine(to: CGPoint(x: x1, y: y0 + rUp))
        path.addQuadCurve(to: CGPoint(x: x1 + rUp, y: y0), controlPoint: CGPoint(x: x1, y: y0))
        path.close()
        return path
    }

    public func showStatusPill(
        symbolName: String,
        text: String,
        tintColor: UIColor,
        above keyFrame: CGRect,
        in containerBounds: CGRect,
        theme: KeyboardThemeTokens,
        progress: CGFloat = 1.0,
        pop: Bool = false
    ) {
        let wasShowingPill = !isHidden && isStatusPillActive
        apply(theme: theme)
        activeDirectionalOptions = nil
        activeDirection = nil
        activeCenterTitle = nil
        directionalCenterRect = .zero
        directionalCenterVisualRect = .zero
        directionalSlotRects.removeAll(keepingCapacity: true)
        isStatusPillActive = true
        directionalBorderLayer.isHidden = true
        directionalContainer.isHidden = true
        label.isHidden = true
        statusContainer.isHidden = false
        configureSurface(for: theme, cornerRadius: statusCornerRadius, isAccent: false, isStatusPill: true)

        statusIconView.image = UIImage(systemName: symbolName, withConfiguration: Self.statusSymbolConfig)
        statusIconView.tintColor = tintColor
        statusLabel.text = text
        statusLabel.textColor = tintColor

        let clampedProgress = max(0, min(1, progress))
        let iconSize: CGFloat = 14
        let iconTextGap: CGFloat = 5
        let horizontalPadding: CGFloat = 11
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: statusLabel.font!]).width)
        let desiredWidth = ceil(horizontalPadding * 2 + iconSize + iconTextGap + textWidth)
        let width = min(max(0, containerBounds.width - 12), desiredWidth)
        let height: CGFloat = 34
        let originX = max(containerBounds.minX + 6, min(containerBounds.maxX - width - 6, keyFrame.midX - width / 2))
        let originY = max(containerBounds.minY + 4, keyFrame.minY - height - 8)
        let targetFrame = CGRect(x: originX, y: originY, width: width, height: height)

        hideGeneration &+= 1
        layer.cornerRadius = statusCornerRadius

        if !wasShowingPill {
            layer.removeAllAnimations()
            transform = .identity
            frame = targetFrame
            lastShadowBounds = .zero
            setNeedsLayout()
            layoutIfNeeded()
            isHidden = false
            if pop {
                alpha = 1
                transform = CGAffineTransform(translationX: 0, y: 4).scaledBy(x: 0.94, y: 0.94)
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    usingSpringWithDamping: 0.76,
                    initialSpringVelocity: 0.4,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.transform = .identity
                }
            } else {
                alpha = 0.25 + 0.75 * clampedProgress
                let yOffset = 5 * (1 - clampedProgress)
                let scale = 0.95 + 0.05 * clampedProgress
                transform = CGAffineTransform(translationX: 0, y: yOffset).scaledBy(x: scale, y: scale)
            }
        } else if pop {
            let gen = hideGeneration
            layer.removeAllAnimations()
            transform = .identity
            let frameChanged = frame != targetFrame
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.alpha = 1
                if frameChanged {
                    self.frame = targetFrame
                    self.lastShadowBounds = .zero
                    self.layoutIfNeeded()
                }
                self.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
            } completion: { [weak self] _ in
                guard let self, self.hideGeneration == gen, self.isStatusPillActive, !self.isHidden else { return }
                UIView.animate(
                    withDuration: 0.14,
                    delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.transform = .identity
                }
            }
        } else {
            if frame != targetFrame {
                transform = .identity
                frame = targetFrame
                lastShadowBounds = .zero
                setNeedsLayout()
                layoutIfNeeded()
            }
            alpha = 0.25 + 0.75 * clampedProgress
            let yOffset = 5 * (1 - clampedProgress)
            let scale = 0.95 + 0.05 * clampedProgress
            transform = CGAffineTransform(translationX: 0, y: yOffset).scaledBy(x: scale, y: scale)
        }
    }

    private func layoutStatusPillContent() {
        let h = bounds.height
        let iconSize: CGFloat = 14
        let gap: CGFloat = 5
        let textWidth = ceil(statusLabel.sizeThatFits(CGSize(width: bounds.width, height: h)).width)
        let contentW = min(bounds.width - 12, iconSize + gap + textWidth)
        let startX = max(6, (bounds.width - contentW) / 2)
        statusIconView.frame = CGRect(x: startX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        statusLabel.frame = CGRect(
            x: statusIconView.frame.maxX + gap,
            y: 0,
            width: max(0, bounds.width - statusIconView.frame.maxX - gap - 6),
            height: h
        )
    }

    public func hide(afterDelay delay: TimeInterval = 0) {
        hideGeneration &+= 1
        let gen = hideGeneration
        let wasDirectional = activeDirectionalOptions != nil
        let wasPill = isStatusPillActive
        activeDirectionalOptions = nil
        activeDirection = nil
        activeCenterTitle = nil
        directionalCenterRect = .zero

        guard !isHidden else {
            resetHiddenState()
            return
        }
        if wasDirectional {
            UIView.animate(
                withDuration: 0.09,
                delay: delay,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.alpha = 0
                self.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            } completion: { [weak self] _ in
                guard let self, self.hideGeneration == gen else { return }
                self.resetHiddenState()
            }
            return
        }
        let duration: TimeInterval = wasPill ? 0.12 : 0.055
        let dismissTransform = wasPill
            ? CGAffineTransform(translationX: 0, y: 3).scaledBy(x: 0.95, y: 0.95)
            : bottomAnchoredTransform(height: bounds.height, scaleX: 0.94, scaleY: 0.90, extraY: 2.0)
        UIView.animate(
            withDuration: duration,
            delay: delay,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            self.alpha = 0
            self.transform = dismissTransform
        } completion: { [weak self] _ in
            guard let self, self.hideGeneration == gen else { return }
            self.resetHiddenState()
        }
    }

    private func resetHiddenState() {
        highlightGeneration &+= 1
        directionalCenterVisualRect = .zero
        directionalSlotRects.removeAll(keepingCapacity: true)
        layer.removeAllAnimations()
        isHidden = true
        alpha = 1
        isStatusPillActive = false
        statusContainer.isHidden = true
        layer.cornerRadius = currentRadius
        directionalBorderLayer.isHidden = true
        directionalContainer.isHidden = true
        centerRecessView.isHidden = true
        centerLabel.alpha = 1
        selectionHighlightView.layer.removeAllAnimations()
        selectionHighlightView.isHidden = true
        selectionHighlightView.alpha = 0
        selectionHighlightView.transform = .identity
        for dirLabel in [leftLabel, upLabel, rightLabel, downLabel] {
            dirLabel.alpha = 1
            dirLabel.transform = .identity
        }
        flatSurfaceView.isHidden = true
        glassView.isHidden = false
        label.isHidden = false
        transform = .identity
    }
}
