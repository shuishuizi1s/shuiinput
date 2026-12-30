import UIKit
import ShuiShuiLogic

/// A category only changes its fill and title color. No button configuration,
/// shadow layout or animated highlight participates in a switch.
@MainActor
final class SymbolCategoryKey: UIControl {
    private let label = UILabel()
    private let rightHairline = CALayer()
    private let bottomHairline = CALayer()
    private var normalFill = UIColor.clear
    private var normalPressedFill = UIColor.clear
    private var selectedFill = UIColor.clear
    private var pressedFill = UIColor.clear
    private var normalText = UIColor.label
    private var normalPressedText = UIColor.label
    private var selectedText = UIColor.label
    private var isSeamless = false
    private let usesPrimaryCornerRadius: Bool
    var hitTestEdgeInsets: UIEdgeInsets = .zero

    init(
        title: String,
        fontSize: CGFloat = 13.5,
        fontWeight: UIFont.Weight = .medium,
        usesPrimaryCornerRadius: Bool = false,
        action: @escaping () -> Void
    ) {
        self.usesPrimaryCornerRadius = usesPrimaryCornerRadius
        super.init(frame: .zero)
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: fontWeight)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        rightHairline.isHidden = true
        bottomHairline.isHidden = true
        layer.addSublayer(rightHairline)
        layer.addSublayer(bottomHairline)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
        layer.cornerCurve = .continuous
        installKeyboardPress(action)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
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
        if !isSeamless && bounds.width > 1 && bounds.height > 1 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        } else {
            layer.shadowPath = nil
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitTestEdgeInsets).contains(point)
    }

    func apply(theme: KeyboardThemeTokens) {
        isSeamless = theme.isSeamlessGrid
        let invertSelected = !isSeamless && theme.functionKeyText != theme.primaryText && theme.accentBackground == theme.functionKeyBackground
        normalFill = UIColor(theme.functionKeyBackground)
        normalPressedFill = UIColor(theme.functionKeyPressedBackground)
        selectedFill = UIColor(invertSelected ? theme.keyBackground : theme.accentBackground)
        pressedFill = UIColor(invertSelected ? theme.keyPressedBackground : theme.accentPressedBackground)
        normalText = UIColor(isSeamless ? theme.primaryText : theme.functionKeyText)
        normalPressedText = UIColor(isSeamless ? (theme.keyPressedText ?? theme.primaryText) : (theme.functionKeyPressedText ?? theme.functionKeyText))
        selectedText = UIColor(invertSelected ? theme.primaryText : theme.accentText)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        if isSeamless {
            layer.cornerRadius = 0
            layer.borderWidth = 0
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            let lineColor = UIColor(theme.hairlineDivider).cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = false
            bottomHairline.isHidden = false
            rightHairline.backgroundColor = lineColor
            bottomHairline.backgroundColor = lineColor
            CATransaction.commit()
        } else {
            layer.cornerRadius = CGFloat(usesPrimaryCornerRadius ? theme.t9CornerRadius : theme.drawerCornerRadius)
            let rawBorderW = theme.functionKeyBorderWidth
            if rawBorderW > 0 && theme.keyBorderAlpha > 0 {
                layer.borderWidth = max(1.0 / scale, (CGFloat(rawBorderW) * scale).rounded() / scale)
                layer.borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor
            } else {
                layer.borderWidth = 0
                layer.borderColor = nil
            }
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = Float(theme.shadowOpacity)
            layer.shadowRadius = CGFloat(theme.shadowRadius)
            layer.shadowOffset = CGSize(width: 0, height: CGFloat(theme.shadowOffsetY))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = true
            bottomHairline.isHidden = true
            CATransaction.commit()
        }
        updateColors()
        setNeedsLayout()
    }

    override var isSelected: Bool {
        didSet {
            guard oldValue != isSelected else { return }
            accessibilityTraits = isSelected ? [.button, .selected] : .button
            updateColors()
        }
    }

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted { updateColors() }
        }
    }

    private func updateColors() {
        if isSelected {
            backgroundColor = isHighlighted ? pressedFill : selectedFill
            label.textColor = selectedText
        } else {
            backgroundColor = isHighlighted ? normalPressedFill : normalFill
            label.textColor = isHighlighted ? normalPressedText : normalText
        }
    }
}

/// The label is also the hit target. A scroll, category change or recycled row
/// invalidates any outstanding lift so it cannot commit the replacement symbol.
@MainActor
final class SymbolKey: UILabel {
    fileprivate var onInsert: ((String) -> Void)?
    private(set) var visualInset: CGFloat = 0
    private var activeTouches = Set<ObjectIdentifier>()
    private var fill = UIColor.clear
    private var pressedFill = UIColor.clear
    private var isSeamless = false
    private let rightHairline = CALayer()
    private let bottomHairline = CALayer()

    init(font: UIFont) {
        super.init(frame: .zero)
        self.font = font
        textAlignment = .center
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        layer.cornerCurve = .continuous
        isOpaque = false
        rightHairline.isHidden = true
        bottomHairline.isHidden = true
        layer.addSublayer(rightHairline)
        layer.addSublayer(bottomHairline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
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
        if !isSeamless && bounds.width > 1 && bounds.height > 1 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        } else {
            layer.shadowPath = nil
        }
    }

    func apply(theme: KeyboardThemeTokens) {
        isSeamless = theme.isSeamlessGrid
        textColor = UIColor(theme.primaryText)
        visualInset = isSeamless ? 0 : KeyboardGrid.gap * 0.5
        fill = isSeamless ? theme.controlUnderlay : UIColor(theme.keyBackground)
        pressedFill = UIColor(theme.keyPressedBackground)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        if isSeamless {
            layer.cornerRadius = 0
            layer.borderWidth = 0
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            let lineColor = UIColor(theme.hairlineDivider).cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = false
            bottomHairline.isHidden = false
            rightHairline.backgroundColor = lineColor
            bottomHairline.backgroundColor = lineColor
            CATransaction.commit()
        } else {
            layer.cornerRadius = CGFloat(theme.drawerCornerRadius)
            layer.borderWidth = max(1.0 / scale, (CGFloat(theme.keyBorderWidth) * scale).rounded() / scale)
            layer.borderColor = UIColor(theme.keyBorder).withAlphaComponent(theme.keyBorderAlpha).cgColor
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = Float(theme.shadowOpacity)
            layer.shadowRadius = CGFloat(theme.shadowRadius)
            layer.shadowOffset = CGSize(width: 0, height: CGFloat(theme.shadowOffsetY))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rightHairline.isHidden = true
            bottomHairline.isHidden = true
            CATransaction.commit()
        }
        layer.backgroundColor = fill.cgColor
        setNeedsLayout()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Both styles use the whole slot, including any space around the label.
        let slot = bounds.insetBy(dx: -visualInset, dy: -visualInset)
        return slot.contains(KeyboardGrid.sharedEdgePoint(point))
    }

    func cancelPress() {
        guard !activeTouches.isEmpty else { return }
        activeTouches.removeAll(keepingCapacity: true)
        layer.backgroundColor = fill.cgColor
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.insert(ObjectIdentifier(touch)) }
        layer.backgroundColor = pressedFill.cgColor
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { activeTouches.remove(ObjectIdentifier(touch)) }
        if activeTouches.isEmpty { layer.backgroundColor = fill.cgColor }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where activeTouches.remove(ObjectIdentifier(touch)) != nil {
            if point(inside: touch.location(in: self), with: event), let text { onInsert?(text) }
        }
        if activeTouches.isEmpty { layer.backgroundColor = fill.cgColor }
    }

    override func accessibilityActivate() -> Bool {
        guard let text, !isHidden else { return false }
        onInsert?(text)
        return true
    }
}

@MainActor
final class SymbolGridView: UIScrollView {
    // Four visible rows plus the partial row at the far edge while scrolling.
    private let keys: [SymbolKey]
    private var symbols: [String] = []
    private var firstRow = -1
    private var lastSize = CGSize.zero
    private var visibleRows = 0

    init(emoji: Bool, onInsert: @escaping (String) -> Void) {
        let font = UIFont.systemFont(ofSize: emoji ? 23 : 16.5)
        keys = (0..<20).map { _ in SymbolKey(font: font) }
        super.init(frame: .zero)
        backgroundColor = .clear
        delaysContentTouches = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        for key in keys {
            key.onInsert = onInsert
            addSubview(key)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func apply(theme: KeyboardThemeTokens) {
        for key in keys { key.apply(theme: theme) }
        lastSize = .zero
        setNeedsLayout()
    }

    func cancelPresses() {
        for key in keys { key.cancelPress() }
    }

    func scrollToStart(replacing items: [String]? = nil) {
        if let items {
            cancelPresses()
            symbols = items
        }
        if isDragging || isTracking {
            panGestureRecognizer.isEnabled = false
            panGestureRecognizer.isEnabled = true
        }
        if isDecelerating || contentOffset != .zero {
            setContentOffset(.zero, animated: false)
        }
        updateRows(replaceText: items != nil)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDecelerating, event?.type == .touches, bounds.contains(point) {
            if #available(iOS 17.4, *) { stopScrollingAndZooming() }
            else { setContentOffset(contentOffset, animated: false) }
        }
        return super.hitTest(point, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateRows()
    }

    private func updateRows(replaceText: Bool = false) {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let width = size.width / 4
        let height = size.height / 4
        let row = max(0, Int(floor(contentOffset.y / height)))
        let rows = contentOffset.y > CGFloat(row) * height ? 5 : 4
        let resized = lastSize != size
        let reposition = resized || row != firstRow || rows != visibleRows
        guard replaceText || reposition else { return }
        lastSize = size
        firstRow = row
        visibleRows = rows
        if resized || replaceText {
            let extent = CGSize(width: size.width, height: CGFloat((symbols.count + 3) / 4) * height)
            if contentSize != extent { contentSize = extent }
        }
        // At the top of the list, changing category only touches the 16 titles.
        if !reposition && row == 0 && rows == 4 && symbols.count >= 16 && !keys[15].isHidden {
            for i in 0..<16 { keys[i].text = symbols[i] }
            return
        }
        for offset in keys.indices {
            let item = row * 4 + offset
            let key = keys[item % keys.count]
            guard offset < rows * 4, symbols.indices.contains(item) else {
                key.cancelPress()
                key.isHidden = true
                continue
            }
            if reposition || key.isHidden {
                let rect = CGRect(x: CGFloat(item % 4) * width, y: CGFloat(item / 4) * height,
                                  width: width, height: height)
                let frame = rect.insetBy(dx: key.visualInset, dy: key.visualInset)
                if key.frame != frame {
                    key.cancelPress()
                    key.frame = frame
                }
                if key.isHidden { key.isHidden = false }
            }
            if key.text != symbols[item] { key.text = symbols[item] }
        }
    }
}
