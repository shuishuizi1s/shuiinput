import Foundation

public struct RGBAColor: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
        self.a = alpha
    }
}

/// Selectable keyboard visual craftsmanship style.
public enum KeyboardVisualStyle: String, CaseIterable, Codable, Sendable {
    /// Plan A (Default): Apple-grade crisp native precision with graded continuous squircles,
    /// pixel-aligned hairlines, subtle top specular highlight, and gentle 1pt contact shadow.
    case nativePrecision
    /// Seamless edge-to-edge matrix with zero inter-key gaps, zero side margins,
    /// 1px hairline grid dividers, subtle tonal function key contrast, and minimal flat top bar.
    case seamlessGrid

    public var displayName: String {
        switch self {
        case .nativePrecision: return "精工原生"
        case .seamlessGrid: return "无界一体"
        }
    }

    public var shortName: String {
        switch self {
        case .nativePrecision: return "精工"
        case .seamlessGrid: return "无界"
        }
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

    public var popupBackground: RGBAColor { keyBackground }
    public var isSeamlessGrid: Bool { style == .seamlessGrid }

    public let keyBorder: RGBAColor
    public let keyBorderWidth: Double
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
    public let accentBackground: RGBAColor
    public let accentPressedBackground: RGBAColor
    public let accentBorder: RGBAColor
    public let accentText: RGBAColor
    public let toolbarIcon: RGBAColor
    public let hairlineDivider: RGBAColor

    // Style-specific optical traits
    public let showsT9DigitIndex: Bool
    public let usesCapsuleBrand: Bool

    /// Concentric inner radius for inset pills (e.g. T9 pinyin sidebar selection highlight).
    public var sidebarPillCornerRadius: Double {
        max(4.0, t9CornerRadius - sidebarInset)
    }

    public static func tokens(style: KeyboardVisualStyle, isDark: Bool) -> KeyboardThemeTokens {
        switch (style, isDark) {
        case (.nativePrecision, false): return .nativePrecisionLight
        case (.nativePrecision, true): return .nativePrecisionDark
        case (.seamlessGrid, false): return .seamlessGridLight
        case (.seamlessGrid, true): return .seamlessGridDark
        }
    }

    // Default aliases map to Plan A (Crisp Native Precision)
    public static let light = nativePrecisionLight
    public static let dark = nativePrecisionDark

    // MARK: - Plan A: 精工原生 (Crisp Native Precision)

    public static let nativePrecisionLight = KeyboardThemeTokens(
        style: .nativePrecision,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xD6D9DF),
        topBarBackground: RGBAColor(hex: 0xD6D9DF),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0xFFFFFF),
        functionKeyBackground: RGBAColor(hex: 0xFFFFFF),
        keyBorder: RGBAColor(hex: 0x12161C),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.16,
        keyCornerRadius: 13.0,
        t9CornerRadius: 13.0,
        qwertyCornerRadius: 8.5,
        numberRowCornerRadius: 7.5,
        drawerCornerRadius: 11.0,
        popupCornerRadius: 14.0,
        brandCornerRadius: 14.5,
        sidebarInset: 4.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.17,
        shadowRadius: 0.8,
        shadowOffsetY: 1.0,
        pressScale: 0.968,
        pressOffsetY: 0.7,
        primaryText: RGBAColor(hex: 0x111317),
        secondaryText: RGBAColor(hex: 0x6E7480),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x006BE0),
        accentBorder: RGBAColor(hex: 0x005ABE),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0x181B20),
        hairlineDivider: RGBAColor(hex: 0x12161C, alpha: 0.10),
        showsT9DigitIndex: false,
        usesCapsuleBrand: true
    )

    public static let nativePrecisionDark = KeyboardThemeTokens(
        style: .nativePrecision,
        isDark: true,
        keyboardBackground: RGBAColor(hex: 0x18181A),
        topBarBackground: RGBAColor(hex: 0x18181A),
        keyBackground: RGBAColor(hex: 0x48484C),
        keyPressedBackground: RGBAColor(hex: 0x48484C),
        functionKeyBackground: RGBAColor(hex: 0x48484C),
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.15,
        keyCornerRadius: 13.0,
        t9CornerRadius: 13.0,
        qwertyCornerRadius: 8.5,
        numberRowCornerRadius: 7.5,
        drawerCornerRadius: 11.0,
        popupCornerRadius: 14.0,
        brandCornerRadius: 14.5,
        sidebarInset: 4.0,
        topHighlightAlpha: 0.0,
        shadowOpacity: 0.44,
        shadowRadius: 0.8,
        shadowOffsetY: 1.0,
        pressScale: 0.968,
        pressOffsetY: 0.7,
        primaryText: RGBAColor(hex: 0xF7F7F9),
        secondaryText: RGBAColor(hex: 0x9CA3AF),
        accentBackground: RGBAColor(hex: 0x0A84FF),
        accentPressedBackground: RGBAColor(hex: 0x0068D6),
        accentBorder: RGBAColor(hex: 0x60A5FA),
        accentText: RGBAColor(hex: 0xFFFFFF),
        toolbarIcon: RGBAColor(hex: 0xF3F4F6),
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.11),
        showsT9DigitIndex: false,
        usesCapsuleBrand: true
    )

    // MARK: - Plan B1: 无界一体 (Seamless Tonal Matrix)

    public static let seamlessGridLight = KeyboardThemeTokens(
        style: .seamlessGrid,
        isDark: false,
        keyboardBackground: RGBAColor(hex: 0xE5E6EA),
        topBarBackground: RGBAColor(hex: 0x000000, alpha: 0.0),
        keyBackground: RGBAColor(hex: 0xFFFFFF),
        keyPressedBackground: RGBAColor(hex: 0x000000, alpha: 0.10),
        functionKeyBackground: RGBAColor(hex: 0x000000, alpha: 0.0),
        keyBorder: RGBAColor(hex: 0x000000),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.22,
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
        hairlineDivider: RGBAColor(hex: 0x000000, alpha: 0.22),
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
        functionKeyBackground: RGBAColor(hex: 0x000000, alpha: 0.0),
        keyBorder: RGBAColor(hex: 0xFFFFFF),
        keyBorderWidth: 0.67,
        keyBorderAlpha: 0.20,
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
        hairlineDivider: RGBAColor(hex: 0xFFFFFF, alpha: 0.20),
        showsT9DigitIndex: false,
        usesCapsuleBrand: false
    )
}
