import Foundation

public struct QwertyKeySpec: Equatable, Sendable {
    public let id: String
    public let letter: String
    public let flickPunctuation: String
    public let wubiHint: String

    public init(letter: String, flickPunctuation: String, wubiHint: String) {
        self.id = "qwerty.\(letter)"
        self.letter = letter
        self.flickPunctuation = flickPunctuation
        self.wubiHint = wubiHint
    }
}

public enum T9CellAction: Equatable, Sendable {
    case openNumbers
    case openSymbols
    case switchToEnglish
    case openEmoji
    case multiTapPunctuation
    case digit(String, label: String)
    case delete
    case segment
    case returnKey
    case space

    public var directionalLongPressOptions: DirectionalLongPressOptions? {
        switch self {
        case .multiTapPunctuation:
            return DirectionalLongPressOptions(left: "，", up: "。", right: "？", down: "！")
        case let .digit(_, label):
            let chars = label.lowercased().map(String.init)
            guard chars.count >= 3 else { return nil }
            return DirectionalLongPressOptions(
                left: chars[0],
                up: chars[1],
                right: chars[2],
                down: chars.count >= 4 ? chars[3] : nil
            )
        default:
            return nil
        }
    }
}

public struct T9CellSpec: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let sfSymbolName: String?
    public let row: Int
    public let col: Int
    public let rowSpan: Int
    public let colSpan: Int
    public let isFunctionStyle: Bool
    public let action: T9CellAction

    public init(
        id: String,
        title: String? = nil,
        sfSymbolName: String? = nil,
        row: Int,
        col: Int,
        rowSpan: Int = 1,
        colSpan: Int = 1,
        isFunctionStyle: Bool = false,
        action: T9CellAction
    ) {
        self.id = id
        self.title = title
        self.sfSymbolName = sfSymbolName
        self.row = row
        self.col = col
        self.rowSpan = rowSpan
        self.colSpan = colSpan
        self.isFunctionStyle = isFunctionStyle
        self.action = action
    }
}

public enum NumberPadCellAction: Equatable, Sendable {
    case close
    case openSymbols
    case insert(String)
    case delete
    case space
    case returnKey
}

public struct NumberPadCellSpec: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let sfSymbolName: String?
    public let row: Int
    public let col: Int
    public let rowSpan: Int
    public let colSpan: Int
    public let isFunctionStyle: Bool
    public let action: NumberPadCellAction

    public init(
        id: String,
        title: String? = nil,
        sfSymbolName: String? = nil,
        row: Int,
        col: Int,
        rowSpan: Int = 1,
        colSpan: Int = 1,
        isFunctionStyle: Bool = false,
        action: NumberPadCellAction
    ) {
        self.id = id
        self.title = title
        self.sfSymbolName = sfSymbolName
        self.row = row
        self.col = col
        self.rowSpan = rowSpan
        self.colSpan = colSpan
        self.isFunctionStyle = isFunctionStyle
        self.action = action
    }
}

public struct SymbolCategory: Equatable, Sendable {
    public let name: String
    public let symbols: [String]
}

public enum QwertySymbolPage: Equatable, Sendable {
    case numbers
    case more
}

public struct QwertySymbolPageSpec: Equatable, Sendable {
    public let row0: [String]
    public let row1: [String]
    public let toggleTitle: String
    public let row2: [String]

    public init(row0: [String], row1: [String], toggleTitle: String, row2: [String]) {
        self.row0 = row0
        self.row1 = row1
        self.toggleTitle = toggleTitle
        self.row2 = row2
    }
}

public enum LayoutDefinitions {
    public static let numberRow: [String] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

    public static let qwertyRows: [[QwertyKeySpec]] = [
        [
            QwertyKeySpec(letter: "q", flickPunctuation: "1", wubiHint: "金"),
            QwertyKeySpec(letter: "w", flickPunctuation: "2", wubiHint: "人"),
            QwertyKeySpec(letter: "e", flickPunctuation: "3", wubiHint: "月"),
            QwertyKeySpec(letter: "r", flickPunctuation: "4", wubiHint: "白"),
            QwertyKeySpec(letter: "t", flickPunctuation: "5", wubiHint: "禾"),
            QwertyKeySpec(letter: "y", flickPunctuation: "6", wubiHint: "言"),
            QwertyKeySpec(letter: "u", flickPunctuation: "7", wubiHint: "立"),
            QwertyKeySpec(letter: "i", flickPunctuation: "8", wubiHint: "水"),
            QwertyKeySpec(letter: "o", flickPunctuation: "9", wubiHint: "火"),
            QwertyKeySpec(letter: "p", flickPunctuation: "0", wubiHint: "之"),
        ],
        [
            QwertyKeySpec(letter: "a", flickPunctuation: "@", wubiHint: "工"),
            QwertyKeySpec(letter: "s", flickPunctuation: "#", wubiHint: "木"),
            QwertyKeySpec(letter: "d", flickPunctuation: "~", wubiHint: "大"),
            QwertyKeySpec(letter: "f", flickPunctuation: "（", wubiHint: "土"),
            QwertyKeySpec(letter: "g", flickPunctuation: "）", wubiHint: "王"),
            QwertyKeySpec(letter: "h", flickPunctuation: "：", wubiHint: "目"),
            QwertyKeySpec(letter: "j", flickPunctuation: "；", wubiHint: "日"),
            QwertyKeySpec(letter: "k", flickPunctuation: "“", wubiHint: "口"),
            QwertyKeySpec(letter: "l", flickPunctuation: "”", wubiHint: "田"),
        ],
        [
            QwertyKeySpec(letter: "z", flickPunctuation: "、", wubiHint: "键"),
            QwertyKeySpec(letter: "x", flickPunctuation: "，", wubiHint: "纟"),
            QwertyKeySpec(letter: "c", flickPunctuation: "。", wubiHint: "又"),
            QwertyKeySpec(letter: "v", flickPunctuation: "？", wubiHint: "女"),
            QwertyKeySpec(letter: "b", flickPunctuation: "！", wubiHint: "子"),
            QwertyKeySpec(letter: "n", flickPunctuation: "《", wubiHint: "已"),
            QwertyKeySpec(letter: "m", flickPunctuation: "》", wubiHint: "山"),
        ]
    ]

    /// Exact iOS 26 5-column x 4-row customized T9 layout:
    /// - Col 0: 123 / #@¥ / ABC / smile icon
    /// - Col 1-3: ,。?! (multi-tap), ABC..WXYZ, bottom row Space + 中/英 (aligned with QWERTY 中/英)
    /// - Col 4: Delete / 分词 / double-height Return (rowSpan 2)
    public static let t9Cells: [T9CellSpec] = [
        // Row 0
        T9CellSpec(id: "t9.123", title: "123", row: 0, col: 0, isFunctionStyle: true, action: .openNumbers),
        T9CellSpec(id: "t9.punc", title: ",。?!", row: 0, col: 1, action: .multiTapPunctuation),
        T9CellSpec(id: "t9.2", title: "ABC", row: 0, col: 2, action: .digit("2", label: "ABC")),
        T9CellSpec(id: "t9.3", title: "DEF", row: 0, col: 3, action: .digit("3", label: "DEF")),
        T9CellSpec(id: "t9.del", sfSymbolName: "delete.left", row: 0, col: 4, isFunctionStyle: true, action: .delete),

        // Row 1
        T9CellSpec(id: "t9.sym", title: "#@¥", row: 1, col: 0, isFunctionStyle: true, action: .openSymbols),
        T9CellSpec(id: "t9.4", title: "GHI", row: 1, col: 1, action: .digit("4", label: "GHI")),
        T9CellSpec(id: "t9.5", title: "JKL", row: 1, col: 2, action: .digit("5", label: "JKL")),
        T9CellSpec(id: "t9.6", title: "MNO", row: 1, col: 3, action: .digit("6", label: "MNO")),
        T9CellSpec(id: "t9.seg", title: "分词", row: 1, col: 4, isFunctionStyle: true, action: .segment),

        // Row 2
        T9CellSpec(id: "t9.abc", title: "ABC", row: 2, col: 0, isFunctionStyle: true, action: .switchToEnglish),
        T9CellSpec(id: "t9.7", title: "PQRS", row: 2, col: 1, action: .digit("7", label: "PQRS")),
        T9CellSpec(id: "t9.8", title: "TUV", row: 2, col: 2, action: .digit("8", label: "TUV")),
        T9CellSpec(id: "t9.9", title: "WXYZ", row: 2, col: 3, action: .digit("9", label: "WXYZ")),
        T9CellSpec(id: "t9.ret", sfSymbolName: "return", row: 2, col: 4, rowSpan: 2, isFunctionStyle: true, action: .returnKey),

        // Row 3 (Space shortened with 中/英 on its right, aligned with QWERTY's 中/英)
        T9CellSpec(id: "t9.emoji", sfSymbolName: "face.smiling", row: 3, col: 0, isFunctionStyle: true, action: .openEmoji),
        T9CellSpec(id: "t9.space", title: "空格", row: 3, col: 1, colSpan: 2, action: .space),
        T9CellSpec(id: "t9.lang", title: "中/英", row: 3, col: 3, isFunctionStyle: true, action: .switchToEnglish),
    ]

    /// Unified 5-column x 4-row Number Pad aligned with T9:
    /// - Col 0: 返回 (top-left, aligns with T9 `123`) / + / - / /
    /// - Col 1-3: 1..9 in standard 3x3 grid, bottom row `#@¥` (col 1) + `0` (col 2) + `.` (col 3)
    /// - Col 4: Delete / 空格 / double-height Return (rowSpan 2) — identical right rail structure to T9
    public static let numberPadCells: [NumberPadCellSpec] = [
        // Row 0
        NumberPadCellSpec(id: "num.back", title: "返回", row: 0, col: 0, isFunctionStyle: true, action: .close),
        NumberPadCellSpec(id: "num.1", title: "1", row: 0, col: 1, action: .insert("1")),
        NumberPadCellSpec(id: "num.2", title: "2", row: 0, col: 2, action: .insert("2")),
        NumberPadCellSpec(id: "num.3", title: "3", row: 0, col: 3, action: .insert("3")),
        NumberPadCellSpec(id: "num.del", sfSymbolName: "delete.left", row: 0, col: 4, isFunctionStyle: true, action: .delete),

        // Row 1
        NumberPadCellSpec(id: "num.plus", title: "+", row: 1, col: 0, isFunctionStyle: true, action: .insert("+")),
        NumberPadCellSpec(id: "num.4", title: "4", row: 1, col: 1, action: .insert("4")),
        NumberPadCellSpec(id: "num.5", title: "5", row: 1, col: 2, action: .insert("5")),
        NumberPadCellSpec(id: "num.6", title: "6", row: 1, col: 3, action: .insert("6")),
        NumberPadCellSpec(id: "num.space", title: "空格", row: 1, col: 4, isFunctionStyle: true, action: .space),

        // Row 2
        NumberPadCellSpec(id: "num.minus", title: "-", row: 2, col: 0, isFunctionStyle: true, action: .insert("-")),
        NumberPadCellSpec(id: "num.7", title: "7", row: 2, col: 1, action: .insert("7")),
        NumberPadCellSpec(id: "num.8", title: "8", row: 2, col: 2, action: .insert("8")),
        NumberPadCellSpec(id: "num.9", title: "9", row: 2, col: 3, action: .insert("9")),
        NumberPadCellSpec(id: "num.ret", sfSymbolName: "return", row: 2, col: 4, rowSpan: 2, isFunctionStyle: true, action: .returnKey),

        // Row 3
        NumberPadCellSpec(id: "num.slash", title: "/", row: 3, col: 0, isFunctionStyle: true, action: .insert("/")),
        NumberPadCellSpec(id: "num.sym", title: "#@¥", row: 3, col: 1, isFunctionStyle: true, action: .openSymbols),
        NumberPadCellSpec(id: "num.0", title: "0", row: 3, col: 2, colSpan: 1, action: .insert("0")),
        NumberPadCellSpec(id: "num.dot", title: ".", row: 3, col: 3, colSpan: 1, action: .insert(".")),
    ]

    public static let emojiCategories: [SymbolCategory] = [
        SymbolCategory(name: "笑脸", symbols: [
            "😀", "😂", "🤣", "😊", "🥰", "😍", "😘", "🥳",
            "😅", "😉", "😎", "🤩", "😋", "😜", "🤭", "🤗",
            "🙂", "🙃", "😏", "🤔", "🫡", "🤫", "😴", "🥱",
            "🥹", "🥺", "😭", "😢", "😳", "😱", "😤", "😡",
            "😬", "😮‍💨", "🙄", "😑", "🤯", "🫠", "🤒", "😷",
        ]),
        SymbolCategory(name: "手势", symbols: [
            "👍", "👎", "👏", "🙏", "🤝", "👌", "✌️", "🫶",
            "👋", "🤞", "💪", "🙌", "✊", "👊", "🤟", "🤙",
            "👈", "👉", "👆", "👇", "☝️", "✋", "👐", "🫰",
        ]),
        SymbolCategory(name: "爱心", symbols: [
            "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
            "🩷", "🩵", "🤎", "🩶", "💕", "💞", "💓", "💗",
            "💖", "💘", "💝", "💔", "❤️‍🔥", "❤️‍🩹", "❣️", "💌",
        ]),
        SymbolCategory(name: "日常", symbols: [
            "🎉", "🎂", "🎁", "🎈", "🌹", "💐", "✨", "🔥",
            "☀️", "🌙", "⭐️", "🌈", "☔️", "❄️", "🌸", "🍀",
            "🐶", "🐱", "🐰", "🐼", "🍎", "🍉", "☕️", "🍻",
            "💯", "✅", "❌", "❓", "💤", "🎵", "🏆", "🧧",
        ]),
    ]

    public static let symbolCategories: [SymbolCategory] = [
        SymbolCategory(name: "常用", symbols: [
            "，", "。", "？", "！",
            "、", "：", "；", "“",
            "”", "（", "）", "《",
            "》", "……", "——", "·",
            "「", "」", "【", "】",
            "‘", "’", "『", "』",
            "〈", "〉", "〔", "〕",
            "/", "\\", "～", "￥",
            "@", "#", "%", "&",
            "*", "-", "_", "+",
            "=", "|", "／", "＼",
            "$", "€", "£", "¥",
        ]),
        SymbolCategory(name: "英文", symbols: [
            ",", ".", "?", "!",
            ":", ";", "\"", "'",
            "(", ")", "[", "]",
            "{", "}", "<", ">",
            "/", "\\", "-", "_",
            "@", "#", "$", "%",
            "&", "*", "+", "=",
            "~", "`", "^", "|",
            "€", "£", "¥", "¢",
            "§", "°", "©", "®",
        ]),
        SymbolCategory(name: "数学", symbols: [
            "+", "-", "×", "÷",
            "=", "≠", "≈", "≡",
            "<", ">", "≤", "≥",
            "±", "/", "\\", "%",
            "‰", "^", "√", "∞",
            "°", "℃", "℉", "π",
            "⁰", "¹", "²", "³",
            "½", "⅓", "¼", "¾",
            "∈", "∉", "⊂", "⊃",
            "∪", "∩", "∀", "∃",
            "∑", "∏", "∫", "∂",
            "∆", "∇", "∝", "∼",
            "∴", "∵", "∠", "⊥",
            "∥", "≅", "α", "β",
            "γ", "θ", "λ", "μ",
            "σ", "ω", "Ω", "φ",
        ]),
        SymbolCategory(name: "序号", symbols: [
            "①", "②", "③", "④",
            "⑤", "⑥", "⑦", "⑧",
            "⑨", "⑩", "⑪", "⑫",
            "Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ",
            "Ⅴ", "Ⅵ", "Ⅶ", "Ⅷ",
            "Ⅸ", "Ⅹ", "⑴", "⑵",
            "⑶", "⑷", "⑸", "⑹",
            "★", "☆", "✓", "✕",
            "✔", "✘", "☑", "☐",
            "→", "←", "↑", "↓",
            "↗", "↘", "↙", "↖",
            "↔", "↕", "•", "※",
            "●", "○", "◆", "◇",
            "■", "□", "▲", "△",
            "▼", "▽", "♥", "♡",
            "♪", "♫", "™", "№",
        ]),
    ]

    public static let qwertySymbolSentenceBreakSet: Set<String> = [
        "，", "。", "？", "！",
        ",", ".", "?", "!"
    ]

    public static func shouldAutoReturnFromQwertySymbolPanel(afterInserting text: String) -> Bool {
        qwertySymbolSentenceBreakSet.contains(text)
    }

    public static func qwertySymbolPageSpec(page: QwertySymbolPage, isEnglish: Bool) -> QwertySymbolPageSpec {
        if isEnglish {
            switch page {
            case .numbers:
                return QwertySymbolPageSpec(
                    row0: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                    row1: ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
                    toggleTitle: "#+=",
                    row2: [".", ",", "?", "!", "'"]
                )
            case .more:
                return QwertySymbolPageSpec(
                    row0: ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                    row1: ["_", "—", "\\", "|", "~", "<", ">", "€", "£", "¥"],
                    toggleTitle: "123",
                    row2: ["...", ",", "^_^", "?", "!", "'"]
                )
            }
        }
        switch page {
        case .numbers:
            return QwertySymbolPageSpec(
                row0: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                row1: ["-", "/", "：", "；", "（", "）", "￥", "@", "“", "”"],
                toggleTitle: "#+=",
                row2: ["。", "，", "、", "？", "！", "'"]
            )
        case .more:
            return QwertySymbolPageSpec(
                row0: ["【", "】", "{", "}", "#", "%", "^", "*", "+", "="],
                row1: ["_", "—", "\\", "|", "~", "«", "»", "$", "&", "·"],
                toggleTitle: "123",
                row2: ["…", "，", "^_^", "？", "！", "'"]
            )
        }
    }
}
