import Foundation

public struct RGBAColor: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(1.0, max(0.0, r))
        self.g = min(1.0, max(0.0, g))
        self.b = min(1.0, max(0.0, b))
        self.a = min(1.0, max(0.0, a))
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
        self.a = alpha
    }

    public var hexRGB: UInt32 {
        let ri = UInt32((min(1.0, max(0.0, r)) * 255.0).rounded())
        let gi = UInt32((min(1.0, max(0.0, g)) * 255.0).rounded())
        let bi = UInt32((min(1.0, max(0.0, b)) * 255.0).rounded())
        return (ri << 16) | (gi << 8) | bi
    }

    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    func darkened(by factor: Double) -> RGBAColor {
        let keep = min(1.0, max(0.0, 1.0 - factor))
        return RGBAColor(r: r * keep, g: g * keep, b: b * keep, a: a)
    }

    func lightened(by factor: Double) -> RGBAColor {
        let mix = min(1.0, max(0.0, factor))
        return RGBAColor(
            r: r + (1.0 - r) * mix,
            g: g + (1.0 - g) * mix,
            b: b + (1.0 - b) * mix,
            a: a
        )
    }
}

/// Selectable keyboard visual craftsmanship style.
public enum KeyboardVisualStyle: String, CaseIterable, Codable, Sendable {
    /// Plan A (Default): Apple-grade crisp native precision with graded continuous squircles,
    /// pixel-aligned hairlines, subtle top specular highlight, and gentle 1pt contact shadow.
    case nativePrecision
    /// Pure flat matte native precision with zero shadow, zero border, tight continuous corners,
    /// and high-contrast solid neutral gray steps.
    case nativeFlat
    /// Seamless edge-to-edge matrix with zero inter-key gaps, zero side margins,
    /// 1px hairline grid dividers, subtle tonal function key contrast, and minimal flat top bar.
    case seamlessGrid
    /// Pure flat 1-bit high-contrast black & white with zero intermediate gray and inverted press state.
    case pureMono
    /// Pure flat piano-key contrast: solid white keys on pure black tray (inverted in dark mode).
    case pianoBW
    /// Pure flat cool titanium matte blocks with zero shadow, zero border, and restrained cobalt accent.
    case titaniumMatte
    /// Pure flat neutral graphite matte blocks with zero shadow, zero border, and Braun orange accent.
    case graphiteBraun

    public var displayName: String {
        switch self {
        case .nativePrecision: return "精工原生"
        case .nativeFlat: return "扁平原生"
        case .seamlessGrid: return "无界一体"
        case .pureMono: return "纯黑白"
        case .pianoBW: return "黑白琴键"
        case .titaniumMatte: return "钛雾冷灰"
        case .graphiteBraun: return "石墨点橙"
        }
    }

    public var shortName: String {
        switch self {
        case .nativePrecision: return "精工"
        case .nativeFlat: return "扁平"
        case .seamlessGrid: return "无界"
        case .pureMono: return "纯黑白"
        case .pianoBW: return "琴键"
        case .titaniumMatte: return "钛雾"
        case .graphiteBraun: return "石墨"
        }
    }

    public var nextStyle: KeyboardVisualStyle {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .nativePrecision }
        return all[(idx + 1) % all.count]
    }
}

/// Visual tokens defining graded continuous curvature, pixel-aligned borders, micro-shadows,
/// specular highlights, and optical typography parameters for each theme style and polarity.
public struct KeyboardThemeTokens: Equatable, Sendable {
    public let style: KeyboardVisualStyle
    public let isDark: Bool

    public let keyboardBackground: RGBAColor
    public let topBarBackground: RGBAColor
    public let keyBackground: RGBAColor
    public let keyPressedBackground: RGBAColor
    public let functionKeyBackground: RGBAColor
    public let functionKeyPressedBackground: RGBAColor

    public var popupBackground: RGBAColor { keyBackground }
    public var isSeamlessGrid: Bool { style == .seamlessGrid }
    public var isPureFlat: Bool {
        switch style {
        case .nativeFlat, .pureMono, .pianoBW, .titaniumMatte, .graphiteBraun: return true
        case .nativePrecision, .seamlessGrid: return false
        }
    }
    public private(set) var usesSeamlessGlass = false

    // Leave the neutral control fill and accent colors independent of the glass.
    public var gridFaceOpacity: Double {
        usesSeamlessGlass ? (isDark ? 0.44 : 0.76) : keyBackground.a
    }

    public let keyBorder: RGBAColor
    public let keyBorderWidth: Double
    public let functionKeyBorderWidth: Double
    public let keyBorderAlpha: Double

    // Graded continuous (.continuous) superellipse corner radii
    public let keyCornerRadius: Double
    public let t9CornerRadius: Double
    public let qwertyCornerRadius: Double
    public let numberRowCornerRadius: Double
    public let drawerCornerRadius: Double
    public let popupCornerRadius: Double
    public let brandCornerRadius: Double
    public let sidebarInset: Double

    // Physical depth & tactile feel
    public let topHighlightAlpha: Double
    public let shadowOpacity: Double
    public let shadowRadius: Double
    public let shadowOffsetY: Double
    public let pressScale: Double
    public let pressOffsetY: Double

    // Typography & accent colors
    public let primaryText: RGBAColor
    public let secondaryText: RGBAColor
    public let topBarText: RGBAColor
    public let functionKeyText: RGBAColor
    public let keyPressedText: RGBAColor?
    public let functionKeyPressedText: RGBAColor?
    public private(set) var accentBackground: RGBAColor
    public private(set) var accentPressedBackground: RGBAColor
    public private(set) var accentBorder: RGBAColor
    public private(set) var accentText: RGBAColor
    public private(set) var accentPressedText: RGBAColor?
    public let toolbarIcon: RGBAColor
    public let hairlineDivider: RGBAColor

    // Style-specific optical traits
    public let showsT9DigitIndex: Bool
    public let usesCapsuleBrand: Bool

    public init(
        style: KeyboardVisualStyle,
        isDark: Bool,
        keyboardBackground: RGBAColor,
        topBarBackground: RGBAColor,
        keyBackground: RGBAColor,
        keyPressedBackground: RGBAColor,
        functionKeyBackground: RGBAColor,
        functionKeyPressedBackground: RGBAColor? = nil,
        keyBorder: RGBAColor,
        keyBorderWidth: Double,
        functionKeyBorderWidth: Double? = nil,
        keyBorderAlpha: Double,
        keyCornerRadius: Double,
        t9CornerRadius: Double,
        qwertyCornerRadius: Double,
        numberRowCornerRadius: Double,
        drawerCornerRadius: Double,
        popupCornerRadius: Double,
        brandCornerRadius: Double,
        sidebarInset: Double,
        topHighlightAlpha: Double,
        shadowOpacity: Double,
        shadowRadius: Double,
        shadowOffsetY: Double,
        pressScale: Double,
        pressOffsetY: Double,
        primaryText: RGBAColor,
        secondaryText: RGBAColor,
        topBarText: RGBAColor? = nil,
        functionKeyText: RGBAColor? = nil,
        keyPressedText: RGBAColor? = nil,
        functionKeyPressedText: RGBAColor? = nil,
        accentBackground: RGBAColor,
        accentPressedBackground: RGBAColor,
        accentBorder: RGBAColor,
        accentText: RGBAColor,
        accentPressedText: RGBAColor? = nil,
        toolbarIcon: RGBAColor,
        hairlineDivider: RGBAColor,
        showsT9DigitIndex: Bool,
        usesCapsuleBrand: Bool
    ) {
        self.style = style
        self.isDark = isDark
        self.keyboardBackground = keyboardBackground
        self.topBarBackground = topBarBackground
        self.keyBackground = keyBackground
        self.keyPressedBackground = keyPressedBackground
        self.functionKeyBackground = functionKeyBackground
        self.functionKeyPressedBackground = functionKeyPressedBackground ?? keyPressedBackground
        self.keyBorder = keyBorder
        self.keyBorderWidth = keyBorderWidth
        self.functionKeyBorderWidth = functionKeyBorderWidth ?? keyBorderWidth
        self.keyBorderAlpha = keyBorderAlpha
        self.keyCornerRadius = keyCornerRadius
        self.t9CornerRadius = t9CornerRadius
        self.qwertyCornerRadius = qwertyCornerRadius
        self.numberRowCornerRadius = numberRowCornerRadius
        self.drawerCornerRadius = drawerCornerRadius
        self.popupCornerRadius = popupCornerRadius
        self.brandCornerRadius = brandCornerRadius
        self.sidebarInset = sidebarInset
        self.topHighlightAlpha = topHighlightAlpha
        self.shadowOpacity = shadowOpacity
        self.shadowRadius = shadowRadius
        self.shadowOffsetY = shadowOffsetY
        self.pressScale = pressScale
        self.pressOffsetY = pressOffsetY
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.topBarText = topBarText ?? primaryText
        self.functionKeyText = functionKeyText ?? primaryText
        self.keyPressedText = keyPressedText
        self.functionKeyPressedText = functionKeyPressedText
        self.accentBackground = accentBackground
        self.accentPressedBackground = accentPressedBackground
        self.accentBorder = accentBorder
        self.accentText = accentText
        self.accentPressedText = accentPressedText
        self.toolbarIcon = toolbarIcon
        self.hairlineDivider = hairlineDivider
        self.showsT9DigitIndex = showsT9DigitIndex
        self.usesCapsuleBrand = usesCapsuleBrand
    }

    /// Concentric inner radius for inset pills (e.g. T9 pinyin sidebar selection highlight).
    public var sidebarPillCornerRadius: Double {
        max(4.0, t9CornerRadius - sidebarInset)
    }

    public static let defaultAccentHex: UInt32 = 0x0A84FF

    public static let presetAccentHexes: [UInt32] = [
        defaultAccentHex,
        0x30D158,
        0xE25822,
        0xFF453A,
        0xBF5AF2,
    ]

    public static func tokens(
        style: KeyboardVisualStyle,
        isDark: Bool,
        seamlessGlass: Bool = false,
        accentColorHex: UInt32? = nil
    ) -> KeyboardThemeTokens {
        var tokens: KeyboardThemeTokens
        switch style {
        case .nativePrecision:
            tokens = isDark ? .nativePrecisionDark : .nativePrecisionLight
        case .nativeFlat:
            tokens = isDark ? .nativeFlatDark : .nativeFlatLight
        case .seamlessGrid:
            tokens = isDark ? .seamlessGridDark : .seamlessGridLight
            tokens.usesSeamlessGlass = seamlessGlass
        case .pureMono:
            tokens = isDark ? .pureMonoDark : .pureMonoLight
        case .pianoBW:
            tokens = isDark ? .pianoBWDark : .pianoBWLight
        case .titaniumMatte:
            tokens = isDark ? .titaniumMatteDark : .titaniumMatteLight
        case .graphiteBraun:
            tokens = isDark ? .graphiteBraunDark : .graphiteBraunLight
        }
        if let rawHex = accentColorHex {
            let hex = rawHex & 0xFFFFFF
            if hex != defaultAccentHex {
                let base = RGBAColor(hex: hex)
                let lum = base.relativeLuminance
                tokens.accentBackground = base
                tokens.accentPressedBackground = lum < 0.08 ? base.lightened(by: 0.22) : base.darkened(by: 0.18)
                tokens.accentBorder = isDark ? base.lightened(by: 0.30) : base.darkened(by: 0.22)
                tokens.accentText = lum > 0.52 ? RGBAColor(hex: 0x111317) : RGBAColor(hex: 0xFFFFFF)
                tokens.accentPressedText = nil
            }
        }
        return tokens
    }

    // Default aliases map to Plan A (Crisp Native Precision)
    public static let light = nativePrecisionLight
    public static let dark = nativePrecisionDark

    // MARK: - Plan A: 精工原生 (Crisp Native Precision)

    public static let nativePrecisionLight = KeyboardThemeTokens(
        style: .nativePrecision,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xE7E9EE),
        topBarBackground: RGBAColor(hex: 0xE7E9EE),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyBackground: RGBAColor(hex: 0xC4C9D4),
        keyBorder: RGBAColor(hex: 0x12161C),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.08,
        keyCornerRadius: 13.0,
        t9CornerRadius: 13.0,
        qwertyCornerRadius: 8.5,
        numberRowCornerRadius: 7.5,
        drawerCornerRadius: 11.0,
        popupCornerRadius: 14.0,
        brandCornerRadius: 14.5,
        sidebarInset: 4.0,
        topHighlightAlpha: 0.75,
        shadowOpacity: 0.16,
        shadowRadius: 0.6,
        shadowOffsetY: 1.0,
        pressScale: 0.968,
        pressOffsetY: 0.7,
        primaryText: RGBAColor(hex: 0x111317),
        secondaryText: RGBAColor(hex: 0x5A606D),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x006BE0),
        accentBorder: RGBAColor(hex: 0x005ABE),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x111317),
        hairlineDivider: RGBAColor(hex: 0x12161C, alpha: 0.09),
        showsT9DigitIndex: false,
        usesCapsuleBrand: true
    )

    public static let nativePrecisionDark = KeyboardThemeTokens(
        style: .nativePrecision,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x1E1E21),
        topBarBackground: RGBAColor(hex: 0x1E1E21),
        keyBackground: RGBAColor(hex: 0x55555E),
        keyPressedBackground: RGBAColor(hex: 0x55555E),
        functionKeyBackground: RGBAColor(hex: 0x35353B),
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.10,
        keyCornerRadius: 13.0,
        t9CornerRadius: 13.0,
        qwertyCornerRadius: 8.5,
        numberRowCornerRadius: 7.5,
        drawerCornerRadius: 11.0,
        popupCornerRadius: 14.0,
        brandCornerRadius: 14.5,
        sidebarInset: 4.0,
        topHighlightAlpha: 0.10,
        shadowOpacity: 0.42,
        shadowRadius: 0.6,
        shadowOffsetY: 1.0,
        pressScale: 0.968,
        pressOffsetY: 0.7,
        primaryText: RGBAColor(hex: 0xF5F6F8),
        secondaryText: RGBAColor(hex: 0xA1A6B2),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x0068D6),
        accentBorder: RGBAColor(hex: 0x60A5FA),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xF5F6F8),
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.11),
        showsT9DigitIndex: false,
        usesCapsuleBrand: true
    )

    // MARK: - Pure Flat: 扁平原生 (Flat Matte Native)

    public static let nativeFlatLight = KeyboardThemeTokens(
        style: .nativeFlat,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xE7E9EE),
        topBarBackground: RGBAColor(hex: 0xE7E9EE),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0xD5DAE4),
        functionKeyBackground: RGBAColor(hex: 0xC4C9D4),
        functionKeyPressedBackground: RGBAColor(hex: 0xAEB4C2),
        keyBorder: RGBAColor(hex: 0x111317),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 7.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x111317),
        secondaryText: RGBAColor(hex: 0x5A606D),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x006BE0),
        accentBorder: RGBAColor(hex: 0x0A84FF),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x111317),
        hairlineDivider: RGBAColor(hex: 0x111317, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let nativeFlatDark = KeyboardThemeTokens(
        style: .nativeFlat,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x1E1E21),
        topBarBackground: RGBAColor(hex: 0x1E1E21),
        keyBackground: RGBAColor(hex: 0x55555E),
        keyPressedBackground: RGBAColor(hex: 0x6E6E78),
        functionKeyBackground: RGBAColor(hex: 0x35353B),
        functionKeyPressedBackground: RGBAColor(hex: 0x4B4B54),
        keyBorder: RGBAColor(hex: 0xF5F6F8),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 7.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xF5F6F8),
        secondaryText: RGBAColor(hex: 0xA1A6B2),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x0068D6),
        accentBorder: RGBAColor(hex: 0x0A84FF),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xF5F6F8),
        hairlineDivider: RGBAColor(hex: 0xF5F6F8, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    // MARK: - Plan B1: 无界一体 (Seamless Tonal Matrix)

    // In iOS keyboard extensions a fully transparent area may miss touches
    // even when UIView.hitTest finds the key. Paint the controls, not the tray.
    private static let seamlessControlFill = RGBAColor(hex: 0x808080, alpha: 0.01)

    public static let seamlessGridLight = KeyboardThemeTokens(
        style: .seamlessGrid,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xE5E6EA),
        topBarBackground: RGBAColor(hex: 0x000000, alpha: 0.0),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0x000000, alpha: 0.09),
        functionKeyBackground: seamlessControlFill,
        keyBorder: RGBAColor(hex: 0x000000),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.13,
        keyCornerRadius: 0.0,
        t9CornerRadius: 0.0,
        qwertyCornerRadius: 0.0,
        numberRowCornerRadius: 0.0,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 11.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x111317),
        secondaryText: RGBAColor(hex: 0x6E7480),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x006BE0),
        accentBorder: RGBAColor(hex: 0x005ABE),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x232830),
        hairlineDivider: RGBAColor(hex: 0x000000, alpha: 0.13),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let seamlessGridDark = KeyboardThemeTokens(
        style: .seamlessGrid,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x1C1C1E),
        topBarBackground: RGBAColor(hex: 0x000000, alpha: 0.0),
        keyBackground: RGBAColor(hex: 0x3A3A3E),
        keyPressedBackground: RGBAColor(hex: 0xFFFFFF, alpha: 0.18),
        functionKeyBackground: seamlessControlFill,
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.15,
        keyCornerRadius: 0.0,
        t9CornerRadius: 0.0,
        qwertyCornerRadius: 0.0,
        numberRowCornerRadius: 0.0,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 11.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xF7F7F9),
        secondaryText: RGBAColor(hex: 0x9CA3AF),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x0068D6),
        accentBorder: RGBAColor(hex: 0x60A5FA),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xE5E7EB),
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.15),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    // MARK: - Pure Flat: 纯黑白 (1-Bit Pure Black & White)

    public static let pureMonoLight = KeyboardThemeTokens(
        style: .pureMono,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xD6D9DF),
        topBarBackground: RGBAColor(hex: 0xD6D9DF),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0x000000),
        functionKeyBackground: RGBAColor(hex: 0x000000),
        functionKeyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        keyBorder: RGBAColor(hex: 0x000000),
        keyBorderWidth: 1.25,
        keyBorderAlpha: 1.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x000000),
        secondaryText: RGBAColor(hex: 0x4A4A4A),
        topBarText: RGBAColor(hex: 0x000000),
        functionKeyText: RGBAColor(hex: 0xFFFFFF),
        keyPressedText: RGBAColor(hex: 0xFFFFFF),
        functionKeyPressedText: RGBAColor(hex: 0x000000),
        accentBackground: RGBAColor(hex: 0x000000),
        accentPressedBackground: RGBAColor(hex: 0xFFFFFF),
        accentBorder: RGBAColor(hex: 0x000000),
        accentText: RGBAColor(hex: 0xFFFFFF),
        accentPressedText: RGBAColor(hex: 0x000000),
        toolbarIcon: RGBAColor(hex: 0x000000),
        hairlineDivider: RGBAColor(hex: 0x000000, alpha: 0.16),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let pureMonoDark = KeyboardThemeTokens(
        style: .pureMono,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x18181A),
        topBarBackground: RGBAColor(hex: 0x18181A),
        keyBackground: RGBAColor(hex: 0x000000),
        keyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyPressedBackground: RGBAColor(hex: 0x000000),
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 1.25,
        keyBorderAlpha: 1.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xFFFFFF),
        secondaryText: RGBAColor(hex: 0xB5B5B5),
        topBarText: RGBAColor(hex: 0xFFFFFF),
        functionKeyText: RGBAColor(hex: 0x000000),
        keyPressedText: RGBAColor(hex: 0x000000),
        functionKeyPressedText: RGBAColor(hex: 0xFFFFFF),
        accentBackground: RGBAColor(hex: 0xFFFFFF),
        accentPressedBackground: RGBAColor(hex: 0x000000),
        accentBorder: RGBAColor(hex: 0xFFFFFF),
        accentText: RGBAColor(hex: 0x000000),
        accentPressedText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xFFFFFF),
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.18),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    // MARK: - Pure Flat: 黑白琴键 (Piano Keys High Contrast)

    public static let pianoBWLight = KeyboardThemeTokens(
        style: .pianoBW,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xD6D9DF),
        topBarBackground: RGBAColor(hex: 0xD6D9DF),
        keyBackground: RGBAColor(hex: 0x000000),
        keyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyPressedBackground: RGBAColor(hex: 0x000000),
        keyBorder: RGBAColor(hex: 0x000000),
        keyBorderWidth: 0.0,
        functionKeyBorderWidth: 0.0,
        keyBorderAlpha: 1.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xFFFFFF),
        secondaryText: RGBAColor(hex: 0x555555),
        topBarText: RGBAColor(hex: 0x000000),
        functionKeyText: RGBAColor(hex: 0x000000),
        keyPressedText: RGBAColor(hex: 0x000000),
        functionKeyPressedText: RGBAColor(hex: 0xFFFFFF),
        accentBackground: RGBAColor(hex: 0x000000),
        accentPressedBackground: RGBAColor(hex: 0xFFFFFF),
        accentBorder: RGBAColor(hex: 0x000000),
        accentText: RGBAColor(hex: 0xFFFFFF),
        accentPressedText: RGBAColor(hex: 0x000000),
        toolbarIcon: RGBAColor(hex: 0x000000),
        hairlineDivider: RGBAColor(hex: 0x000000, alpha: 0.14),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let pianoBWDark = KeyboardThemeTokens(
        style: .pianoBW,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x18181A),
        topBarBackground: RGBAColor(hex: 0x18181A),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0x000000),
        functionKeyBackground: RGBAColor(hex: 0x000000),
        functionKeyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 0.0,
        functionKeyBorderWidth: 1.0,
        keyBorderAlpha: 1.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x000000),
        secondaryText: RGBAColor(hex: 0xA6A6A6),
        topBarText: RGBAColor(hex: 0xFFFFFF),
        functionKeyText: RGBAColor(hex: 0xFFFFFF),
        keyPressedText: RGBAColor(hex: 0xFFFFFF),
        functionKeyPressedText: RGBAColor(hex: 0x000000),
        accentBackground: RGBAColor(hex: 0xFFFFFF),
        accentPressedBackground: RGBAColor(hex: 0x000000),
        accentBorder: RGBAColor(hex: 0xFFFFFF),
        accentText: RGBAColor(hex: 0x000000),
        accentPressedText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xFFFFFF),
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.16),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    // MARK: - Pure Flat: 钛雾冷灰 (Titanium Matte)

    public static let titaniumMatteLight = KeyboardThemeTokens(
        style: .titaniumMatte,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xD6D9DF),
        topBarBackground: RGBAColor(hex: 0xD6D9DF),
        keyBackground: RGBAColor(hex: 0xF8F9FB),
        keyPressedBackground: RGBAColor(hex: 0xC6CDD9),
        functionKeyBackground: RGBAColor(hex: 0xE5E8EE),
        functionKeyPressedBackground: RGBAColor(hex: 0xC6CDD9),
        keyBorder: RGBAColor(hex: 0x13161C),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x13161C),
        secondaryText: RGBAColor(hex: 0x6D7482),
        accentBackground: RGBAColor(hex: 0x2563EB),
        accentPressedBackground: RGBAColor(hex: 0x1D4ED8),
        accentBorder: RGBAColor(hex: 0x2563EB),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x13161C),
        hairlineDivider: RGBAColor(hex: 0x13161C, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let titaniumMatteDark = KeyboardThemeTokens(
        style: .titaniumMatte,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x18181A),
        topBarBackground: RGBAColor(hex: 0x18181A),
        keyBackground: RGBAColor(hex: 0x2F3542),
        keyPressedBackground: RGBAColor(hex: 0x41495A),
        functionKeyBackground: RGBAColor(hex: 0x232732),
        functionKeyPressedBackground: RGBAColor(hex: 0x343A4A),
        keyBorder: RGBAColor(hex: 0xEDF0F5),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xEDF0F5),
        secondaryText: RGBAColor(hex: 0x868E9E),
        accentBackground: RGBAColor(hex: 0x3B82F6),
        accentPressedBackground: RGBAColor(hex: 0x2563EB),
        accentBorder: RGBAColor(hex: 0x3B82F6),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xEDF0F5),
        hairlineDivider: RGBAColor(hex: 0xEDF0F5, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    // MARK: - Pure Flat: 石墨点橙 (Graphite Matte + Braun Orange)

    public static let graphiteBraunLight = KeyboardThemeTokens(
        style: .graphiteBraun,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xD6D9DF),
        topBarBackground: RGBAColor(hex: 0xD6D9DF),
        keyBackground: RGBAColor(hex: 0xFCFCFD),
        keyPressedBackground: RGBAColor(hex: 0xC7CACF),
        functionKeyBackground: RGBAColor(hex: 0xE6E7EA),
        functionKeyPressedBackground: RGBAColor(hex: 0xC7CACF),
        keyBorder: RGBAColor(hex: 0x141517),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0x141517),
        secondaryText: RGBAColor(hex: 0x70747D),
        accentBackground: RGBAColor(hex: 0xE25822),
        accentPressedBackground: RGBAColor(hex: 0xC44717),
        accentBorder: RGBAColor(hex: 0xE25822),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x141517),
        hairlineDivider: RGBAColor(hex: 0x141517, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )

    public static let graphiteBraunDark = KeyboardThemeTokens(
        style: .graphiteBraun,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x18181A),
        topBarBackground: RGBAColor(hex: 0x18181A),
        keyBackground: RGBAColor(hex: 0x303136),
        keyPressedBackground: RGBAColor(hex: 0x42444B),
        functionKeyBackground: RGBAColor(hex: 0x232428),
        functionKeyPressedBackground: RGBAColor(hex: 0x35373D),
        keyBorder: RGBAColor(hex: 0xF0F1F4),
        keyBorderWidth: 0.0,
        keyBorderAlpha: 0.0,
        keyCornerRadius: 9.0,
        t9CornerRadius: 9.0,
        qwertyCornerRadius: 6.0,
        numberRowCornerRadius: 5.5,
        drawerCornerRadius: 8.0,
        popupCornerRadius: 10.0,
        brandCornerRadius: 6.0,
        sidebarInset: 3.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.0,
        shadowRadius: 0.0,
        shadowOffsetY: 0.0,
        pressScale: 1.0,
        pressOffsetY: 0.0,
        primaryText: RGBAColor(hex: 0xF0F1F4),
        secondaryText: RGBAColor(hex: 0x888C96),
        accentBackground: RGBAColor(hex: 0xEB652F),
        accentPressedBackground: RGBAColor(hex: 0xCE5220),
        accentBorder: RGBAColor(hex: 0xEB652F),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xF0F1F4),
        hairlineDivider: RGBAColor(hex: 0xF0F1F4, alpha: 0.08),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )
}
