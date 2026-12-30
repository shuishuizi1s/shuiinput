import Foundation

public extension Candidate {
    fileprivate static let pinnedBaseIndex = -700

    var isPinnedVirtual: Bool {
        (Self.pinnedBaseIndex - 99 ... Self.pinnedBaseIndex).contains(index)
    }
}

public struct PinnedCandidateEntry: Equatable, Hashable, Codable, Sendable {
    public let mode: InputMode
    public let code: String
    public let text: String

    public init(mode: InputMode, code: String, text: String) {
        self.mode = mode
        self.code = code
        self.text = text
    }
}

/// Offline store for user-pinned candidate frequencies, shared across the keyboard extension
/// and host app via App Group UserDefaults.
public final class PinnedCandidateStore {
    private enum Key {
        static let entries = "ss.local.pinnedCandidates.v1"
    }

    public static let maxEntries = 500

    private let defaults: UserDefaults
    private var cachedRawData: Data?
    private var cachedEntries: [PinnedCandidateEntry] = []
    private var cachedByBucket: [String: [String]] = [:]

    public init(defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults()) {
        self.defaults = defaults
    }

    /// Normalizes a raw composition code for pinning. Returns `nil` for partial-commit states
    /// containing ideographs, empty strings, or modes without candidate codes.
    public static func normalizeCode(_ raw: String, mode: InputMode) -> String? {
        guard mode != .english else { return nil }
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else {
            return nil
        }
        let cleaned: String
        switch mode {
        case .t9:
            cleaned = raw
                .replacingOccurrences(of: " ", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                .lowercased()
        case .pinyin26, .wubi86:
            cleaned = raw
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "'", with: "")
                .lowercased()
        case .english:
            return nil
        }
        guard !cleaned.isEmpty, cleaned.unicodeScalars.allSatisfy(\.isASCII) else {
            return nil
        }
        return cleaned
    }

    public func allEntries() -> [PinnedCandidateEntry] {
        reloadIfNeeded()
        return cachedEntries
    }

    public func pinnedTexts(for mode: InputMode, rawCode: String) -> [String] {
        guard let code = Self.normalizeCode(rawCode, mode: mode) else { return [] }
        reloadIfNeeded()
        return cachedByBucket[Self.bucketKey(mode: mode, code: code)] ?? []
    }

    public func pinnedSet(for mode: InputMode, rawCode: String) -> Set<String> {
        Set(pinnedTexts(for: mode, rawCode: rawCode))
    }

    public func isPinned(_ text: String, for mode: InputMode, rawCode: String) -> Bool {
        guard !text.isEmpty else { return false }
        return pinnedTexts(for: mode, rawCode: rawCode).contains(text)
    }

    @discardableResult
    public func pin(_ text: String, for mode: InputMode, rawCode: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let code = Self.normalizeCode(rawCode, mode: mode) else {
            return false
        }
        reloadIfNeeded()
        var entries = cachedEntries.filter { !($0.mode == mode && $0.code == code && $0.text == trimmed) }
        entries.insert(PinnedCandidateEntry(mode: mode, code: code, text: trimmed), at: 0)
        if entries.count > Self.maxEntries {
            entries = Array(entries.prefix(Self.maxEntries))
        }
        save(entries)
        return true
    }

    @discardableResult
    public func unpin(_ text: String, for mode: InputMode, rawCode: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let code = Self.normalizeCode(rawCode, mode: mode) else {
            return false
        }
        reloadIfNeeded()
        let before = cachedEntries.count
        let entries = cachedEntries.filter { !($0.mode == mode && $0.code == code && $0.text == trimmed) }
        guard entries.count != before else { return false }
        save(entries)
        return true
    }

    public func remove(_ entry: PinnedCandidateEntry) {
        reloadIfNeeded()
        let entries = cachedEntries.filter { $0 != entry }
        guard entries.count != cachedEntries.count else { return }
        save(entries)
    }

    public func clearAll() {
        defaults.removeObject(forKey: Key.entries)
        cachedRawData = nil
        cachedEntries = []
        cachedByBucket = [:]
    }

    private func reloadIfNeeded() {
        let raw = defaults.data(forKey: Key.entries)
        if raw == cachedRawData { return }
        cachedRawData = raw
        guard let raw,
              let decoded = try? JSONDecoder().decode([PinnedCandidateEntry].self, from: raw) else {
            cachedEntries = []
            cachedByBucket = [:]
            return
        }
        cachedEntries = decoded
        rebuildBuckets()
    }

    private func save(_ entries: [PinnedCandidateEntry]) {
        cachedEntries = entries
        rebuildBuckets()
        if let encoded = try? JSONEncoder().encode(entries) {
            cachedRawData = encoded
            defaults.set(encoded, forKey: Key.entries)
        }
    }

    private func rebuildBuckets() {
        var buckets: [String: [String]] = [:]
        for entry in cachedEntries {
            let key = Self.bucketKey(mode: entry.mode, code: entry.code)
            buckets[key, default: []].append(entry.text)
        }
        cachedByBucket = buckets
    }

    private static func bucketKey(mode: InputMode, code: String) -> String {
        "\(mode.rawValue):\(code)"
    }
}

public extension Array where Element == Candidate {
    /// Promotes pinned candidate texts to the front of the list while preserving original
    /// Rime indices when present, or synthesizing a fallback virtual candidate otherwise.
    func applyingPinned(_ pinnedTexts: [String]) -> [Candidate] {
        guard !pinnedTexts.isEmpty else { return self }

        var firstMatchByText: [String: Candidate] = [:]
        for item in self where firstMatchByText[item.text] == nil {
            firstMatchByText[item.text] = item
        }

        var promoted: [Candidate] = []
        promoted.reserveCapacity(pinnedTexts.count)
        var consumedTexts = Set<String>()
        var virtualOffset = 0

        for text in pinnedTexts {
            guard consumedTexts.insert(text).inserted else { continue }
            if let existing = firstMatchByText[text] {
                promoted.append(existing)
            } else {
                promoted.append(Candidate(index: Candidate.pinnedBaseIndex - virtualOffset, text: text))
                virtualOffset += 1
            }
        }

        let remaining = self.filter { !consumedTexts.contains($0.text) }
        return promoted + remaining
    }
}

public extension CompositionState {
    func applyingPinned(_ pinnedTexts: [String]) -> CompositionState {
        guard committedText == nil, isComposing, !pinnedTexts.isEmpty else { return self }
        let reordered = candidates.applyingPinned(pinnedTexts)
        guard reordered != candidates else { return self }
        return CompositionState(
            preedit: preedit,
            committedText: committedText,
            candidates: reordered,
            hasMoreCandidates: hasMoreCandidates
        )
    }
}
