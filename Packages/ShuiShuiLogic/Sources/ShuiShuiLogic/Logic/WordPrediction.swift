import Foundation

public enum CandidateMode: String, Sendable {
    case local, onDevice, online
}

public enum PredictionMode: String, Sendable {
    case off, local, onDevice, online
}

public enum WordPrediction {
    // Binary search newline-delimited UTF-8, avoiding a 52k-entry dictionary in the extension.
    private static let table: Data? = {
        guard let url = Bundle.logicResources.url(forResource: "Predictions", withExtension: "txt") else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }()

    public static func prepare() {
        _ = table
    }

    private static let questionSuffixes: [String] = [
        "怎么了", "怎么样", "为什么", "啥时候", "什么时候", "多少钱", "在哪儿", "在哪里",
        "是不是", "好不好", "行不行", "对不对", "能不能", "会不会", "有没有", "可以吗",
        "真的吗", "真的假的", "怎么说", "啥意思", "什么意思", "干嘛呢", "干什么", "去哪儿",
        "几点了", "吃了吗", "睡了吗", "在吗", "忙吗", "好吗", "行吗", "对吗", "是吗",
        "吗", "呢", "么",
    ]

    private static let exclamationSuffixes: [String] = [
        "太棒了", "太好了", "真不错", "太强了", "太赞了", "厉害了", "绝了", "救命",
        "天哪", "卧槽", "加油", "恭喜", "谢谢", "感谢", "哈哈", "哈哈哈",
        "生日快乐", "新年快乐", "周末愉快", "早安", "晚安", "冲啊", "好的呀",
    ]

    private static let commaSuffixes: [String] = [
        "但是", "不过", "然而", "所以", "因为", "如果", "虽然", "既然", "即使",
        "然后", "另外", "此外", "其实", "总之", "顺便", "话说", "而且", "并且",
        "首先", "其次", "最后", "当然", "不过呢",
    ]

    /// Suggests high-confidence Chinese punctuation (`？`, `！`, `，`) based on the committed
    /// context tail (e.g. "怎么了" → `？`, "太棒了" → `！`, "但是" → `，`).
    public static func punctuation(after context: String) -> [String] {
        guard !context.isEmpty,
              context.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
            return []
        }
        var results: [String] = []
        if questionSuffixes.contains(where: { context.hasSuffix($0) }) {
            results.append("？")
        }
        if exclamationSuffixes.contains(where: { context.hasSuffix($0) }) {
            results.append("！")
        }
        if commaSuffixes.contains(where: { context.hasSuffix($0) }) {
            results.append("，")
        }
        return results
    }

    public static func local(after word: String, limit: Int = 8) -> [String] {
        guard let table, limit > 0, !word.isEmpty,
              word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return [] }
        let tail = word.suffix(4)
        let minLength = min(2, tail.count)
        var results: [String] = []
        var seen = Set<String>()
        for count in stride(from: tail.count, through: minLength, by: -1) {
            let key = Array(tail.suffix(count).utf8)
            for item in lookup(key, in: table) where seen.insert(item).inserted {
                results.append(item)
                if results.count >= limit { return results }
            }
        }
        return results
    }

    private static func lookup(_ key: [UInt8], in table: Data) -> [String] {
        var low = 0, high = table.count
        while low < high {
            var start = (low + high) / 2
            while start > low && table[start - 1] != 10 { start -= 1 }
            guard let end = table[start...].firstIndex(of: 10),
                  let tab = table[start..<end].firstIndex(of: 9) else { return [] }
            let prefix = table[start..<tab]
            if prefix.elementsEqual(key) {
                return table[(tab + 1)..<end].split(separator: 9).map { String(decoding: $0, as: UTF8.self) }
            }
            if prefix.lexicographicallyPrecedes(key) { low = end + 1 }
            else { high = start }
        }
        return []
    }
}
