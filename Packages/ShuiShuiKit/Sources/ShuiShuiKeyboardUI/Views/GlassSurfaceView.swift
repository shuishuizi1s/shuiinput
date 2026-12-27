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

/// Reusable iOS 26 Liquid Glass keycap/button backdrop with graded continuous squircle curvature,
/// pixel-aligned hairline border, and tactile contact shadow (zero specular highlight).
@MainActor
public final class GlassSurfaceView: UIView {
    private let effectView = UIVisualEffectView(effect: nil)
    private let fallbackTintView = UIView()
    private let rightHairline = CALayer()
    private let bottomHairline = CALayer()

    private var lastTintStyle: GlassKeyStyle?
    private var lastIsDark: Bool?
    private var lastVisualStyle: KeyboardVisualStyle?
    private var lastWasFlatSeamless: Bool = false
    private var lastCornerRadius: CGFloat = 13
    private var currentTheme: KeyboardThemeTokens = .light
    private var currentStyle: GlassKeyStyle = .primary
    private var gridEdges: SeamlessGridEdges = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.cornerCurve = .continuous

        effectView.isUserInteractionEnabled = false
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        addSubview(effectView)

        fallbackTintView.isUserInteractionEnabled = false
        effectView.contentView.addSubview(fallbackTintView)

        rightHairline.isHidden = true
        bottomHairline.isHidden = true
        layer.addSublayer(rightHairline)
        layer.addSublayer(bottomHairline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        fallbackTintView.frame = effectView.contentView.bounds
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
        guard !lastWasFlatSeamless, bounds.width > 1, bounds.height > 1 else {
            layer.shadowPath = nil
            return
        }
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: min(lastCornerRadius, min(bounds.width, bounds.height) * 0.5)
        ).cgPath
    }

    public func apply(
        style: GlassKeyStyle,
        theme: KeyboardThemeTokens,
        cornerRadius: CGFloat? = nil,
        showsShadow: Bool = true,
        gridEdges: SeamlessGridEdges = []
    ) {
        self.currentTheme = theme
        self.currentStyle = style
        self.gridEdges = gridEdges

        let radius = cornerRadius ?? CGFloat(theme.keyCornerRadius)
        let isDark = theme.isDark
        let scale = resolvedScale
        let isFlatSeamless = theme.isSeamlessGrid && radius <= 0.01

        if radius != lastCornerRadius || layer.cornerRadius != radius {
            lastCornerRadius = radius
            layer.cornerRadius = radius
            effectView.layer.cornerRadius = radius
            updateShadowPath()
        }

        if isFlatSeamless {
            lastWasFlatSeamless = true
            lastTintStyle = style
            lastIsDark = isDark
            lastVisualStyle = theme.style

            effectView.effect = nil
            effectView.layer.borderWidth = 0
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            fallbackTintView.backgroundColor = flatSeamlessColor(for: style, theme: theme)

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

        if lastWasFlatSeamless {
            lastWasFlatSeamless = false
            lastTintStyle = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = true
            bottomHairline.isHidden = true
            CATransaction.commit()
        }

        // Pixel-aligned hairline border for razor-sharp contours
        let alignedBorderW = max(1.0 / scale, (CGFloat(theme.keyBorderWidth) * scale).rounded() / scale)
        effectView.layer.borderWidth = alignedBorderW
        if style == .accent || style == .accentPressed {
            effectView.layer.borderColor = UIColor(theme.accentBorder).withAlphaComponent(isDark ? 0.50 : 0.48).cgColor
        } else {
            effectView.layer.borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor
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

        // Press feedback changes the shadow and transform without replacing identical glass.
        let tintStyle: GlassKeyStyle = (style == .function || style == .pressed) ? .primary : style
        guard lastTintStyle != tintStyle || lastIsDark != isDark || lastVisualStyle != theme.style else { return }
        lastTintStyle = tintStyle
        lastIsDark = isDark
        lastVisualStyle = theme.style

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

    private func flatSeamlessColor(for style: GlassKeyStyle, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .primary:
            return UIColor(theme.keyBackground)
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

    private func glassTintColor(for style: GlassKeyStyle, isDark: Bool, theme: KeyboardThemeTokens) -> UIColor {
        switch style {
        case .accent:
            return UIColor(theme.accentBackground).withAlphaComponent(isDark ? 0.86 : 0.84)
        case .accentPressed:
            return UIColor(theme.accentPressedBackground).withAlphaComponent(0.94)
        case .primary, .function, .pressed:
            return UIColor(theme.keyBackground).withAlphaComponent(isDark ? 0.62 : 0.74)
        }
    }
}

/// UIButton with native Liquid Glass surface behind its label/icon and tactile press damping.
@MainActor
public final class GlassButton: UIButton {
    public var hitTestEdgeInsets: UIEdgeInsets = .zero

    private let glassView = GlassSurfaceView()
    private var currentTheme: KeyboardThemeTokens = .light
    private var currentStyle: GlassKeyStyle = .function
    private var customCornerRadius: CGFloat?
    private var gridEdges: SeamlessGridEdges = []
    private var onInstantTap: (() -> Void)?
    private var lastImmediateBeginUptime: TimeInterval = -1
    private var immediateRecognizer: ImmediateControlTapRecognizer?

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitTestEdgeInsets).contains(point)
    }

    public func setInstantTapHandler(_ handler: @escaping () -> Void) {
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

    public override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted {
                refreshGlass()
                let scale = CGFloat(currentTheme.pressScale)
                let dy = CGFloat(currentTheme.pressOffsetY)
                guard scale != 1.0 || dy != 0 else {
                    if transform != .identity { transform = .identity }
                    return
                }
                let target: CGAffineTransform = isHighlighted
                    ? CGAffineTransform(translationX: 0, y: dy).scaledBy(x: scale, y: scale)
                    : .identity
                if isHighlighted {
                    transform = target
                } else {
                    UIView.animate(
                        withDuration: 0.14,
                        delay: 0,
                        options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                    ) {
                        self.transform = target
                    }
                }
            }
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        insertSubview(glassView, at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        sendSubviewToBack(glassView)
    }

    public func applyGlass(
        style: GlassKeyStyle,
        theme: KeyboardThemeTokens,
        cornerRadius: CGFloat? = nil,
        gridEdges: SeamlessGridEdges = []
    ) {
        self.currentStyle = style
        self.currentTheme = theme
        self.customCornerRadius = cornerRadius
        self.gridEdges = gridEdges
        refreshGlass()
    }

    private func refreshGlass() {
        let effectiveStyle: GlassKeyStyle
        if isHighlighted {
            effectiveStyle = (currentStyle == .accent) ? .accentPressed : .pressed
        } else {
            effectiveStyle = currentStyle
        }
        glassView.apply(style: effectiveStyle, theme: currentTheme, cornerRadius: customCornerRadius, gridEdges: gridEdges)
        let fg = (currentStyle == .accent) ? UIColor(currentTheme.accentText) : UIColor(currentTheme.primaryText)
        setTitleColor(fg, for: .normal)
        tintColor = fg
    }
}

/// Bypasses iOS window-level edge-gesture delay for `UIControl` buttons positioned on keyboard edges.
@MainActor
final class ImmediateControlTapRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onBegin: (TimeInterval) -> Void
    private let onEnd: () -> Void
    private var activeTouchID: ObjectIdentifier?

    init(onBegin: @escaping (TimeInterval) -> Void, onEnd: @escaping () -> Void) {
        self.onBegin = onBegin
        self.onEnd = onEnd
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
        guard activeTouchID == nil, let view, let touch = touches.first(where: { $0.view === view }) else { return }
        activeTouchID = ObjectIdentifier(touch)
        onBegin(touch.timestamp)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let activeTouchID, touches.contains(where: { ObjectIdentifier($0) == activeTouchID }) else { return }
        self.activeTouchID = nil
        onEnd()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let activeTouchID, touches.contains(where: { ObjectIdentifier($0) == activeTouchID }) else { return }
        self.activeTouchID = nil
        onEnd()
        state = .failed
    }

    override func reset() {
        super.reset()
        activeTouchID = nil
    }
}
