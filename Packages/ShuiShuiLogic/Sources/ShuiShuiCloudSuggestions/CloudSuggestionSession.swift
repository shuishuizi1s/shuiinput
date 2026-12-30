import Foundation
import ShuiShuiLogic

public extension Candidate {
    // Rime indices are nonnegative. Local spelling correction also reserves -1.
    var isCloudSuggestion: Bool { (-101 ... -100).contains(index) }
}

@MainActor
public final class CloudSuggestionSession {
    private static let maxCacheEntries = 128

    private var task: Task<Void, Never>?
    private let delay: Duration
    private let fastWindow: Duration
    private let fetch: (SuggestionQuery) async throws -> [String]
    private var cache: [SuggestionQuery: [String]] = [:]
    private var cacheOrder: [SuggestionQuery] = []
    private var didWarmUpPinyin = false
    private var didWarmUpPrediction = false

    public private(set) var suggestions: [Candidate] = []
    /// `true` when the latest suggestions arrived synchronously from cache or within
    /// `fastWindow` (before the user visually locks onto a default candidate).
    public private(set) var arrivedWithinFastWindow: Bool = false

    public convenience init() {
        self.init(delay: .milliseconds(75), fastWindow: .milliseconds(120), fetch: BaiduSuggestionClient.fetch)
    }

    init(
        delay: Duration,
        fastWindow: Duration = .milliseconds(120),
        fetch: @escaping (SuggestionQuery) async throws -> [String]
    ) {
        self.delay = delay
        self.fastWindow = fastWindow
        self.fetch = fetch
    }

    public init(
        delay: Duration,
        fastWindow: Duration = .milliseconds(120),
        fetchWords: @escaping (_ isPrediction: Bool, _ query: String) async throws -> [String]
    ) {
        self.delay = delay
        self.fastWindow = fastWindow
        self.fetch = { query in
            switch query {
            case let .pinyin(text): return try await fetchWords(false, text)
            case let .prediction(word): return try await fetchWords(true, word)
            }
        }
    }

    deinit { task?.cancel() }

    public func warmUp(pinyin: Bool, prediction: Bool) {
        let needPinyin = pinyin && !didWarmUpPinyin
        let needPrediction = prediction && !didWarmUpPrediction
        guard needPinyin || needPrediction else { return }
        if needPinyin { didWarmUpPinyin = true }
        if needPrediction { didWarmUpPrediction = true }
        BaiduSuggestionClient.warmUp(pinyin: needPinyin, prediction: needPrediction)
    }

    public func reset() {
        task?.cancel()
        task = nil
        suggestions = []
        arrivedWithinFastWindow = false
    }

    public func clearCache() {
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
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

    private func cachedWords(for query: SuggestionQuery) -> [String]? {
        guard let words = cache[query] else { return nil }
        if let idx = cacheOrder.firstIndex(of: query) {
            cacheOrder.remove(at: idx)
            cacheOrder.append(query)
        }
        return words
    }

    private func storeCachedWords(_ words: [String], for query: SuggestionQuery) {
        cache[query] = words
        if let idx = cacheOrder.firstIndex(of: query) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(query)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func buildCandidates(from words: [String], excluding localTexts: Set<String>) -> [Candidate] {
        var seen = localTexts
        let unique = words.filter { seen.insert($0).inserted }
        return unique.prefix(2).enumerated().map {
            Candidate(index: -100 - $0.offset, text: $0.element)
        }
    }

    private func schedule(_ query: SuggestionQuery, local: [Candidate],
                          allowed: @escaping @MainActor () -> Bool,
                          onResults: @escaping @MainActor () -> Void) {
        guard BaiduSuggestionClient.request(for: query) != nil else { return }
        let localTexts = Set(local.map(\.text))

        // Synchronous 0ms path on cache hit: populate immediately before first render.
        if let cached = cachedWords(for: query) {
            let built = buildCandidates(from: cached, excluding: localTexts)
            if !built.isEmpty {
                suggestions = built
                arrivedWithinFastWindow = true
            }
            return
        }

        let startedAt = ContinuousClock.now
        task = Task { [weak self, delay, fastWindow, fetch] in
            do {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
                guard !Task.isCancelled, allowed() else { return }
                let words = try await fetch(query)
                guard !Task.isCancelled, let self, allowed() else { return }
                self.storeCachedWords(words, for: query)
                let built = self.buildCandidates(from: words, excluding: localTexts)
                guard !built.isEmpty else { return }
                self.suggestions = built
                self.arrivedWithinFastWindow = (ContinuousClock.now - startedAt) <= fastWindow
                onResults()
            } catch {
                // Cancellation, offline and timeouts leave the local composition untouched.
            }
        }
    }

    public func merging(with local: [Candidate], insertAt preferredIndex: Int = 1) -> [Candidate] {
        guard !suggestions.isEmpty else { return local }
        var result = local
        let extra = suggestions.filter { item in !local.contains { $0.text == item.text } }
        let index = min(max(0, preferredIndex), result.count)
        result.insert(contentsOf: extra, at: index)
        return result
    }
}
