import Foundation

/// Zero-copy mmap binary-search table for pure 86 Wubi (`Wubi86.txt`, ~1.29 MB).
/// Supports exact 1–4 letter code lookup, prefix completions, and 4th-key unique auto-commit.
internal final class Wubi86Table: @unchecked Sendable {
    private static let box = Wubi86Table()
    private let lock = NSLock()
    private var cachedData: Data?
    private let reverseIndexCondition = NSCondition()
    private var cachedReverseIndex: [String: String]?
    private var reverseIndexBuilding = false

    static var shared: Wubi86Table { box }

    static func prepare() {
        _ = box.loadData()
    }

    static func releaseMemory() {
        box.lock.lock()
        box.cachedData = nil
        box.lock.unlock()
        box.reverseIndexCondition.lock()
        box.cachedReverseIndex = nil
        box.reverseIndexCondition.unlock()
    }

    private func loadData() -> Data? {
        lock.lock()
        if let d = cachedData {
            lock.unlock()
            return d
        }
        lock.unlock()

        guard let url = Bundle.logicResources.url(forResource: "Wubi86", withExtension: "txt"),
              let d = try? Data(contentsOf: url, options: .alwaysMapped) else {
            return nil
        }
        lock.lock()
        if cachedData == nil {
            cachedData = d
        }
        let result = cachedData
        lock.unlock()
        return result
    }

    struct Entry {
        let text: String
        let code: String
        let isExact: Bool
    }

    /// Looks up exact matches for `code` (1..4 lowercase `a`–`y`), followed by prefix completions
    /// when `includeCompletions` is true and `code.count < 4`.
    func lookup(code: String, includeCompletions: Bool = true, limit: Int = 60) -> [Entry] {
        guard !code.isEmpty, code.count <= 4,
              let data = loadData(), !data.isEmpty else { return [] }
        let targetBytes = Array(code.utf8)
        let targetLen = targetBytes.count

        return data.withUnsafeBytes { raw -> [Entry] in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let total = raw.count

            // Find the start of the line containing byte offset `pos`.
            func lineStart(at pos: Int) -> Int {
                var p = pos
                while p > 0 && base[p - 1] != 0x0A { p -= 1 }
                return p
            }

            // Find the byte offset of '\n' (or total) at the end of line starting at `start`.
            func lineEnd(from start: Int) -> Int {
                var p = start
                while p < total && base[p] != 0x0A { p += 1 }
                return p
            }

            // Compare the code prefix (before '\t') of line starting at `start` against `targetBytes`.
            // Returns <0 if lineCode < target, 0 if equal, >0 if lineCode > target.
            func compareLineCode(at start: Int) -> Int {
                var i = 0
                var p = start
                while p < total && base[p] != 0x09 && base[p] != 0x0A && i < targetLen {
                    let a = base[p]
                    let b = targetBytes[i]
                    if a != b { return a < b ? -1 : 1 }
                    p += 1
                    i += 1
                }
                let atCodeEnd = (p >= total || base[p] == 0x09 || base[p] == 0x0A)
                if i == targetLen && atCodeEnd { return 0 }
                if atCodeEnd { return -1 } // lineCode is shorter than target
                return 1 // lineCode is longer than target (prefix match)
            }

            // Binary search for the first line with code >= targetBytes.
            var low = 0
            var high = total
            while low < high {
                let mid = (low + high) / 2
                let ls = lineStart(at: mid)
                let cmp = compareLineCode(at: ls)
                if cmp < 0 {
                    let le = lineEnd(from: ls)
                    low = min(total, le + 1)
                } else {
                    high = ls
                }
            }

            var results: [Entry] = []
            results.reserveCapacity(min(limit, 32))
            var seen = Set<String>()
            var pos = low

            while pos < total && results.count < limit {
                let end = lineEnd(from: pos)
                // Find '\t'
                var tab = pos
                while tab < end && base[tab] != 0x09 { tab += 1 }
                guard tab < end else {
                    pos = end + 1
                    continue
                }
                let codeLen = tab - pos
                // Check prefix match
                if codeLen < targetLen { break }
                var matchesPrefix = true
                for i in 0..<targetLen {
                    if base[pos + i] != targetBytes[i] {
                        matchesPrefix = false
                        break
                    }
                }
                if !matchesPrefix { break }

                let isExact = (codeLen == targetLen)
                if !isExact && !includeCompletions { break }

                let lineCode = String(bytes: UnsafeBufferPointer(start: base + pos, count: codeLen), encoding: .utf8) ?? code
                let wordsSlice = UnsafeBufferPointer(start: base + tab + 1, count: end - (tab + 1))
                if let wordsStr = String(bytes: wordsSlice, encoding: .utf8) {
                    for wordSub in wordsStr.split(separator: " ") {
                        let w = String(wordSub)
                        if seen.insert(w).inserted {
                            results.append(Entry(text: w, code: lineCode, isExact: isExact))
                            if results.count >= limit { break }
                        }
                    }
                }
                pos = end + 1
            }

            return results
        }
    }

    /// Asynchronously pre-warms the reverse `word -> wubi86 code` index off the main thread.
    func prepareReverseIndexAsync(qos: DispatchQoS.QoSClass = .utility) {
        #if os(macOS)
        reverseIndexCondition.lock()
        if cachedReverseIndex != nil || reverseIndexBuilding {
            reverseIndexCondition.unlock()
            return
        }
        reverseIndexBuilding = true
        reverseIndexCondition.unlock()

        DispatchQueue.global(qos: qos).async { [self] in
            let built = self.buildReverseIndex()
            self.reverseIndexCondition.lock()
            if self.cachedReverseIndex == nil {
                self.cachedReverseIndex = built
            }
            self.reverseIndexBuilding = false
            self.reverseIndexCondition.broadcast()
            self.reverseIndexCondition.unlock()
        }
        #endif
    }

    /// Lazily builds and queries the reverse `word -> wubi86 code` index (for `z`-key pinyin lookup).
    /// Prefers the full 4-letter code for multi-character words (e.g. `你好` -> `wqvb`) and the
    /// longest canonical code for single characters if multiple codes exist, matching Rime reverse lookup.
    func reverseCode(for word: String) -> String? {
        #if os(macOS)
        guard !word.isEmpty else { return nil }
        reverseIndexCondition.lock()
        while cachedReverseIndex == nil && reverseIndexBuilding {
            reverseIndexCondition.wait()
        }
        if let index = cachedReverseIndex {
            let result = index[word]
            reverseIndexCondition.unlock()
            return result
        }
        reverseIndexBuilding = true
        reverseIndexCondition.unlock()

        let built = buildReverseIndex()

        reverseIndexCondition.lock()
        if cachedReverseIndex == nil {
            cachedReverseIndex = built
        }
        reverseIndexBuilding = false
        reverseIndexCondition.broadcast()
        let result = cachedReverseIndex?[word]
        reverseIndexCondition.unlock()
        return result
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private func buildReverseIndex() -> [String: String] {
        guard let data = loadData(), !data.isEmpty else { return [:] }
        var built: [String: String] = [:]
        built.reserveCapacity(140_000)

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let total = raw.count
            var pos = 0
            while pos < total {
                var end = pos
                while end < total && base[end] != 0x0A { end += 1 }
                var tab = pos
                while tab < end && base[tab] != 0x09 { tab += 1 }
                if tab < end, tab > pos {
                    let lineCode = String(
                        decoding: UnsafeBufferPointer(start: base + pos, count: tab - pos),
                        as: UTF8.self
                    )
                    var wStart = tab + 1
                    while wStart < end {
                        while wStart < end && base[wStart] == 0x20 { wStart += 1 }
                        if wStart >= end { break }
                        var wEnd = wStart
                        while wEnd < end && base[wEnd] != 0x20 { wEnd += 1 }
                        let word = String(
                            decoding: UnsafeBufferPointer(start: base + wStart, count: wEnd - wStart),
                            as: UTF8.self
                        )
                        if let existing = built[word] {
                            built[word] = Self.insertCodeSorted(lineCode, into: existing)
                        } else {
                            built[word] = lineCode
                        }
                        wStart = wEnd + 1
                    }
                }
                pos = end + 1
            }
        }
        return built
    }

    private static func insertCodeSorted(_ code: String, into existing: String) -> String {
        var parts = existing.split(separator: " ")
        if parts.contains(where: { $0 == code }) {
            return existing
        }
        let newLen = code.utf8.count
        var insertAt = parts.count
        for i in parts.indices {
            let p = parts[i]
            let pLen = p.utf8.count
            if newLen < pLen || (newLen == pLen && code < p) {
                insertAt = i
                break
            }
        }
        parts.insert(Substring(code), at: insertAt)
        return parts.joined(separator: " ")
    }
    #endif
}
