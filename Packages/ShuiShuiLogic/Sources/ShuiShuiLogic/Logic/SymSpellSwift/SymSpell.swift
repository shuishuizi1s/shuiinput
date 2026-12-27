// Adapted from gdetari/SymSpellSwift (MIT, Copyright 2024 Gabor Detari).
// Keep SymSpell's prefix deletes, candidate pruning and exact Damerau distance.
// The extension uses a read-only index instead of building hash tables at startup.
import Foundation

struct SymSpell {
    static let english: SymSpell? = {
        guard let url = Bundle.logicResources.url(forResource: "English", withExtension: "symspell"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return SymSpell(data)
    }()

    private let data: Data
    private let words: Int
    private let postings: Range<Int>
    private let pairs: Range<Int>
    private let strings: Int

    // Format shared with Scripts/build_symspell.py. All offsets are in bytes.
    private init?(_ data: Data) {
        guard data.count >= 16, data.prefix(4).elementsEqual("SSE1".utf8) else { return nil }
        func count(_ offset: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        self.data = data
        words = count(4)
        let start = 16 + words * 16
        let middle = start + count(8) * 8
        strings = middle + count(12) * 8
        guard strings < data.count, words < 1 << 17 else { return nil }
        postings = start..<middle
        pairs = middle..<strings
    }

    private func record(_ offset: Int) -> UInt64 {
        data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }

    private func term(_ id: Int) -> String {
        let location = record(16 + 16 * id)
        let start = strings + Int(location & 0xffff_ffff)
        let end = start + Int(location >> 32)
        return String(decoding: data[start..<end], as: UTF8.self)
    }

    private func wordID(_ word: String) -> Int? {
        var low = 0, high = words
        while low < high {
            let mid = (low + high) / 2
            let text = term(mid)
            if text == word { return mid }
            if text < word { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    private func lowerBound(_ key: UInt64, in range: Range<Int>) -> Int {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let mid = low + ((high - low) / 16) * 8
            if record(mid) < key { low = mid + 8 } else { high = mid }
        }
        return low
    }

    func frequency(after previous: String, of word: String) -> Int {
        guard !previous.isEmpty, let first = wordID(previous), let second = wordID(word) else { return 0 }
        let key = UInt64(first) << 47 | UInt64(second) << 30
        let pos = lowerBound(key, in: pairs)
        guard pos < pairs.upperBound, record(pos) >> 30 == key >> 30 else { return 0 }
        return Int(record(pos) - key)
    }

    func lookup(_ input: String, maxEditDistance: Int) -> [SuggestItem] {
        guard (3...24).contains(input.utf8.count), input.utf8.allSatisfy({ (97...122).contains($0) }) else { return [] }
        if let id = wordID(input) {
            return [SuggestItem(term: input, distance: 0, count: Int(record(24 + id * 16)))]
        }

        let characters = Array(input)
        let prefix = Array(input.utf8.prefix(7))
        var candidates = [prefix]
        var consideredDeletes: Set<[UInt8]> = [prefix]
        var consideredWords = Set<Int>()
        var comparer = LinearSpaceDamerauLevenshtein()
        var suggestions = [SuggestItem]()
        var bestDistance = min(2, maxEditDistance)
        var cursor = 0
        while cursor < candidates.count {
            let candidate = candidates[cursor]
            cursor += 1
            let deleteDistance = prefix.count - candidate.count
            if deleteDistance > bestDistance { break }
            let key = candidate.reduce(UInt64(0)) { ($0 << 5) | UInt64($1 - 96) }
            var pos = lowerBound(key << 17, in: postings)
            while pos < postings.upperBound {
                let entry = record(pos)
                guard entry >> 17 == key else { break }
                pos += 8
                let id = Int(entry & 0x1ffff)
                guard consideredWords.insert(id).inserted else { continue }
                let length = Int(record(16 + id * 16) >> 32)
                guard abs(length - characters.count) <= bestDistance else { continue }
                let word = term(id)
                let distance = comparer.compare(characters, Array(word))
                guard distance <= bestDistance else { continue }
                if distance < bestDistance { suggestions.removeAll(); bestDistance = distance }
                suggestions.append(SuggestItem(term: word, distance: distance, count: Int(record(24 + id * 16))))
            }
            if deleteDistance < bestDistance {
                for i in candidate.indices {
                    var deleted = candidate
                    deleted.remove(at: i)
                    if consideredDeletes.insert(deleted).inserted { candidates.append(deleted) }
                }
            }
        }
        return suggestions.sorted()
    }
}
