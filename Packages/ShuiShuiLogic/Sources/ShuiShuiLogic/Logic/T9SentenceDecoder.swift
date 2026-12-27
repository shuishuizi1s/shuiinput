import Foundation

/// Full-key T9 decoding. The native candidate remains selectable at its Rime
/// index. A synthesized sentence has no corresponding entry in Rime's menu.
public extension Candidate {
    fileprivate static let sentenceIndex = -9000
    var isT9Sentence: Bool { (Self.sentenceIndex - 1 ... Self.sentenceIndex).contains(index) }
}

public extension T9PinyinSession {
    static func prepareSentenceDecoder() {
        _ = T9SentenceDecoder.shared
    }

    func rankedCandidates(_ candidates: [Candidate]) -> [Candidate] {
        guard let first = candidates.first, let hint = first.comment,
              (3...24).contains(first.text.count), unlockedInput.last != "'",
              lockedSegments.count <= 24, unlockedInput.utf8.count <= 64,
              matchingReading(hint, for: unlockedInput.split(separator: "'")) != nil,
              let model = T9SentenceDecoder.shared else { return candidates }
        return model.rank(candidates, locks: lockedSegments, digits: unlockedInput)
    }
}

private struct T9SentenceDecoder {
    static let shared: Self? = {
        guard let url = Bundle.logicResources.url(forResource: "Mandarin", withExtension: "t9"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return Self(data)
    }()

    struct Letter {
        let id: Int
        let char: Character
        let pinyin: String
        let prior: Int
    }

    private let data: Data
    private let phraseCount: Int
    private let offsets: [Int]
    private let records: Int
    private var byChar = [Character: Letter]()
    private var byDigits = [String: [Letter]]()
    private var byPinyin = [String: [Letter]]()

    // Scripts/build_t9.py writes little-endian records for iOS and macOS.
    private init?(_ data: Data) {
        guard data.count >= 16, data.prefix(4).elementsEqual("T9C1".utf8) else { return nil }
        let header = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self).prefix(4)) }
        phraseCount = Int(header[1])
        let start = 16 + 8 * phraseCount
        let end = start + 4097 * 4
        let alphabet = end + Int(header[2]) * 4
        guard alphabet + Int(header[3]) == data.count else { return nil }
        let bounds = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: UInt32.self)[(start / 4)..<(end / 4)].map(Int.init)
        }
        guard bounds.last == Int(header[2]), bounds == bounds.sorted() else { return nil }
        self.data = data
        offsets = bounds
        records = end / 4

        for line in String(decoding: data[alphabet...], as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 4, let id = Int(fields[0]), (3..<4096).contains(id),
                  let char = fields[1].first, let prior = Int(fields[3]) else { return nil }
            let pinyin = String(fields[2])
            let letter = Letter(id: id, char: char, pinyin: pinyin, prior: prior)
            if prior > (byChar[char]?.prior ?? Int.min) { byChar[char] = letter }
            byDigits[T9PinyinSession.digits(for: pinyin), default: []].append(letter)
            byPinyin[pinyin, default: []].append(letter)
        }
        for key in byDigits.keys {
            byDigits[key]?.sort { $0.prior > $1.prior }
        }
        for key in byPinyin.keys {
            byPinyin[key]?.sort { $0.prior > $1.prior }
        }
    }

    private func knownPhrase(_ letters: ArraySlice<Letter>) -> Bool {
        guard letters.count <= 5 else { return false }
        let key = letters.reduce(UInt64(0)) { ($0 << 12) | UInt64($1.id) }
        return data.withUnsafeBytes { bytes in
            let words = bytes.bindMemory(to: UInt64.self)
            var low = 2, high = 2 + phraseCount
            while low < high {
                let mid = (low + high) / 2
                if words[mid] < key { low = mid + 1 } else { high = mid }
            }
            return low < 2 + phraseCount && words[low] == key
        }
    }

    // An edge consumes a complete syllable. No edge crosses a manual split.
    private struct Edge {
        let end: Int
        let choices: [Letter]
    }

    private func edges(locks: [T9LockedSegment], digits: String) -> [[Edge]] {
        var graph = [[Edge]]()
        for lock in locks {
            guard let choices = byPinyin[lock.pinyin] else { return [] }
            graph.append([Edge(end: graph.count + 1, choices: choices)])
        }
        for chunk in digits.split(separator: "'") {
            for i in chunk.indices {
                var edges = [Edge]()
                let tail = chunk[i...]
                for length in 1...min(6, tail.count) {
                    if let choices = byDigits[String(tail.prefix(length))] {
                        edges.append(Edge(end: graph.count + length, choices: choices))
                    }
                }
                graph.append(edges)
            }
        }
        // Avoid scoring paths whose remaining keys cannot form full syllables.
        for i in graph.indices.reversed() {
            graph[i] = graph[i].filter { $0.end == graph.count || !graph[$0.end].isEmpty }
        }
        return graph
    }

    // All scores use eighths of a log unit. A bucket contains (older character,
    // next character, signed adjustment) sorted by the first two fields.
    private func transition(_ table: UnsafeBufferPointer<UInt32>, _ older: Int, _ prev: Int, _ next: Int) -> Int {
        let key = UInt32(older << 12 | next)
        var low = records + offsets[prev]
        let end = records + offsets[prev + 1]
        var high = end
        while low < high {
            let mid = (low + high) / 2
            if table[mid] >> 8 < key { low = mid + 1 } else { high = mid }
        }
        if low < end && table[low] >> 8 == key {
            return Int(Int8(truncatingIfNeeded: table[low]))
        }
        return older != 0 ? 0 : (next == 2 ? -26 : -7)
    }

    private struct Path {
        var score = 0
        var older = 0
        var last = 1 // start of sentence
        var letters = [Letter]()
    }

    private func decode(_ graph: [[Edge]], native: [Letter], table: UnsafeBufferPointer<UInt32>) -> ([Path], Int) {
        func gain(_ path: Path, _ next: Int) -> Int {
            let pair = transition(table, 0, path.last, next)
            return path.older == 0 ? pair : pair + transition(table, path.older, path.last, next)
        }
        func append(_ path: Path, _ letter: Letter, _ score: Int) -> Path {
            Path(score: score, older: path.last, last: letter.id, letters: path.letters + [letter])
        }
        // Compare the native reading even if it is outside the bounded search.
        var original = Path()
        for letter in native {
            original = append(original, letter, original.score + letter.prior + 8 + gain(original, letter.id))
        }
        let baseline = original.score + gain(original, 2)
        var beams = Array(repeating: [Path](), count: graph.count + 1)
        beams[0] = [Path()]
        let width = 24
        // Bound main-thread work for pathological runs of ambiguous digits.
        var budget = 48_000
        for i in graph.indices where !beams[i].isEmpty {
            for edge in graph[i] {
                budget -= min(44, edge.choices.count) * beams[i].count
                guard budget >= 0 else { return ([], baseline) }
                var paths = beams[edge.end]
                for letter in edge.choices.prefix(44) {
                    for path in beams[i] {
                        let matches = path.letters.count < native.count && native[path.letters.count].id == letter.id
                        let score = path.score + letter.prior + 8 + gain(path, letter.id) - (matches ? 0 : 3)
                        if paths.count == width && score <= paths[width - 1].score { continue }
                        let position = paths.firstIndex { $0.score < score } ?? paths.count
                        paths.insert(append(path, letter, score), at: position)
                        if paths.count > width { paths.removeLast() }
                    }
                }
                beams[edge.end] = paths
            }
            beams[i].removeAll()
        }
        let final = beams[graph.count].map { path -> Path in
            var result = path
            result.score += gain(path, 2)
            return result
        }
        return (final.sorted { $0.score > $1.score }, baseline)
    }

    func rank(_ candidates: [Candidate], locks: [T9LockedSegment], digits: String) -> [Candidate] {
        let first = candidates[0]
        let native = first.text.compactMap { byChar[$0] }
        guard native.count == first.text.count, !knownPhrase(native[...]) else { return candidates }
        let graph = edges(locks: locks, digits: digits)
        guard !graph.isEmpty, !graph[0].isEmpty else { return candidates }
        let (final, baseline) = data.withUnsafeBytes { decode(graph, native: native, table: $0.bindMemory(to: UInt32.self)) }
        guard let best = final.first else { return candidates }
        var ranked = candidates
        var added = 0
        for path in final {
            guard added < 2, path.score >= max(best.score, baseline) - 16 else { break }
            guard (3...24).contains(path.letters.count) else { continue }
            let text = String(path.letters.map(\.char))
            guard !ranked.contains(where: { $0.text == text }) else { continue }
            let reading = path.letters.map(\.pinyin).joined(separator: " ")
            // Keep close calls and established multi-character phrases in Rime's order.
            let margin = breaksPhrase(native, replacement: text) ? 32 : 8
            let promote = added == 0 && path.score >= baseline + margin
            ranked.insert(Candidate(index: Candidate.sentenceIndex - added, text: text, comment: reading),
                          at: promote ? 0 : min(1 + added, ranked.count))
            added += 1
        }
        return ranked
    }

    private func breaksPhrase(_ native: [Letter], replacement: String) -> Bool {
        for length in 3...min(5, native.count) {
            for start in 0...(native.count - length) {
                let slice = native[start..<(start + length)]
                if knownPhrase(slice), !replacement.contains(String(slice.map(\.char))) { return true }
            }
        }
        return false
    }
}
