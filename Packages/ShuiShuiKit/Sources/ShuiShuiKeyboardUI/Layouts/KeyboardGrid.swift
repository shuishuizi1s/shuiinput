import UIKit

/// Common edges for the four-row keypad, sidebar and drawers. Round only the final edges.
struct KeyboardGrid {
    static let gap: CGFloat = 7

    // In a zero-gap grid, a shared edge belongs to the cell on its right/below.
    // Absorb rounding when coordinates are converted across several views.
    static func sharedEdgePoint(_ point: CGPoint) -> CGPoint {
        let tolerance: CGFloat = 0.0001
        return CGPoint(x: point.x + tolerance, y: point.y + tolerance)
    }

    let size: CGSize
    let scale: CGFloat
    let gap: CGFloat

    init(size: CGSize, scale: CGFloat, gap: CGFloat = Self.gap) {
        self.size = size
        self.scale = scale
        self.gap = gap
    }

    var rowHeight: CGFloat { (size.height - 3 * gap) / 4 }

    static let qwertyMinInnerKeyWidth: CGFloat = 39

    /// Horizontal range of the QWERTY bottom-row 中/英 key for a given keyboard width.
    static func qwertyLangRange(width: CGFloat, isSeamless: Bool) -> (minX: CGFloat, width: CGFloat) {
        if isSeamless {
            let keyW10 = width / 10
            return (7 * keyW10, 1.25 * keyW10)
        }
        let hGap: CGFloat = 5
        let keyW10 = (width - hGap * 9) / 10
        let pitch = keyW10 + hGap
        let innerW = max(qwertyMinInnerKeyWidth, pitch * 1.25 - hGap)
        return (7 * pitch, innerW)
    }

    func frame(row: Int, col: Int, rowSpan: Int = 1, colSpan: Int = 1) -> CGRect {
        let unit = (size.width - 4 * gap) / (3 + 2 * 0.86)
        func edge(_ column: Int) -> CGFloat {
            if column == 0 { return 0 }
            if column == 5 { return size.width + gap }
            return unit * (0.86 + CGFloat(column - 1)) + CGFloat(column) * gap
        }
        let x = edge(col)
        let pitch = rowHeight + gap
        return KeyboardThemeResolver.pixelAlign(
            CGRect(x: x, y: CGFloat(row) * pitch, width: edge(col + colSpan) - gap - x,
                   height: pitch * CGFloat(rowSpan) - gap), scale: scale)
    }
}
