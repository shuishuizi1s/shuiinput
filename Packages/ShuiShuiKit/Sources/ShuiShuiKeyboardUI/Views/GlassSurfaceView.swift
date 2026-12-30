import UIKit
import ShuiShuiLogic

public struct SeamlessGridEdges: OptionSet, Equatable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let right = SeamlessGridEdges(rawValue: 1 << 0)
    public static let bottom = SeamlessGridEdges(rawValue: 1 << 1)
}

public enum GlassKeyStyle: Equatable {
    case primary
    case function
    case accent
    case pressed
    case accentPressed
}

/// The system glass shadow can extend past a UIVisualEffectView's own mask.
/// Clip each contiguous group of letter rows in a plain rectangular parent.
@MainActor
final class LetterGlassBackdrop: UIView {
    private var lastFrame = CGRect.null
    private var lastGroups: [CGRect] = []
    private let effect: UIVisualEffect
    private var panes: [UIVisualEffectView] = []

    @available(iOS 26.0, *)
    init(effect: UIGlassEffect) {
        self.effect = effect
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    // T9 needs one clip, numbers and symbols need two, QWERTY needs three.
    // Reuse the clips when moving between layouts.
    private func preparePanes(count: Int) {
        while panes.count < count {
            let clip = UIView()
            clip.clipsToBounds = true
            addSubview(clip)
            let pane = UIVisualEffectView(effect: effect)
            pane.isUserInteractionEnabled = false
            clip.addSubview(pane)
            panes.append(pane)
        }
        for (index, pane) in panes.enumerated() {
            pane.superview?.isHidden = index >= count
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func fit(to keyboard: BaseTouchKeyboardView, including grid: UIView?, in host: UIView) {
        keyboard.layoutIfNeeded()
        let keyboardFrame = keyboard.convert(keyboard.bounds, to: host)
        // Convert the scroll viewport, not its moving cells or content extent.
        let gridFrame = grid.flatMap { $0.bounds.isEmpty ? nil : $0.convert($0.bounds, to: host) }
        var rows: [CGFloat: CGRect] = [:]
        for key in keyboard.keyViews.values where key.usesLetterFace && !key.frame.isEmpty {
            let rect = key.frame
            let row = rect.midY.rounded()
            rows[row] = (rows[row] ?? .null).union(rect)
        }
        var keyboardGroups: [CGRect] = []
        for row in rows.values.sorted(by: { $0.minY < $1.minY }) {
            // Rounding each key to screen pixels can shift a shared edge by one pixel.
            if let previous = keyboardGroups.last, abs(previous.minX - row.minX) < 1,
               abs(previous.maxX - row.maxX) < 1, abs(previous.maxY - row.minY) < 1 {
                keyboardGroups[keyboardGroups.count - 1] = previous.union(row)
            } else {
                keyboardGroups.append(row)
            }
        }
        var hostGroups = keyboardGroups.map { keyboard.convert($0, to: host) }
        if let gridFrame {
            hostGroups.append(gridFrame)
        }
        guard !hostGroups.isEmpty else {
            isHidden = true
            lastFrame = .null
            lastGroups = []
            return
        }
        let targetFrame = keyboardFrame.union(gridFrame ?? .null)
        guard lastFrame != targetFrame || lastGroups != hostGroups else { return }
        frame = targetFrame
        let groups = hostGroups.map { host.convert($0, to: self) }
        preparePanes(count: groups.count)
        let letters = groups.reduce(CGRect.null) { $0.union($1) }
        for (pane, group) in zip(panes, groups) {
            pane.superview?.frame = group
            // Sample the same material on both sides of the row boundary.
            pane.frame = letters.offsetBy(dx: -group.minX, dy: -group.minY)
        }
        lastFrame = targetFrame
        lastGroups = hostGroups
    }
}

/// Reusable iOS 26 Liquid Glass keycap/button backdrop with graded continuous squircle curvature,
/// pixel-aligned hairline border, and tactile contact shadow (zero specular highlight).
@MainActor
public final class GlassSurfaceView: UIView {
    // A live backdrop per key makes UIKit rebuild dozens of effects on each panel switch.
    private let effectView: UIVisualEffectView?
    private var surface: UIView { effectView ?? fallbackTintView }
    private let fallbackTintView = UIView()
    private let topHighlightLayer = CALayer()
    private let pressOverlayLayer = CALayer()
    private let rightHairline = CALayer()
    private let bottomHairline = CALayer()

    private var lastTintStyle: GlassKeyStyle?
    private var lastIsDark: Bool?
    private var lastVisualStyle: KeyboardVisualStyle?
    private var lastCornerRadius: CGFloat = 13
    private var baseTopHighlightOpacity: Float = 0
    private var flatColors: (normal: CGColor, pressed: CGColor)?
    var isFlat: Bool { flatColors != nil }

    // Instantaneous press (0ms) with a crisp ~55ms ease-out release so rapid typing
    // feels immediate without harsh flashing or visual smearing.
    func setFlatPressed(_ pressed: Bool) {
        guard let flatColors else { return }
        let target = pressed ? flatColors.pressed : flatColors.normal
        if pressed {
            layer.removeAnimation(forKey: "ss.flatPress")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = target
            CATransaction.commit()
        } else {
            let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor ?? flatColors.pressed
            let anim = CABasicAnimation(keyPath: "backgroundColor")
            anim.fromValue = from
            anim.toValue = target
            anim.duration = 0.055
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = target
            CATransaction.commit()
            layer.add(anim, forKey: "ss.flatPress")
        }
    }

    func setGlassPressed(_ pressed: Bool, isDark: Bool, isAccent: Bool) {
        let targetOpacity: Float = pressed ? 1.0 : 0.0
        if pressed {
            let overlayColor: CGColor = if isAccent {
                UIColor.black.withAlphaComponent(isDark ? 0.22 : 0.16).cgColor
            } else if isDark {
                UIColor.white.withAlphaComponent(0.18).cgColor
            } else {
                UIColor.black.withAlphaComponent(0.11).cgColor
            }
            pressOverlayLayer.removeAnimation(forKey: "ss.glassPress")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pressOverlayLayer.backgroundColor = overlayColor
            pressOverlayLayer.opacity = targetOpacity
            topHighlightLayer.opacity = 0
            CATransaction.commit()
        } else {
            let from = pressOverlayLayer.presentation()?.opacity ?? pressOverlayLayer.opacity
            guard from > 0.001 else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                pressOverlayLayer.opacity = 0
                topHighlightLayer.opacity = baseTopHighlightOpacity
                CATransaction.commit()
                return
            }
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = from
            anim.toValue = targetOpacity
            anim.duration = 0.055
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pressOverlayLayer.opacity = targetOpacity
            topHighlightLayer.opacity = baseTopHighlightOpacity
            CATransaction.commit()
            pressOverlayLayer.add(anim, forKey: "ss.glassPress")
        }
    }

    public override convenience init(frame: CGRect) {
        self.init(frame: frame, usesLiveGlass: true)
    }

    init(frame: CGRect = .zero, usesLiveGlass: Bool) {
        effectView = usesLiveGlass ? UIVisualEffectView(effect: nil) : nil
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.cornerCurve = .continuous

        surface.isUserInteractionEnabled = false
        surface.clipsToBounds = true
        surface.layer.cornerCurve = .continuous
        addSubview(surface)

        fallbackTintView.isUserInteractionEnabled = false
        effectView?.contentView.addSubview(fallbackTintView)

        topHighlightLayer.opacity = 0
        topHighlightLayer.backgroundColor = UIColor.white.cgColor
        surface.layer.addSublayer(topHighlightLayer)

        pressOverlayLayer.opacity = 0
        pressOverlayLayer.cornerCurve = .continuous
        surface.layer.addSublayer(pressOverlayLayer)

        rightHairline.isHidden = true
        bottomHairline.isHidden = true
        layer.addSublayer(rightHairline)
        layer.addSublayer(bottomHairline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        if let effectView { fallbackTintView.frame = effectView.contentView.bounds }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pressOverlayLayer.frame = surface.bounds
        let px = 1.0 / resolvedScale
        let insetX = min(surface.bounds.width * 0.25, max(2, lastCornerRadius * 0.45))
        topHighlightLayer.frame = CGRect(
            x: insetX,
            y: 0,
            width: max(0, surface.bounds.width - insetX * 2),
            height: px
        )
        CATransaction.commit()
        updateHairlineFrames()
        updateShadowPath()
    }

    private var resolvedScale: CGFloat {
        let s = traitCollection.displayScale
        return s > 0 ? s : 3.0
    }

    private func updateHairlineFrames() {
        guard !rightHairline.isHidden || !bottomHairline.isHidden else { return }
        let scale = resolvedScale
        let lineW = scale >= 3.0 ? (2.0 / scale) : (1.0 / scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !rightHairline.isHidden {
            rightHairline.frame = CGRect(x: max(0, bounds.width - lineW), y: 0, width: lineW, height: bounds.height)
        }
        if !bottomHairline.isHidden {
            bottomHairline.frame = CGRect(x: 0, y: max(0, bounds.height - lineW), width: bounds.width, height: lineW)
        }
        CATransaction.commit()
    }

    private func updateShadowPath() {
        guard !isFlat, bounds.width > 1, bounds.height > 1 else {
            layer.shadowPath = nil
            return
        }
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: min(lastCornerRadius, min(bounds.width, bounds.height) * 0.5)
        ).cgPath
    }

    public func apply(
        style baseStyle: GlassKeyStyle,
        theme: KeyboardThemeTokens,
        cornerRadius: CGFloat? = nil,
        showsShadow: Bool = true,
        gridEdges: SeamlessGridEdges = [],
        isPressed: Bool = false,
        showsFlatFill: Bool = true
    ) {
        let pressedStyle: GlassKeyStyle = baseStyle == .accent ? .accentPressed : .pressed
        let style = isPressed ? pressedStyle : baseStyle

        let radius = cornerRadius ?? CGFloat(theme.keyCornerRadius)
        let isDark = theme.isDark
        let scale = resolvedScale
        let isFlatSeamless = theme.isSeamlessGrid && radius <= 0.01
        let isPureFlatKey = theme.isPureFlat && effectView == nil

        if radius != lastCornerRadius || layer.cornerRadius != radius {
            lastCornerRadius = radius
            layer.cornerRadius = radius
            surface.layer.cornerRadius = radius
            pressOverlayLayer.cornerRadius = radius
            updateShadowPath()
        }

        if isFlatSeamless || isPureFlatKey {
            if !isFlat {
                effectView?.effect = nil
                surface.isHidden = true
                layer.shadowOpacity = 0
                layer.shadowPath = nil
            }
            if isPureFlatKey {
                let normal = pureFlatColor(for: baseStyle, pressed: false, theme: theme)
                let pressed = pureFlatColor(for: baseStyle, pressed: true, theme: theme)
                flatColors = (normal.cgColor, pressed.cgColor)
                setFlatPressed(isPressed)

                let rawBorderW: Double
                let borderColor: UIColor
                if baseStyle == .accent {
                    rawBorderW = theme.functionKeyBorderWidth
                    borderColor = UIColor(theme.accentBorder).withAlphaComponent(theme.keyBorderAlpha)
                } else if baseStyle == .function {
                    rawBorderW = theme.functionKeyBorderWidth
                    borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha)
                } else {
                    rawBorderW = isPressed && theme.style == .pianoBW ? theme.functionKeyBorderWidth : theme.keyBorderWidth
                    borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha)
                }
                if rawBorderW > 0 && theme.keyBorderAlpha > 0 {
                    layer.borderWidth = (CGFloat(rawBorderW) * scale).rounded() / scale
                    layer.borderColor = borderColor.cgColor
                } else {
                    layer.borderWidth = 0
                    layer.borderColor = nil
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                rightHairline.isHidden = true
                bottomHairline.isHidden = true
                CATransaction.commit()
                return
            }

            layer.borderWidth = 0
            layer.borderColor = nil
            let normal = showsFlatFill ? flatSeamlessColor(for: baseStyle, theme: theme) : .clear
            flatColors = (normal.cgColor, flatSeamlessColor(for: pressedStyle, theme: theme).cgColor)
            setFlatPressed(isPressed)

            let lineColor = UIColor(theme.hairlineDivider).cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = !gridEdges.contains(.right)
            rightHairline.backgroundColor = lineColor
            bottomHairline.isHidden = !gridEdges.contains(.bottom)
            bottomHairline.backgroundColor = lineColor
            CATransaction.commit()
            updateHairlineFrames()
            return
        }

        if isFlat {
            flatColors = nil
            layer.backgroundColor = nil
            layer.borderWidth = 0
            layer.borderColor = nil
            surface.isHidden = false
            updateShadowPath()
            lastTintStyle = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = true
            bottomHairline.isHidden = true
            CATransaction.commit()
        }

        // Pixel-aligned hairline border for razor-sharp contours
        let rawBorderW = (baseStyle == .function || baseStyle == .accent) ? theme.functionKeyBorderWidth : theme.keyBorderWidth
        if rawBorderW > 0 && theme.keyBorderAlpha > 0 {
            let alignedBorderW = max(1.0 / scale, (CGFloat(rawBorderW) * scale).rounded() / scale)
            surface.layer.borderWidth = alignedBorderW
            if style == .accent || style == .accentPressed {
                let accentAlpha = theme.isPureFlat ? theme.keyBorderAlpha : (isDark ? 0.50 : 0.48)
                surface.layer.borderColor = UIColor(theme.accentBorder).withAlphaComponent(accentAlpha).cgColor
            } else {
                surface.layer.borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor
            }
        } else {
            surface.layer.borderWidth = 0
            surface.layer.borderColor = nil
        }

        // Physical bottom contact shadow (collapses cleanly when pressed)
        let isPressedState = (style == .pressed || style == .accentPressed)
        if showsShadow && !isPressedState && theme.shadowOpacity > 0 {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = Float(theme.shadowOpacity)
            layer.shadowRadius = CGFloat(theme.shadowRadius)
            layer.shadowOffset = CGSize(width: 0, height: CGFloat(theme.shadowOffsetY))
        } else {
            layer.shadowOpacity = 0
        }
        let allowHighlight = !isFlatSeamless && baseStyle != .accent && theme.topHighlightAlpha > 0
        baseTopHighlightOpacity = allowHighlight ? Float(theme.topHighlightAlpha) : 0
        setGlassPressed(isPressedState && baseStyle != .accent, isDark: isDark, isAccent: false)

        // Press feedback changes the shadow and transform without replacing identical glass.
        let tintStyle: GlassKeyStyle
        switch baseStyle {
        case .accent:
            tintStyle = isPressed ? .accentPressed : .accent
        case .function:
            tintStyle = .function
        case .primary, .pressed, .accentPressed:
            tintStyle = .primary
        }
        guard lastTintStyle != tintStyle || lastIsDark != isDark || lastVisualStyle != theme.style else { return }
        lastTintStyle = tintStyle
        lastIsDark = isDark
        lastVisualStyle = theme.style

        guard let effectView else {
            fallbackTintView.backgroundColor = solidSurfaceColor(for: tintStyle, theme: theme)
            return
        }

        let tint = glassTintColor(for: tintStyle, isDark: isDark, theme: theme)
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = false
            glass.tintColor = tint
            effectView.effect = glass
            fallbackTintView.backgroundColor = .clear
        } else {
            effectView.effect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemThinMaterialLight)
            fallbackTintView.backgroundColor = tint
        }
    }

    private func pureFlatColor(for style: GlassKeyStyle, pressed: Bool, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .primary, .pressed:
            return UIColor(pressed ? theme.keyPressedBackground : theme.keyBackground)
        case .function:
            return UIColor(pressed ? theme.functionKeyPressedBackground : theme.functionKeyBackground)
        case .accent, .accentPressed:
            return UIColor(pressed ? theme.accentPressedBackground : theme.accentBackground)
        }
    }

    private func flatSeamlessColor(for style: GlassKeyStyle, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .primary:
            return theme.gridFace
        case .function:
            return UIColor(theme.functionKeyBackground)
        case .pressed:
            return UIColor(theme.keyPressedBackground)
        case .accent:
            return UIColor(theme.accentBackground)
        case .accentPressed:
            return UIColor(theme.accentPressedBackground)
        }
    }

    private func solidSurfaceColor(for style: GlassKeyStyle, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .accent:
            return UIColor(theme.accentBackground)
        case .accentPressed:
            return UIColor(theme.accentPressedBackground)
        case .function:
            return UIColor(theme.functionKeyBackground)
        case .primary, .pressed:
            return UIColor(theme.keyBackground)
        }
    }

    private func glassTintColor(for style: GlassKeyStyle, isDark: Bool, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .accent:
            return UIColor(theme.accentBackground).withAlphaComponent(isDark ? 0.86 : 0.84)
        case .accentPressed:
            return UIColor(theme.accentPressedBackground).withAlphaComponent(0.94)
        case .function:
            return UIColor(theme.functionKeyBackground).withAlphaComponent(isDark ? 0.62 : 0.88)
        case .primary, .pressed:
            return UIColor(theme.keyBackground).withAlphaComponent(isDark ? 0.62 : 0.88)
        }
    }
}

extension UIControl {
    // Keep the control's frame and hit area fixed when a second finger lands.
    func updatePressAppearance(scale: CGFloat, offset: CGFloat = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = isHighlighted
            ? CATransform3DScale(CATransform3DMakeTranslation(0, offset, 0), scale, scale, 1)
            : CATransform3DIdentity
        CATransaction.commit()
    }

    /// Physical touches have one source of truth, even if UIKit delivers control
    /// events late at the screen edge. Keep non-touch activation for accessibility.
    func installKeyboardPress(_ handler: @escaping () -> Void) {
        if let existing = gestureRecognizers?.compactMap({ $0 as? ImmediateControlTapRecognizer }).first {
            existing.handler = handler
            return
        }
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        let recognizer = ImmediateControlTapRecognizer(handler: handler)
        addGestureRecognizer(recognizer)
        addTarget(recognizer, action: #selector(ImmediateControlTapRecognizer.activate(_:event:)), for: .touchUpInside)
    }
}

@MainActor
final class ImmediateControlTapRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var handler: () -> Void
    private var activeTouchIDs: Set<ObjectIdentifier> = []

    init(handler: @escaping () -> Void) {
        self.handler = handler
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

    @objc func activate(_ sender: UIControl, event: UIEvent?) {
        guard sender.isEnabled, event?.type != .touches else { return }
        handler()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let control = view as? UIControl else { return }
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard control.isEnabled, touch.view === control,
                  activeTouchIDs.insert(ObjectIdentifier(touch)).inserted else { continue }
            control.isHighlighted = true
            handler()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        for touch in touches { activeTouchIDs.remove(ObjectIdentifier(touch)) }
        guard activeTouchIDs.isEmpty else { return }
        (view as? UIControl)?.isHighlighted = false
        state = .failed
    }

    override func reset() {
        if !activeTouchIDs.isEmpty {
            activeTouchIDs.removeAll(keepingCapacity: true)
            (view as? UIControl)?.isHighlighted = false
        }
        super.reset()
    }
}
