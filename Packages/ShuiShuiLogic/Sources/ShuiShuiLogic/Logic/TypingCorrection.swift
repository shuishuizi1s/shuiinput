import Foundation

public enum CorrectionStrength: String, CaseIterable, Sendable {
    case off, conservative, standard, enhanced

    public var title: String {
        switch self {
        case .off: return "关闭"
        case .conservative: return "保守"
        case .standard: return "标准"
        case .enhanced: return "增强"
        }
    }

    public var pinyinSchema: String {
        switch self {
        case .off: return "shuishui_pinyin"
        case .conservative: return "shuishui_pinyin_typo"
        case .standard, .enhanced: return "shuishui_pinyin_smart"
        }
    }
}

/// A key-relative offset, in units of one center-to-center key spacing.
/// Touch samples live only for the current word.
public struct LetterTouch: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) {
        self.x = min(0.6, max(-0.6, x))
        self.y = min(0.6, max(-0.6, y))
    }

    private static let positions: [UInt8: (Double, Double)] = {
        var result: [UInt8: (Double, Double)] = [:]
        for (y, row) in LayoutDefinitions.qwertyRows.enumerated() {
            for (x, key) in row.enumerated() {
                if let letter = key.letter.utf8.first {
                    result[letter] = (Double(x) - Double(row.count) / 2, Double(y))
                }
            }
        }
        return result
    }()

    static func proximity(from typed: UInt8, to target: UInt8, at point: Self?) -> Double? {
        guard let a = positions[typed], let b = positions[target] else { return nil }
        let dx = b.0 - a.0, dy = b.1 - a.1
        guard max(abs(dx), abs(dy)) <= 1 else { return nil }
        let projection = ((point?.x ?? 0) * dx + (point?.y ?? 0) * dy) / (dx * dx + dy * dy)
        return min(1, max(-1, projection * 2))
    }
}
