import Foundation

/// Lightweight local bigram frequency store shared across the keyboard extension and host app.
/// Learns the user's frequent Chinese word pairings so post-selection predictions appear in 0 ms.
public final class PersonalPredictionStore {
    private enum Key {
        static let transitions = "ss.local.personalPredictions.v1"
    }

    fileprivate struct NextEntry: Codable, Equatable, Sendable {
        let word: String
        var count: Int
        var lastSeq: Int
    }

    private struct StoredData: Codable {
        var seq: Int
        var contexts: [String: [NextEntry]]
    }

    /// Lightweight immutable snapshot for one decode pass (reads UserDefaults at most once,
    /// then serves pure in-memory lookups off the main thread with zero CFPreferences IPC).
    public struct DecodeSnapshot: Sendable {
        public let version: Int
        fileprivate let contexts: [String: [NextEntry]]

        public var isEmpty: Bool { contexts.isEmpty }

        public func transitionBonus(from previous: String, to next: String) -> Int {
            guard !contexts.isEmpty, !previous.isEmpty, (1...4).contains(next.count) else { return 0 }
            let tail = previous.suffix(4)
            for length in stride(from: tail.count, through: 1, by: -1) {
                let key = String(tail.suffix(length))
                guard let entries = contexts[key] else { continue }
                if let hit = entries.first(where: { $0.word == next }) {
                    return min(24, 6 + hit.count * 4)
                }
            }
            return 0
        }
    }

    public func makeDecodeSnapshot() -> DecodeSnapshot {
        reloadIfNeeded()
        return DecodeSnapshot(version: store.seq, contexts: store.contexts)
    }

    public static let maxContexts = 1_000
    public static let maxNextPerContext = 8

    private let defaults: UserDefaults
    private var cachedRawData: Data?
    private var store = StoredData(seq: 0, contexts: [:])

    public init(defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults()) {
        self.defaults = defaults
    }

    /// Monotonic revision number for cache invalidation.
    public var version: Int {
        reloadIfNeeded()
        return store.seq
    }

    /// Returns a bounded LM transition bonus (in eighths of a log unit) when the user has
    /// previously typed `next` immediately after `previous` (matching longest suffix up to 4 chars).
    public func transitionBonus(from previous: String, to next: String) -> Int {
        guard !previous.isEmpty, (1...4).contains(next.count) else { return 0 }
        reloadIfNeeded()
        guard !store.contexts.isEmpty else { return 0 }
        let tail = previous.suffix(4)
        for length in stride(from: tail.count, through: 1, by: -1) {
            let key = String(tail.suffix(length))
            guard let entries = store.contexts[key] else { continue }
            if let hit = entries.first(where: { $0.word == next }) {
                return min(24, 6 + hit.count * 4)
            }
        }
        return 0
    }

    private static func isValidIdeographicWord(_ word: String) -> Bool {
        let count = word.unicodeScalars.count
        return (1...4).contains(count) && word.unicodeScalars.allSatisfy { $0.properties.isIdeographic }
    }

    public func recordTransition(from previous: String, to next: String) {
        let prev = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let curr = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidIdeographicWord(prev), Self.isValidIdeographicWord(curr), prev != curr else {
            return
        }
        reloadIfNeeded()
        store.seq += 1
        let seq = store.seq

        var entries = store.contexts[prev] ?? []
        if let idx = entries.firstIndex(where: { $0.word == curr }) {
            entries[idx].count = min(entries[idx].count + 1, 10_000)
            entries[idx].lastSeq = seq
        } else {
            entries.append(NextEntry(word: curr, count: 1, lastSeq: seq))
        }
        entries.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.lastSeq > $1.lastSeq
        }
        if entries.count > Self.maxNextPerContext {
            entries = Array(entries.prefix(Self.maxNextPerContext))
        }
        store.contexts[prev] = entries

        if store.contexts.count > Self.maxContexts {
            let sortedKeys = store.contexts.keys.sorted { lhs, rhs in
                let lMax = store.contexts[lhs]?.map(\.lastSeq).max() ?? 0
                let rMax = store.contexts[rhs]?.map(\.lastSeq).max() ?? 0
                return lMax > rMax
            }
            let keep = Set(sortedKeys.prefix(Self.maxContexts))
            store.contexts = store.contexts.filter { keep.contains($0.key) }
        }
        save()
    }

    /// Reverts a recently recorded bigram transition when the user immediately deletes the committed word.
    public func undoTransition(from previous: String, to next: String) {
        let prev = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let curr = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prev.isEmpty, !curr.isEmpty else { return }
        reloadIfNeeded()
        guard var entries = store.contexts[prev],
              let idx = entries.firstIndex(where: { $0.word == curr }) else {
            return
        }
        store.seq += 1
        if entries[idx].count <= 1 {
            entries.remove(at: idx)
        } else {
            entries[idx].count -= 1
        }
        if entries.isEmpty {
            store.contexts.removeValue(forKey: prev)
        } else {
            store.contexts[prev] = entries
        }
        save()
    }

    /// Returns learned continuations after `word`, matching longest suffix first (up to 4 chars).
    /// Requires `minCount` (default 3) so casual co-occurrences do not override built-in predictions.
    public func predictions(after word: String, limit: Int = 4, minCount: Int = 3) -> [String] {
        guard limit > 0, !word.isEmpty,
              word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else {
            return []
        }
        reloadIfNeeded()
        guard !store.contexts.isEmpty else { return [] }

        let tail = word.suffix(4)
        var seen = Set<String>()
        var results: [String] = []
        for length in stride(from: tail.count, through: 1, by: -1) {
            let key = String(tail.suffix(length))
            guard let entries = store.contexts[key] else { continue }
            for entry in entries where entry.count >= minCount {
                if seen.insert(entry.word).inserted {
                    results.append(entry.word)
                    if results.count >= limit { return results }
                }
            }
        }
        return results
    }

    public func clearAll() {
        defaults.removeObject(forKey: Key.transitions)
        cachedRawData = nil
        store = StoredData(seq: 0, contexts: [:])
    }

    private func reloadIfNeeded() {
        let raw = defaults.data(forKey: Key.transitions)
        if raw == cachedRawData { return }
        cachedRawData = raw
        guard let raw, let decoded = try? JSONDecoder().decode(StoredData.self, from: raw) else {
            store = StoredData(seq: 0, contexts: [:])
            return
        }
        store = decoded
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(store) {
            cachedRawData = encoded
            defaults.set(encoded, forKey: Key.transitions)
        }
    }
}
