import UIKit
import ShuiShuiLogic

/// Lightweight UIView keycap (avoids UIButton overhead) with graded continuous squircle curvature,
/// optical SF Symbols sizing, `.fill` press feedback, and damped tactile micro-motion.
@MainActor
public final class KeyCapView: UIView {
    public let keyID: String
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
            if oldValue != isPressed {
                // Seamless matrix and accent keys update their fill color on press;
                // glass themes keep the same surface tint and drop contact shadow.
                if isAccentStyle || currentTheme.isSeamlessGrid {
                    updateAppearance()
                } else {
                    glassView.layer.shadowOpacity = isPressed ? 0 : Float(currentTheme.shadowOpacity)
                }
                if pressedSymbolName != nil { updateSymbolImage() }
                animatePressTransform(pressed: isPressed)
            }
        }
    }

    private let glassView = GlassSurfaceView()
    private let titleLabel = UILabel()
    private let cornerHintLabel = UILabel()
    private let iconView = UIImageView()

    private var currentTheme: KeyboardThemeTokens = .light
    private var customCornerRadius: CGFloat?
    private var usesAttributedTitle: Bool = false
    private var normalSymbolName: String?
    private var pressedSymbolName: String?
    private var symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
    private var opticalOffset: CGPoint = .zero

    public init(id: String) {
        self.keyID = id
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
        theme: KeyboardThemeTokens
    ) {
        self.isFunctionStyle = isFunction
        self.isAccentStyle = isAccent
        self.currentTheme = theme
        self.customCornerRadius = cornerRadius
        self.usesAttributedTitle = (attributedTitle != nil)
        self.normalSymbolName = sfSymbolName
        self.pressedSymbolName = pressedSfSymbolName
        self.symbolConfig = UIImage.SymbolConfiguration(pointSize: symbolPointSize, weight: symbolWeight)
        self.opticalOffset = opticalOffset

        if sfSymbolName != nil {
            titleLabel.isHidden = true
            iconView.isHidden = false
            updateSymbolImage()
        } else {
            iconView.isHidden = true
            titleLabel.isHidden = false
            if let attributedTitle {
                titleLabel.attributedText = attributedTitle
            } else {
                titleLabel.attributedText = nil
                titleLabel.text = title
                titleLabel.font = .systemFont(ofSize: fontSize, weight: fontWeight)
            }
        }

        if let hint = cornerHint, !hint.isEmpty {
            cornerHintLabel.isHidden = false
            cornerHintLabel.text = hint
        } else {
            cornerHintLabel.isHidden = true
        }

        updateAppearance()
        setNeedsLayout()
    }

    public func apply(theme: KeyboardThemeTokens) {
        self.currentTheme = theme
        updateAppearance()
    }

    private func updateSymbolImage() {
        guard let normal = normalSymbolName else { return }
        let name = (isPressed ? pressedSymbolName : nil) ?? normal
        iconView.image = UIImage(systemName: name, withConfiguration: symbolConfig)
    }

    private func animatePressTransform(pressed: Bool) {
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
            // Ultra-snappy release so rapid typing never feels sticky
            UIView.animate(
                withDuration: 0.06,
                delay: 0,
                options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
            ) {
                self.transform = target
            }
        }
    }

    private func updateAppearance() {
        backgroundColor = .clear
        layer.borderWidth = 0

        let style: GlassKeyStyle
        if isAccentStyle {
            style = isPressed ? .accentPressed : .accent
        } else if isPressed {
            style = .pressed
        } else if isFunctionStyle {
            style = .function
        } else {
            style = .primary
        }

        glassView.apply(
            style: style,
            theme: currentTheme,
            cornerRadius: customCornerRadius,
            gridEdges: seamlessGridEdges
        )

        let fg = isAccentStyle ? UIColor(currentTheme.accentText) : UIColor(currentTheme.primaryText)
        if !usesAttributedTitle {
            titleLabel.textColor = fg
        }
        iconView.tintColor = fg
        cornerHintLabel.textColor = UIColor(currentTheme.secondaryText).withAlphaComponent(0.82)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        let w = bounds.width

        let scale = traitCollection.displayScale
        if !cornerHintLabel.isHidden {
            let inset: CGFloat = w >= 48 ? 5 : 3.5
            cornerHintLabel.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: inset, y: 3, width: max(0, w - 2 * inset), height: 11), scale: scale)
        }
        titleLabel.frame = KeyboardThemeResolver.pixelAlign(
            bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: opticalOffset.x, dy: opticalOffset.y), scale: scale)

        if !iconView.isHidden {
            iconView.frame = bounds.offsetBy(dx: opticalOffset.x, dy: opticalOffset.y)
        }
    }
}
