import XCTest
@testable import ShuiShuiLogic

final class PinnedCandidateTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: PinnedCandidateStore!

    override func setUp() {
        super.setUp()
        suiteName = "com.shuishui.tests.pinned.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = PinnedCandidateStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testPinUnpinAndModeIsolation() {
        XCTAssertTrue(store.pin("拟好", for: .pinyin26, rawCode: "ni hao"))
        XCTAssertTrue(store.isPinned("拟好", for: .pinyin26, rawCode: "nihao"))
        XCTAssertFalse(store.isPinned("拟好", for: .t9, rawCode: "64426"))

        XCTAssertTrue(store.pin("霓虹", for: .pinyin26, rawCode: "ni'hao"))
        XCTAssertEqual(store.pinnedTexts(for: .pinyin26, rawCode: "nihao"), ["霓虹", "拟好"])

        // Re-pinning an existing candidate moves it to the top without duplicating.
        XCTAssertTrue(store.pin("拟好", for: .pinyin26, rawCode: "nihao"))
        XCTAssertEqual(store.pinnedTexts(for: .pinyin26, rawCode: "nihao"), ["拟好", "霓虹"])

        // T9 preserves locked-syllable separators while trimming spaces.
        XCTAssertTrue(store.pin("米饭", for: .t9, rawCode: "mi'326"))
        XCTAssertEqual(store.pinnedTexts(for: .t9, rawCode: "mi'326"), ["米饭"])
        XCTAssertEqual(store.pinnedTexts(for: .t9, rawCode: "64326"), [])

        // Partial-commit states with ideographs and English mode are rejected.
        XCTAssertFalse(store.pin("好", for: .pinyin26, rawCode: "你 hao"))
        XCTAssertFalse(store.pin("hello", for: .english, rawCode: "hello"))

        // Unpin removes only the target entry.
        XCTAssertTrue(store.unpin("拟好", for: .pinyin26, rawCode: "nihao"))
        XCTAssertEqual(store.pinnedTexts(for: .pinyin26, rawCode: "nihao"), ["霓虹"])
        XCTAssertEqual(store.pinnedTexts(for: .t9, rawCode: "mi'326"), ["米饭"])
    }

    func testCrossInstanceSyncAndClearAll() {
        XCTAssertTrue(store.pin("五笔", for: .wubi86, rawCode: "ggtt"))
        let other = PinnedCandidateStore(defaults: defaults)
        XCTAssertEqual(other.pinnedTexts(for: .wubi86, rawCode: "ggtt"), ["五笔"])

        other.clearAll()
        XCTAssertEqual(store.pinnedTexts(for: .wubi86, rawCode: "ggtt"), [])
        XCTAssertTrue(store.allEntries().isEmpty)
    }

    func testApplyingPinnedPromotesExistingAndSynthesizesMissing() {
        let base = [
            Candidate(index: 0, text: "你好", comment: "ni hao"),
            Candidate(index: 1, text: "拟好", comment: "ni hao"),
            Candidate(index: 2, text: "泥猴", comment: "ni hou"),
        ]

        // "拟好" keeps its real Rime index (1); "倪浩" is off-page so it gets a pinned virtual index.
        let ranked = base.applyingPinned(["倪浩", "拟好"])
        XCTAssertEqual(ranked.map(\.text), ["倪浩", "拟好", "你好", "泥猴"])
        XCTAssertTrue(ranked[0].isPinnedVirtual)
        XCTAssertEqual(ranked[1].index, 1)
        XCTAssertEqual(ranked[1].comment, "ni hao")
        XCTAssertEqual(ranked[2].index, 0)

        let state = CompositionState(preedit: "ni hao", candidates: base, hasMoreCandidates: true)
        let pinnedState = state.applyingPinned(["拟好"])
        XCTAssertEqual(pinnedState.candidates.map(\.text), ["拟好", "你好", "泥猴"])
        XCTAssertEqual(pinnedState.candidates[0].index, 1)
    }
}
