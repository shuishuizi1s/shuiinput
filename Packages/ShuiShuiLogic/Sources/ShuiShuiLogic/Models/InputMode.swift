import Foundation

public enum InputMode: String, CaseIterable, Codable, Sendable {
    case t9
    case pinyin26
    case english
    case wubi86

    public var shortTitle: String {
        switch self {
        case .t9: return "九"
        case .pinyin26: return "全"
        case .english: return "英"
        case .wubi86: return "五"
        }
    }

    public var displayName: String {
        switch self {
        case .t9: return "九宫格拼音"
        case .pinyin26: return "26 键全拼"
        case .wubi86: return "纯 86 版五笔"
        case .english: return "26 键英文"
        }
    }

    public var rimeSchemaID: String? {
        switch self {
        case .t9: return "shuishui_t9"
        case .pinyin26: return "shuishui_pinyin"
        case .wubi86: return "wubi86"
        case .english: return nil
        }
    }

    /// The switcher, settings and cycling all follow declaration order.
    public func nextCycled() -> InputMode {
        let modes = Self.allCases
        guard let index = modes.firstIndex(of: self) else { return self }
        return modes[(index + 1) % modes.count]
    }
}

public enum PinyinScheme: String, CaseIterable, Codable, Sendable {
    case full
    case flypy
    case zrm
    case mspy
    case sogou

    public var displayName: String {
        switch self {
        case .full: return "全拼"
        case .flypy: return "小鹤双拼"
        case .zrm: return "自然码双拼"
        case .mspy: return "微软双拼"
        case .sogou: return "搜狗双拼"
        }
    }

    public var isDoublePinyin: Bool {
        self != .full
    }

    public func rimeSchemaID(correctionStrength: CorrectionStrength) -> String {
        switch self {
        case .full: return correctionStrength.pinyinSchema
        case .flypy: return "shuishui_double_flypy"
        case .zrm: return "shuishui_double_zrm"
        case .mspy: return "shuishui_double_mspy"
        case .sogou: return "shuishui_double_sogou"
        }
    }
}

public struct Candidate: Equatable, Hashable, Sendable {
    public let index: Int
    public let text: String
    public let comment: String?

    public init(index: Int, text: String, comment: String? = nil) {
        self.index = index
        self.text = text
        self.comment = comment
    }
}

public struct CompositionState: Equatable, Sendable {
    public let preedit: String
    public let committedText: String?
    public let candidates: [Candidate]
    public let hasMoreCandidates: Bool

    public static let empty = CompositionState(
        preedit: "",
        committedText: nil,
        candidates: [],
        hasMoreCandidates: false
    )

    public init(
        preedit: String,
        committedText: String? = nil,
        candidates: [Candidate] = [],
        hasMoreCandidates: Bool = false
    ) {
        self.preedit = preedit
        self.committedText = committedText
        self.candidates = candidates
        self.hasMoreCandidates = hasMoreCandidates
    }

    public var isComposing: Bool {
        !preedit.isEmpty || !candidates.isEmpty
    }
}
