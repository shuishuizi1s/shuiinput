import XCTest
@testable import ShuiShuiLogic

final class MixedEnglishTests: XCTestCase {
    func testPreferenceDefaultsToTrueAndPersists() {
        let suite = "com.shuishui.tests.mixed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertTrue(prefs.mixedEnglishInput)

        prefs.mixedEnglishInput = false
        XCTAssertFalse(prefs.mixedEnglishInput)
        XCTAssertFalse(PreferencesStore(defaults: defaults).mixedEnglishInput)
    }

    func testFullPinyinDisabledLeavesCandidatesUntouched() {
        let base = CompositionState(
            preedit: "hello",
            candidates: [Candidate(index: 0, text: "和")]
        )
        let merged = base.mergingMixedEnglishForPinyin(enabled: false)
        XCTAssertEqual(merged, base)
    }

    func testFullPinyinPlacesEnglishAtSecondAndKeepsChineseFirst() {
        let hello = CompositionState(
            preedit: "hello",
            candidates: [Candidate(index: 0, text: "和"), Candidate(index: 1, text: "喝")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(hello.candidates.first?.text, "和")
        XCTAssertEqual(hello.candidates.dropFirst().first?.text, "hello")
        XCTAssertEqual(hello.candidates.dropFirst().first?.isMixedEnglish, true)

        let ios = CompositionState(
            preedit: "ios",
            candidates: [Candidate(index: 0, text: "哦")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(ios.candidates.first?.text, "哦")
        XCTAssertEqual(ios.candidates.dropFirst().first?.text, "iOS")
        XCTAssertEqual(ios.candidates.dropFirst().first?.isMixedEnglish, true)

        let wechat = CompositionState(
            preedit: "wechat",
            candidates: [Candidate(index: 0, text: "我")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(wechat.candidates.first?.text, "我")
        XCTAssertEqual(wechat.candidates.dropFirst().first?.text, "WeChat")
    }

    func testFullPinyinKeepsChineseFirstAndProtectsSecondSlotForValidSyllables() {
        // Valid Mandarin syllable "ai": keep #1 and #2 for Chinese, place "AI" at #3.
        let ai = CompositionState(
            preedit: "ai",
            candidates: [Candidate(index: 0, text: "爱"), Candidate(index: 1, text: "哎")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(ai.candidates.map(\.text), ["爱", "哎", "AI"])

        // Valid Mandarin syllable "you": keep #1 and #2 for Chinese, place at most 1 English match at #3.
        let you = CompositionState(
            preedit: "you",
            candidates: [Candidate(index: 0, text: "有"), Candidate(index: 1, text: "又"), Candidate(index: 2, text: "游")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(you.candidates[0].text, "有")
        XCTAssertEqual(you.candidates[1].text, "又")
        XCTAssertEqual(you.candidates[2].text, "you")
        XCTAssertEqual(you.candidates.filter(\.isMixedEnglish).count, 1)

        // Non-syllable abbreviation "pm": exact English match still takes #2.
        let pm = CompositionState(
            preedit: "pm",
            candidates: [Candidate(index: 0, text: "屏幕"), Candidate(index: 1, text: "排名")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(pm.candidates.first?.text, "屏幕")
        XCTAssertEqual(pm.candidates.dropFirst().first?.text, "PM")
    }

    func testFullPinyinPrefixCompletionAndPartialSelectionGuard() {
        let prefix = CompositionState(
            preedit: "iph",
            candidates: [Candidate(index: 0, text: "一")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(prefix.candidates.first?.text, "一")
        XCTAssertTrue(prefix.candidates.contains(where: { $0.text == "iPhone" && $0.isMixedEnglish }))

        let partial = CompositionState(
            preedit: "我 hello",
            candidates: [Candidate(index: 0, text: "和")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        XCTAssertEqual(partial.candidates.map(\.text), ["和"])
    }

    func testExpandedCandidatesPreservesMixedEnglish() {
        let state = CompositionState(
            preedit: "hello",
            candidates: [Candidate(index: 0, text: "和")]
        ).mergingMixedEnglishForPinyin(enabled: true)
        let expanded = state.expandedCandidates([
            Candidate(index: 0, text: "和"),
            Candidate(index: 1, text: "喝"),
            Candidate(index: 2, text: "河"),
        ])
        XCTAssertEqual(expanded.first?.text, "和")
        XCTAssertEqual(expanded.dropFirst().first?.text, "hello")
        XCTAssertTrue(expanded.contains(where: { $0.text == "河" }))
    }

    func testT9MixedEnglishPlacesEnglishAtSecondAndKeepsChineseFirst() {
        let hello = CompositionState(
            preedit: "he l l o",
            candidates: [Candidate(index: 0, text: "和", comment: "he")]
        ).mergingMixedEnglishForT9(digits: "43556", hasLockedSegments: false, enabled: true)
        XCTAssertEqual(hello.candidates.first?.text, "和")
        XCTAssertEqual(hello.candidates.dropFirst().first?.text, "hello")
        XCTAssertEqual(hello.candidates.dropFirst().first?.isMixedEnglish, true)

        let ios = CompositionState(
            preedit: "g m p",
            candidates: [Candidate(index: 0, text: "高", comment: "g")]
        ).mergingMixedEnglishForT9(digits: "467", hasLockedSegments: false, enabled: true)
        XCTAssertEqual(ios.candidates.first?.text, "高")
        XCTAssertEqual(ios.candidates.dropFirst().first?.text, "iOS")

        let ok = CompositionState(
            preedit: "m k",
            candidates: [Candidate(index: 0, text: "门", comment: "m")]
        ).mergingMixedEnglishForT9(digits: "65", hasLockedSegments: false, enabled: true)
        XCTAssertEqual(ok.candidates.first?.text, "门")
        XCTAssertEqual(ok.candidates.dropFirst().first?.text, "OK")
        XCTAssertEqual(ok.candidates.dropFirst().first?.isMixedEnglish, true)

        let chinese = CompositionState(
            preedit: "ni hao",
            candidates: [Candidate(index: 0, text: "你好", comment: "ni hao")]
        ).mergingMixedEnglishForT9(digits: "64426", hasLockedSegments: false, enabled: true)
        XCTAssertEqual(chinese.candidates.first?.text, "你好")

        let locked = CompositionState(
            preedit: "he l l o",
            candidates: [Candidate(index: 0, text: "和", comment: "he")]
        ).mergingMixedEnglishForT9(digits: "43556", hasLockedSegments: true, enabled: true)
        XCTAssertEqual(locked.candidates.map(\.text), ["和"])
    }

    func testReleaseMemoryLazilyRebuildsIndexes() {
        MixedEnglishMatcher.prepareT9Index()
        T9PinyinSession.prepareSentenceDecoder()

        MixedEnglishMatcher.releaseMemory()
        T9PinyinSession.releaseSentenceDecoderMemory()

        let hello = CompositionState(
            preedit: "he l l o",
            candidates: [Candidate(index: 0, text: "和", comment: "he")]
        ).mergingMixedEnglishForT9(digits: "43556", hasLockedSegments: false, enabled: true)
        XCTAssertEqual(hello.candidates.dropFirst().first?.text, "hello")

        var session = T9PinyinSession()
        for ch in "64426" { session.appendDigit(ch) }
        let ranked = session.rankedCandidates([
            Candidate(index: 0, text: "你好", comment: "ni hao"),
            Candidate(index: 1, text: "拟好", comment: "ni hao"),
        ])
        XCTAssertEqual(ranked.first?.text, "你好")
    }
}
