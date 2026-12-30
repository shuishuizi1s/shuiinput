import UIKit
import ShuiShuiLogic

/// Lightweight UIView keycap (avoids UIButton overhead) with graded continuous squircle curvature,
/// optical SF Symbols sizing, `.fill` press feedback, and damped tactile micro-motion.
@MainActor
public class KeyCapView: UIView {
    public let keyID: String
    let isLetterKey: Bool
    private(set) var usesLetterFace: Bool
    public var isFunctionStyle: Bool = false
    public var isAccentStyle: Bool = false
    public var seamlessGridEdges: SeamlessGridEdges = [] {
        didSet {
            if oldValue != seamlessGridEdges {
                updateAppearance()
            }
        }
    }
    public var isPressed: Bool = false {
        didSet {
            guard oldValue != isPressed else { return }
            if let pressedIconView {
                iconView.isHidden = isPressed
                pressedIconView.isHidden = !isPressed
            }
            if glassView.isFlat {
                if currentTheme.style == .pianoBW {
                    updateAppearance()
                } else {
                    glassView.setFlatPressed(isPressed)
                    if currentTheme.isPureFlat {
                        updateForegroundColor()
                    }
                }
                return
            }
            if isAccentStyle || currentTheme.isSeamlessGrid {
                updateAppearance()
            } else {
                glassView.layer.shadowOpacity = isPressed ? 0 : Float(currentTheme.shadowOpacity)
                glassView.setGlassPressed(isPressed, isDark: currentTheme.isDark, isAccent: false)
            }
            animatePressTransform(pressed: isPressed)
        }
    }

    private let glassView = GlassSurfaceView(usesLiveGlass: false)
    private let titleLabel = UILabel()
    private let cornerHintLabel = UILabel()
    private let iconView = UIImageView()
    // Only delete has a second symbol. Keep both variants ready across taps.
    private var pressedIconView: UIImageView?

    private var currentTheme: KeyboardThemeTokens = .light
    private var customCornerRadius: CGFloat?
    private var usesAttributedTitle: Bool = false
    private var isDimmed: Bool = false
    private var opticalOffset: CGPoint = .zero
    private var cachedSymbolKey: String?
    private var cachedPressedSymbolKey: String?

    public init(id: String, isLetterKey: Bool = false) {
        self.keyID = id
        self.isLetterKey = isLetterKey
        self.usesLetterFace = isLetterKey
        super.init(frame: .zero)
        isUserInteractionEnabled = false // Parent BaseTouchKeyboardView handles all touch events directly.
        backgroundColor = .clear
        layer.cornerCurve = .continuous

        addSubview(glassView)

        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        addSubview(titleLabel)

        cornerHintLabel.textAlignment = .right
        cornerHintLabel.font = .systemFont(ofSize: 9.0, weight: .medium)
        addSubview(cornerHintLabel)

        // Optical centering without aspect distortion — size is controlled purely by SymbolConfiguration
        iconView.contentMode = .center
        addSubview(iconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLayoutFrame(_ frame: CGRect) {
        // A held key can still have a press transform when the layout updates.
        bounds.size = frame.size
        center = CGPoint(x: frame.midX, y: frame.midY)
    }

    public func configure(
        title: String?,
        attributedTitle: NSAttributedString? = nil,
        sfSymbolName: String? = nil,
        pressedSfSymbolName: String? = nil,
        symbolPointSize: CGFloat = 18,
        symbolWeight: UIImage.SymbolWeight = .regular,
        cornerHint: String? = nil,
        fontSize: CGFloat = 18,
        fontWeight: UIFont.Weight = .regular,
        opticalOffset: CGPoint = .zero,
        cornerRadius: CGFloat? = nil,
        isFunction: Bool = false,
        isAccent: Bool = false,
        isDimmed: Bool = false,
        matchesLetters: Bool = false,
        animateAccentTransition: Bool = false,
        theme: KeyboardThemeTokens
    ) {
        let previousAccent = self.isAccentStyle
        let themeChanged = self.currentTheme != theme
        let shouldCrossDissolve = animateAccentTransition
            && previousAccent != isAccent
            && !themeChanged
            && !isPressed
            && window != nil
            && !UIAccessibility.isReduceMotionEnabled

        let applyChanges = {
            self.usesLetterFace = self.isLetterKey || matchesLetters
            self.isFunctionStyle = isFunction
            self.isAccentStyle = isAccent
            self.isDimmed = isDimmed
            self.currentTheme = theme
            self.customCornerRadius = cornerRadius
            self.usesAttributedTitle = (attributedTitle != nil)
            self.opticalOffset = opticalOffset

            if sfSymbolName == nil || pressedSfSymbolName == nil {
                self.pressedIconView?.removeFromSuperview()
                self.pressedIconView = nil
                self.cachedPressedSymbolKey = nil
            }
            if let sfSymbolName {
                let symbolKey = "\(sfSymbolName):\(symbolPointSize):\(symbolWeight.rawValue)"
                let config = UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: symbolWeight)
                if self.cachedSymbolKey != symbolKey {
                    self.iconView.image = UIImage(systemName: sfSymbolName, withConfiguration: config)
                    self.cachedSymbolKey = symbolKey
                }
                if let pressedSfSymbolName {
                    let pressed = self.pressedIconView ?? UIImageView()
                    if self.pressedIconView == nil {
                        pressed.contentMode = .center
                        self.addSubview(pressed)
                        self.pressedIconView = pressed
                    }
                    let pressedKey = "\(pressedSfSymbolName):\(symbolPointSize):\(symbolWeight.rawValue)"
                    if self.cachedPressedSymbolKey != pressedKey {
                        pressed.image = UIImage(systemName: pressedSfSymbolName, withConfiguration: config)
                        self.cachedPressedSymbolKey = pressedKey
                    }
                    pressed.isHidden = !self.isPressed
                }
                self.titleLabel.isHidden = true
                self.iconView.isHidden = self.isPressed && self.pressedIconView != nil
            } else {
                self.cachedSymbolKey = nil
                self.iconView.isHidden = true
                self.titleLabel.isHidden = false
                if let attributedTitle {
                    self.titleLabel.attributedText = attributedTitle
                } else {
                    self.titleLabel.attributedText = nil
                    self.titleLabel.text = title
                    self.titleLabel.font = .systemFont(ofSize: fontSize, weight: fontWeight)
                }
            }

            if let hint = cornerHint, !hint.isEmpty {
                self.cornerHintLabel.isHidden = false
                self.cornerHintLabel.text = hint
            } else {
                self.cornerHintLabel.isHidden = true
            }

            self.updateAppearance()
            self.setNeedsLayout()
        }

        if shouldCrossDissolve {
            UIView.transition(
                with: self,
                duration: 0.12,
                options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                animations: applyChanges
            )
        } else {
            applyChanges()
        }
    }

    func pulseIcon(scale: CGFloat = 1.12, duration: TimeInterval = 0.14) {
        guard !UIAccessibility.isReduceMotionEnabled, window != nil, !iconView.isHidden else { return }
        iconView.layer.removeAnimation(forKey: "transform")
        iconView.transform = CGAffineTransform(scaleX: scale, y: scale)
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.iconView.transform = .identity
        }
    }

    func setTrackpadLabelShift(_ shiftX: CGFloat, animated: Bool = false) {
        let target: CGAffineTransform = abs(shiftX) < 0.05 || UIAccessibility.isReduceMotionEnabled
            ? .identity
            : CGAffineTransform(translationX: shiftX, y: 0)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.10,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.titleLabel.transform = target
            }
        } else {
            titleLabel.layer.removeAnimation(forKey: "transform")
            titleLabel.transform = target
        }
    }

    public func apply(theme: KeyboardThemeTokens) {
        self.currentTheme = theme
        updateAppearance()
    }

    func animatePressTransform(pressed: Bool) {
        let scale = CGFloat(currentTheme.pressScale)
        let dy = CGFloat(currentTheme.pressOffsetY)
        guard scale != 1.0 || dy != 0 else {
            if transform != .identity { transform = .identity }
            return
        }
        let target: CGAffineTransform = pressed
            ? CGAffineTransform(translationX: 0, y: dy).scaledBy(x: scale, y: scale)
            : .identity
        if pressed {
            // Instantaneous depression for zero-latency typing feel
            layer.removeAnimation(forKey: "transform")
            transform = target
        } else {
            // Ultra-snappy release synchronized with the 55ms press highlight fade-out
            UIView.animate(
                withDuration: 0.055,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = target
            }
        }
    }

    private func updateAppearance() {
        if currentTheme.isSeamlessGrid && !glassView.isFlat {
            // A theme switch can happen while the previous key is still down.
            layer.removeAnimation(forKey: "transform")
            transform = .identity
        }
        // Space and T9 punctuation share the letter face but keep the neutral underlay.
        let functionFace = currentTheme.isSeamlessGrid ? !usesLetterFace : isFunctionStyle
        let style: GlassKeyStyle = isAccentStyle ? .accent : (functionFace ? .function : .primary)
        backgroundColor = isLetterKey || style == .function ? .clear : currentTheme.controlUnderlay
        glassView.apply(
            style: style,
            theme: currentTheme,
            cornerRadius: customCornerRadius,
            gridEdges: seamlessGridEdges,
            isPressed: isPressed
        )

        updateForegroundColor()
    }

    private func updateForegroundColor() {
        let fgToken: RGBAColor
        if isAccentStyle {
            fgToken = isPressed ? (currentTheme.accentPressedText ?? currentTheme.accentText) : currentTheme.accentText
        } else if isFunctionStyle && !currentTheme.isSeamlessGrid {
            fgToken = isPressed ? (currentTheme.functionKeyPressedText ?? currentTheme.functionKeyText) : currentTheme.functionKeyText
        } else {
            fgToken = isPressed ? (currentTheme.keyPressedText ?? currentTheme.primaryText) : currentTheme.primaryText
        }
        let baseForeground = UIColor(fgToken)
        let fg = isDimmed ? baseForeground.withAlphaComponent(0.38) : baseForeground
        if !usesAttributedTitle {
            titleLabel.textColor = fg
        }
        iconView.tintColor = fg
        pressedIconView?.tintColor = fg
        cornerHintLabel.textColor = UIColor(currentTheme.secondaryText).withAlphaComponent(0.56)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        let w = bounds.width

        let scale = traitCollection.displayScale
        if !cornerHintLabel.isHidden {
            let inset: CGFloat = w >= 48 ? 5 : 3.5
            cornerHintLabel.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: inset, y: 2.5, width: max(0, w - 2 * inset), height: 11), scale: scale)
        }
        let titleFrame = KeyboardThemeResolver.pixelAlign(
            bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: opticalOffset.x, dy: opticalOffset.y), scale: scale)
        titleLabel.bounds = CGRect(origin: .zero, size: titleFrame.size)
        titleLabel.center = CGPoint(x: titleFrame.midX, y: titleFrame.midY)

        if !iconView.isHidden || pressedIconView != nil {
            let frame = bounds.offsetBy(dx: opticalOffset.x, dy: opticalOffset.y)
            iconView.bounds = CGRect(origin: .zero, size: frame.size)
            iconView.center = CGPoint(x: frame.midX, y: frame.midY)
            pressedIconView?.frame = frame
        }
    }
}

public struct ReturnKeyAppearance: Equatable, Sendable {
    public let title: String?
    public let sfSymbolName: String?
    public let isAccent: Bool
    public let fontSize: CGFloat
    public let fontWeight: UIFont.Weight
    public let accessibilityLabel: String

    public static func resolve(
        returnKeyType: UIReturnKeyType,
        isComposing: Bool,
        isEnglish: Bool,
        compact: Bool = false
    ) -> ReturnKeyAppearance {
        if isComposing {
            return ReturnKeyAppearance(
                title: nil,
                sfSymbolName: "return",
                isAccent: true,
                fontSize: 15,
                fontWeight: .medium,
                accessibilityLabel: "确认编码"
            )
        }
        let title: String
        let isAccent: Bool
        switch returnKeyType {
        case .go:
            title = isEnglish ? "go" : "前往"
            isAccent = true
        case .google, .search, .yahoo:
            title = isEnglish ? "search" : "搜索"
            isAccent = true
        case .join:
            title = isEnglish ? "join" : "加入"
            isAccent = true
        case .next:
            title = isEnglish ? "next" : "下一项"
            isAccent = false
        case .route:
            title = isEnglish ? "route" : "路线"
            isAccent = true
        case .send:
            title = isEnglish ? "send" : "发送"
            isAccent = true
        case .done:
            title = isEnglish ? "done" : "完成"
            isAccent = true
        case .emergencyCall:
            title = isEnglish ? "SOS" : "紧急"
            isAccent = false
        case .continue:
            title = isEnglish ? "continue" : "继续"
            isAccent = true
        case .default:
            fallthrough
        @unknown default:
            title = isEnglish ? "return" : "换行"
            isAccent = false
        }
        let fontSize: CGFloat = compact
            ? (title.count >= 3 ? 13 : 14.5)
            : (title.count >= 3 ? 13.5 : 15)
        return ReturnKeyAppearance(
            title: title,
            sfSymbolName: nil,
            isAccent: isAccent,
            fontSize: fontSize,
            fontWeight: isAccent ? .medium : .regular,
            accessibilityLabel: title
        )
    }
}
