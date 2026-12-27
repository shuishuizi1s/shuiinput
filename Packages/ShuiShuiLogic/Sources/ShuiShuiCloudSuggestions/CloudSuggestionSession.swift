import Foundation
import ShuiShuiLogic

public extension Candidate {
    // Rime indices are nonnegative. Local spelling correction also reserves -1.
    var isCloudSuggestion: Bool { (-101 ... -100).contains(index) }
}

@MainActor
public final class CloudSuggestionSession {
    private var task: Task<Void, Never>?
    private let delay: Duration
    private let fetch: (SuggestionQuery) async throws -> [String]
    public private(set) var suggestions: [Candidate] = []

    public convenience init() {
        self.init(delay: .milliseconds(280), fetch: BaiduSuggestionClient.fetch)
    }

    init(delay: Duration, fetch: @escaping (SuggestionQuery) async throws -> [String]) {
        self.delay = delay
        self.fetch = fetch
    }

    deinit { task?.cancel() }

    public func reset() {
        task?.cancel()
        task = nil
        suggestions = []
    }

    public func update(mode: InputMode, composition: CompositionState,
                       allowed: @escaping @MainActor () -> Bool,
                       onResults: @escaping @MainActor () -> Void) {
        reset()
        guard mode == .t9 || mode == .pinyin26, composition.isComposing, allowed() else { return }
        let pinyin = composition.preedit
            .replacingOccurrences(of: "ü", with: "v")
            .filter { $0 != " " && $0 != "'" }
        schedule(.pinyin(pinyin), local: composition.candidates, allowed: allowed, onResults: onResults)
    }

    public func predict(after word: String, local: [Candidate],
                        allowed: @escaping @MainActor () -> Bool,
                        onResults: @escaping @MainActor () -> Void) {
        reset()
        guard allowed() else { return }
        schedule(.prediction(word), local: local, allowed: allowed, onResults: onResults)
    }

    private func schedule(_ query: SuggestionQuery, local: [Candidate],
                          allowed: @escaping @MainActor () -> Bool,
                          onResults: @escaping @MainActor () -> Void) {
        guard BaiduSuggestionClient.request(for: query) != nil else { return }
        let local = Set(local.map(\.text))
        task = Task { [weak self, delay, fetch] in
            do {
                try await Task.sleep(for: delay)
                guard !Task.isCancelled, allowed() else { return }
                let words = try await fetch(query)
                guard !Task.isCancelled, let self, allowed() else { return }
                var seen = local
                let unique = words.filter { seen.insert($0).inserted }
                guard !unique.isEmpty else { return }
                suggestions = unique.prefix(2).enumerated().map {
                    Candidate(index: -100 - $0.offset, text: $0.element)
                }
                onResults()
            } catch {
                // Cancellation, offline and timeouts leave the local composition untouched.
            }
        }
    }

    public func merging(with local: [Candidate]) -> [Candidate] {
        guard !suggestions.isEmpty else { return local }
        var result = local
        let extra = suggestions.filter { item in !local.contains { $0.text == item.text } }
        result.insert(contentsOf: extra, at: min(1, result.count))
        return result
    }
}
