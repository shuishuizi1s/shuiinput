import UIKit
import ShuiShuiLogic

extension UIColor {
    convenience init(_ token: RGBAColor) {
        self.init(red: token.r, green: token.g, blue: token.b, alpha: token.a)
    }
}

public enum KeyboardThemeResolver {
    public static func tokens(
        for traitCollection: UITraitCollection,
        style: KeyboardVisualStyle = .nativePrecision
    ) -> KeyboardThemeTokens {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        return KeyboardThemeTokens.tokens(style: style, isDark: isDark)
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
