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
