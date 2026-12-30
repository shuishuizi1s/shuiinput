import XCTest
import ShuiShuiLogic
@testable import ShuiShuiCloudSuggestions

final class SuggestionTests: XCTestCase {
    func testCandidateModeUpgradeAndIndependentAISettings() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.candidateMode, .local)
        defaults.set(true, forKey: PreferencesStore.cloudPinyinKey)
        XCTAssertEqual(prefs.candidateMode, .online)
        prefs.candidateMode = .onDevice
        XCTAssertFalse(prefs.cloudPinyinEnabled)
        XCTAssertEqual(prefs.predictionMode, .local)
        prefs.predictionMode = .onDevice
        XCTAssertEqual(PreferencesStore(defaults: defaults).candidateMode, .onDevice)
        prefs.candidateMode = .online
        XCTAssertEqual(prefs.predictionMode, .onDevice)
        defaults.set("invalid", forKey: PreferencesStore.candidateModeKey)
        XCTAssertEqual(prefs.candidateMode, .local)
    }

    func testDefaultOfflineAndIndependentChoices() {
        let suite = UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: store)
        XCTAssertFalse(prefs.cloudPinyinEnabled)
        XCTAssertEqual(prefs.predictionMode, .local)
        prefs.predictionMode = .online
        XCTAssertFalse(prefs.cloudPinyinEnabled)
        XCTAssertEqual(PreferencesStore(defaults: store).predictionMode, .online)
        prefs.cloudPinyinEnabled = true
        prefs.predictionMode = .off
        XCTAssertTrue(prefs.cloudPinyinEnabled)
        store.set("unknown", forKey: PreferencesStore.predictionKey)
        XCTAssertEqual(prefs.predictionMode, .local)
    }

    func testLocalChainingAndLookupBoundaries() {
        XCTAssertEqual(WordPrediction.local(after: "今天").first, "天气")
        XCTAssertEqual(WordPrediction.local(after: "今天天气").first, "真好")
        XCTAssertEqual(WordPrediction.local(after: "我爱").first, "你")
        XCTAssertTrue(WordPrediction.local(after: "北京").contains("大学"))
        XCTAssertFalse(WordPrediction.local(after: "我").isEmpty)
        // Real-corpus N-gram cross-word transitions outside curated CHAT overrides.
        XCTAssertFalse(WordPrediction.local(after: "朋友").isEmpty)
        XCTAssertFalse(WordPrediction.local(after: "觉得").isEmpty)
        XCTAssertFalse(WordPrediction.local(after: "人工智能").isEmpty)
        // Multi-length suffix fallback merges shorter-suffix predictions without duplicates.
        let longResults = WordPrediction.local(after: "今天天气")
        XCTAssertEqual(longResults.first, "真好")
        XCTAssertEqual(Set(longResults).count, longResults.count)
        XCTAssertGreaterThan(longResults.count, 4)
        for word in ["", "abc", "今天!", "龘龘龘龘"] {
            XCTAssertEqual(WordPrediction.local(after: word), [])
        }
    }

    func testRequestLimitsAndEndpoints() {
        for input in ["ni", "a1bc", "jintian&wd=a", "中文", String(repeating: "a", count: 65)] {
            XCTAssertNil(BaiduSuggestionClient.request(for: .pinyin(input)))
        }
        for word in ["", "123", "我a", "一二三四五六七八九"] {
            XCTAssertNil(BaiduSuggestionClient.request(for: .prediction(word)))
        }
        let py = BaiduSuggestionClient.request(for: .pinyin("nihao"))
        XCTAssertEqual(py?.url?.absoluteString, "https://olimenew.baidu.com/py?input=nihao&inputtype=py&resultcoding=utf-8")
        let next = BaiduSuggestionClient.request(for: .prediction("今天"))
        XCTAssertEqual(next?.url?.host, "suggestion.baidu.com")
        XCTAssertEqual(next?.url?.scheme, "https")
    }

    func testPinyinFiltersPartialAndUntrustedResponses() {
        let fixture = #"{"status":"T","errno":"0","result":[[["你好",5,{"pinyin":"ni'hao"}],["你",2,{"pinyin":"ni"}],["坏\n",5,{"pinyin":"ni'hao"}],[]]]}"#
        XCTAssertEqual(BaiduSuggestionClient.parse(Data(fixture.utf8), pinyin: "nihao"), ["你好"])
        XCTAssertEqual(BaiduSuggestionClient.parse(Data(fixture.utf8), pinyin: "nihaoa"), [])
        XCTAssertEqual(BaiduSuggestionClient.parse(Data("error".utf8), pinyin: "nihao"), [])
    }

    func testPredictionsAreSuffixesOnly() {
        let data = Data(#"["今天",["今天天气","今天","天今天","今天很长很长很长","今天12","今天好呀"]]"#.utf8)
        XCTAssertEqual(BaiduSuggestionClient.continuations(data, after: "今天"), ["天气", "好呀"])
        XCTAssertEqual(BaiduSuggestionClient.continuations(data, after: "天"), [])
    }

    @MainActor
    func testNoNetworkWhenNotAllowedOrWrongMode() async throws {
        let session = CloudSuggestionSession(delay: .zero) { _ in
            XCTFail("Unexpected request")
            return []
        }
        for mode in InputMode.allCases {
            session.update(mode: mode, composition: CompositionState(preedit: "jin tian"),
                           allowed: { mode == .wubi86 || mode == .english }) { XCTFail() }
            try await Task.sleep(for: .milliseconds(10))
        }
        session.predict(after: "今天", local: [], allowed: { false }) { XCTFail() }
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertTrue(session.suggestions.isEmpty)
    }

    @MainActor
    func testDebounceDeduplicationAndStableLocalIndices() async {
        let done = expectation(description: "latest query")
        let session = CloudSuggestionSession(delay: .milliseconds(5)) { query in
            XCTAssertEqual(query, .pinyin("nihao"))
            return ["你好", "你号", "你号", "泥嚎", "其他"]
        }
        let local = [Candidate(index: -1, text: "你好"), Candidate(index: 8, text: "你")]
        session.predict(after: "今天", local: [], allowed: { true }) { XCTFail() }
        session.update(mode: .t9, composition: CompositionState(preedit: "ni hao", candidates: local),
                       allowed: { true }) { done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(session.merging(with: local).map(\.text), ["你好", "你号", "泥嚎", "你"])
        XCTAssertEqual(session.merging(with: local).map(\.index), [-1, -100, -101, 8])
        XCTAssertEqual(session.merging(with: local, insertAt: 2).map(\.text), ["你好", "你", "你号", "泥嚎"])
        XCTAssertEqual(session.merging(with: local, insertAt: 99).map(\.text), ["你好", "你", "你号", "泥嚎"])
        XCTAssertEqual(session.merging(with: local, insertAt: 0).map(\.text), ["你号", "泥嚎", "你好", "你"])
        session.reset()
        XCTAssertEqual(session.merging(with: local), local)
    }

    @MainActor
    func testCancellationAndRevocationDuringFetch() async throws {
        for revoke in [false, true] {
            let started = expectation(description: "started")
            let finished = expectation(description: "finished")
            var allowed = true
            let session = CloudSuggestionSession(delay: .zero) { query in
                XCTAssertEqual(query, .prediction("今天"))
                started.fulfill()
                try? await Task.sleep(for: .milliseconds(60))
                finished.fulfill()
                return ["天气"]
            }
            session.predict(after: "今天", local: [], allowed: { allowed }) { XCTFail("Stale suggestion") }
            await fulfillment(of: [started], timeout: 2)
            if revoke { allowed = false } else { session.reset() }
            await fulfillment(of: [finished], timeout: 2)
            await Task.yield()
            XCTAssertTrue(session.suggestions.isEmpty)
        }
    }

    @MainActor
    func testCloudLRUCacheAndFastSlowWindow() async throws {
        var fetchCount = 0
        let slowSession = CloudSuggestionSession(
            delay: .milliseconds(20),
            fastWindow: .milliseconds(5)
        ) { _ in
            fetchCount += 1
            return ["云词一", "云词二"]
        }
        let done = expectation(description: "slow fetch")
        let local = [Candidate(index: 0, text: "默认一"), Candidate(index: 1, text: "默认二")]
        slowSession.update(mode: .pinyin26, composition: CompositionState(preedit: "ni hao", candidates: local),
                           allowed: { true }) { done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(fetchCount, 1)
        XCTAssertFalse(slowSession.arrivedWithinFastWindow)

        // Second identical query hits LRU cache synchronously (0 ms, fastWindow = true, no extra fetch).
        slowSession.update(mode: .pinyin26, composition: CompositionState(preedit: "ni hao", candidates: local),
                           allowed: { true }) { XCTFail("Cache hit should be synchronous") }
        XCTAssertEqual(fetchCount, 1)
        XCTAssertTrue(slowSession.arrivedWithinFastWindow)
        XCTAssertEqual(slowSession.suggestions.map(\.text), ["云词一", "云词二"])
    }

    func testPersonalPredictionStoreLearnsAndRanksByFrequency() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PersonalPredictionStore(defaults: defaults)

        store.recordTransition(from: "周末", to: "爬山")
        store.recordTransition(from: "周末", to: "爬山")
        // Casual co-occurrences (< 3) should not override built-in predictions yet.
        XCTAssertEqual(store.predictions(after: "周末"), [])
        store.recordTransition(from: "周末", to: "爬山")
        store.recordTransition(from: "周末", to: "露营")
        store.recordTransition(from: "周末", to: "露营")
        store.recordTransition(from: "周末", to: "露营")
        store.recordTransition(from: "周末", to: "露营")
        store.recordTransition(from: "周末", to: "123") // ignored (non-ideographic)
        store.recordTransition(from: "周末", to: "周末") // ignored (self-loop)

        XCTAssertEqual(store.predictions(after: "周末"), ["露营", "爬山"])
        // Suffix match works when committed phrase ends with learned context.
        XCTAssertEqual(store.predictions(after: "这个周末"), ["露营", "爬山"])

        // Persists across instances.
        let reloaded = PersonalPredictionStore(defaults: defaults)
        XCTAssertEqual(reloaded.predictions(after: "周末"), ["露营", "爬山"])
        reloaded.clearAll()
        XCTAssertEqual(reloaded.predictions(after: "周末"), [])
    }
}
