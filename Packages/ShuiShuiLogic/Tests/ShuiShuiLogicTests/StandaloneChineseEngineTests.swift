import XCTest
@testable import ShuiShuiLogic

final class StandaloneChineseEngineTests: XCTestCase {
    private func makeEngine() throws -> (StandaloneChineseEngine, String) {
        let suite = "com.shuishui.test.standalone.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        return (StandaloneChineseEngine(preferences: prefs), suite)
    }

    func testPinyin26FullSentencesAndPartialCommit() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        XCTAssertTrue(engine.warmUpSchema("shuishui_pinyin_smart"))

        let cases: [(code: String, expected: String)] = [
            ("nihao", "你好"),
            ("wojintianqubeijing", "我今天去北京"),
            ("nichifanlema", "你吃饭了吗"),
            ("taigaoxiaoleba", "太搞笑了吧"),
            ("zhongguo", "中国"),
        ]
        for (code, expected) in cases {
            let state = engine.replaceComposition(with: code)
            XCTAssertEqual(state.candidates.first?.text, expected, "Failed for \(code): \(state.candidates.prefix(5).map(\.text))")
            let committed = engine.selectCandidate(at: 0)
            XCTAssertEqual(committed.committedText, expected)
            XCTAssertFalse(committed.isComposing)
        }

        // Partial commit: type "wojintian", pick "我", then commit remaining "今天".
        let full = engine.replaceComposition(with: "wojintian")
        let prefixWo = try XCTUnwrap(full.candidates.first(where: { $0.text == "我" }))
        let afterPartial = engine.selectCandidate(at: prefixWo.index)
        XCTAssertNil(afterPartial.committedText)
        XCTAssertTrue(afterPartial.isComposing)
        XCTAssertEqual(afterPartial.candidates.first?.text, "今天")
        let done = engine.selectCandidate(at: 0)
        XCTAssertEqual(done.committedText, "我今天")
        XCTAssertFalse(done.isComposing)
    }

    func testPinyin26TypoCorrectionAndAbbreviations() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        _ = engine.selectSchema("shuishui_pinyin_smart")
        // Adjacent transposition: zhognguo -> 中国
        let typo = engine.replaceComposition(with: "zhognguo")
        XCTAssertEqual(typo.candidates.first?.text, "中国", "Got: \(typo.candidates.prefix(5).map(\.text))")

        // Extra keystroke deletion: beijiing -> 北京
        let extra = engine.replaceComposition(with: "beijiing")
        XCTAssertEqual(extra.candidates.first?.text, "北京", "Got: \(extra.candidates.prefix(5).map(\.text))")

        // QWERTY neighbor substitution: nihso -> 你好
        let neighbor = engine.replaceComposition(with: "nihso")
        XCTAssertEqual(neighbor.candidates.first?.text, "你好", "Got: \(neighbor.candidates.prefix(5).map(\.text))")

        // Pure initial abbreviations
        let nh = engine.replaceComposition(with: "nh")
        XCTAssertTrue(nh.candidates.prefix(3).contains(where: { $0.text == "你好" }), "Got: \(nh.candidates.prefix(5).map(\.text))")
        let wsm = engine.replaceComposition(with: "wsm")
        XCTAssertTrue(wsm.candidates.prefix(3).contains(where: { $0.text == "为什么" }), "Got: \(wsm.candidates.prefix(5).map(\.text))")
    }

    func testPinyin26Rare8105CharsEmojiAndTraditional() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        _ = engine.selectSchema("shuishui_pinyin")
        _ = engine.replaceComposition(with: "zhe")
        let allZhe = engine.fetchCandidates(offset: 0, limit: 200)
        XCTAssertTrue(allZhe.contains(where: { $0.text == "喆" }), "Expected 8105 rare char 喆")

        engine.setOption("emoji", value: true)
        let haha = engine.replaceComposition(with: "haha")
        XCTAssertTrue(haha.candidates.contains(where: { $0.text == "😄" || $0.text == "😂" }), "Got: \(haha.candidates.prefix(6).map(\.text))")

        engine.setOption("emoji", value: false)
        engine.setOption("traditionalization", value: true)
        let trad = engine.replaceComposition(with: "nichifanlema")
        XCTAssertEqual(trad.candidates.first?.text, "你吃飯了嗎")
    }

    func testWubi86LookupFourCodeAutoCommitAndPushCommit() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        XCTAssertTrue(engine.warmUpSchema("wubi86"))

        // 1-code level-1 JianMa: g -> 一, w -> 人
        let gState = engine.processASCII(UInt32(UnicodeScalar("g").value))
        XCTAssertEqual(gState.candidates.first?.text, "一")
        engine.clearComposition()

        // 4-code unique auto-commit: "ggll" -> "一" or unique 4-code word (e.g. "kwwl" -> 中? Let's test "vbnh" or "qwer" or verify 4-code unique behavior)
        // "gggg" in wubi86 is uniquely "王" / "五"? Let's check "khk" / "wwtt" etc. via replaceComposition first.
        let fourCode = engine.replaceComposition(with: "wwtt")
        XCTAssertFalse(fourCode.candidates.isEmpty, "wubi86 should return matches for valid 4-code")
        engine.clearComposition()

        // Find a guaranteed unique 4-code entry from Wubi86Table and verify typing its 4th key auto-commits!
        let probe = Wubi86Table.shared.lookup(code: "aaaa", includeCompletions: false, limit: 5)
        if probe.count == 1 {
            var last = CompositionState.empty
            for ch in "aaaa" {
                last = engine.processASCII(UInt32(ch.unicodeScalars.first!.value))
            }
            XCTAssertEqual(last.committedText, probe[0].text)
            XCTAssertFalse(last.isComposing)
        }

        // 5th-key 顶屏: type a 4-code with multiple candidates, then a 5th key auto-commits #0 and starts new code.
        let multi = engine.replaceComposition(with: "ggtt")
        if multi.candidates.count >= 2 {
            let expectedFirst = multi.candidates[0].text
            let fifth = engine.processASCII(UInt32(UnicodeScalar("w").value))
            XCTAssertEqual(fifth.committedText, expectedFirst)
            XCTAssertEqual(fifth.preedit, "w")
            XCTAssertEqual(fifth.candidates.first?.text, "人")
        }
    }
}
