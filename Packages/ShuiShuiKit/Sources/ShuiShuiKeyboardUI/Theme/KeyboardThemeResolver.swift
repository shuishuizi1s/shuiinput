import UIKit
import ShuiShuiLogic

extension UIColor {
    convenience init(_ token: RGBAColor) {
        self.init(red: token.r, green: token.g, blue: token.b, alpha: token.a)
    }
}

extension KeyboardThemeTokens {
    var gridFace: UIColor {
        UIColor(keyBackground).withAlphaComponent(CGFloat(gridFaceOpacity))
    }

    /// Reuse the function key's neutral 1% fill for otherwise clear controls.
    /// Keep it off the tray and reset it when switching to the floating theme.
    var controlUnderlay: UIColor {
        isSeamlessGrid ? UIColor(functionKeyBackground) : .clear
    }
}

public enum KeyboardThemeResolver {
    /// Visually imperceptible 1% neutral fill used so iOS keyboard extension remote
    /// hit-testing does not treat transparent inter-key gaps or control padding as dead zones.
    static let touchUnderlay = UIColor(RGBAColor(hex: 0x808080, alpha: 0.01))

    public static func tokens(
        for traitCollection: UITraitCollection,
        style: KeyboardVisualStyle = .nativePrecision,
        seamlessGlass: Bool = false,
        accentColorHex: UInt32? = nil
    ) -> KeyboardThemeTokens {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        return KeyboardThemeTokens.tokens(
            style: style,
            isDark: isDark,
            seamlessGlass: seamlessGlass,
            accentColorHex: accentColorHex
        )
    }

    /// Snaps a floating-point layout value to physical screen pixels to eliminate uneven 1px seams.
    @inline(__always)
    public static func pixelAlign(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = scale > 0 ? scale : 3.0
        return (value * s).rounded() / s
    }

    /// Snaps a CGRect's edges cleanly to physical pixel boundaries.
    @inline(__always)
    public static func pixelAlign(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = pixelAlign(rect.minX, scale: scale)
        let minY = pixelAlign(rect.minY, scale: scale)
        let maxX = pixelAlign(rect.maxX, scale: scale)
        let maxY = pixelAlign(rect.maxY, scale: scale)
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }
}
