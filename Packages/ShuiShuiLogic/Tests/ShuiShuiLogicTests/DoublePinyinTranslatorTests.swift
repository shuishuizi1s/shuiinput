import XCTest
@testable import ShuiShuiLogic

final class DoublePinyinTranslatorTests: XCTestCase {
    func testFlypyCommonZeroInitialAndSpecialFinals() {
        // Common syllables
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ni", scheme: .flypy).contains("ni"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "hc", scheme: .flypy).contains("hao"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "vs", scheme: .flypy).contains("zhong"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "go", scheme: .flypy).contains("guo"))

        // Zero-initial rules in flypy
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "aa", scheme: .flypy).contains("a"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ee", scheme: .flypy).contains("e"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "oo", scheme: .flypy).contains("o"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ah", scheme: .flypy).contains("ang"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "eg", scheme: .flypy).contains("eng"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ai", scheme: .flypy).contains("ai"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ad", scheme: .flypy).contains("ai"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "an", scheme: .flypy).contains("an"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "aj", scheme: .flypy).contains("an"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "er", scheme: .flypy).contains("er"))

        // Special finals (ue/ve -> t, ui -> v, iang/uang -> l, iong/ong -> s)
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "jt", scheme: .flypy).contains("jue"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "nt", scheme: .flypy).contains("nve"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "uv", scheme: .flypy).contains("shui"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "vl", scheme: .flypy).contains("zhuang"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "xs", scheme: .flypy).contains("xiong"))
    }

    func testZrmCommonZeroInitialAndSpecialFinals() {
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "hk", scheme: .zrm).contains("hao"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "vs", scheme: .zrm).contains("zhong"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ty", scheme: .zrm).contains("ting"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "al", scheme: .zrm).contains("ai"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ah", scheme: .zrm).contains("ang"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "lt", scheme: .zrm).contains("lve"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "vd", scheme: .zrm).contains("zhuang"))
    }

    func testMspyAndSogouSemicolonAndZeroInitial() {
        for scheme in [DoublePinyinTranslator.Scheme.mspy, .sogou] {
            XCTAssertTrue(scheme.allowsSemicolon)
            // `;` and `y` both map to `ing`
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "t;", scheme: scheme).contains("ting"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ty", scheme: scheme).contains("ting"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "b;", scheme: scheme).contains("bing"))

            // `o` zero-initial
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "oa", scheme: scheme).contains("a"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ol", scheme: scheme).contains("ai"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "oj", scheme: scheme).contains("an"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "oh", scheme: scheme).contains("ang"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "or", scheme: scheme).contains("er"))
            XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "ob", scheme: scheme).contains("ou"))
        }

        // mspy vs sogou difference on `ve`: mspy uses `v`, sogou uses `t`
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "nv", scheme: .mspy).contains("nve"))
        XCTAssertTrue(DoublePinyinTranslator.syllables(forPair: "nt", scheme: .sogou).contains("nve"))
    }

    func testEndToEndDoublePinyinDecodingBackspaceAndPartialCommit() throws {
        let suite = "com.shuishui.test.dp.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ss-dp-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        let engine = StandaloneChineseEngine(
            preferences: prefs,
            userDictionaryStore: UserDictionaryStore(databaseURL: tmpDB)
        )

        // 1. Flypy: "jb tm" -> 今天, "wo jb tm qu bw jk" -> 我今天去北京
        XCTAssertTrue(engine.selectSchema("shuishui_double_flypy"))
        let flypySentence = engine.replaceComposition(with: "wojbtmqubwjk")
        XCTAssertEqual(flypySentence.candidates.first?.text, "我今天去北京")

        // Partial commit in flypy: pick "我今天" or "今天"/"我", then commit remainder
        let flypyPair = engine.replaceComposition(with: "jbtm")
        let firstChar = try XCTUnwrap(flypyPair.candidates.first(where: { $0.text == "今" }))
        let afterPartial = engine.selectCandidate(at: firstChar.index)
        XCTAssertTrue(afterPartial.isComposing)
        XCTAssertEqual(afterPartial.candidates.first?.text, "天")
        let done = engine.selectCandidate(at: 0)
        XCTAssertEqual(done.committedText, "今天")

        // Backspace in flypy
        _ = engine.replaceComposition(with: "nihc")
        let afterBS = engine.processBackspace()
        XCTAssertEqual(afterBS.preedit, "nih")
        let afterBS2 = engine.processBackspace()
        XCTAssertEqual(afterBS2.preedit, "ni")
        XCTAssertTrue(afterBS2.candidates.contains(where: { $0.text == "你" }))

        // 2. ZRM: "ni hk" -> 你好
        XCTAssertTrue(engine.selectSchema("shuishui_double_zrm"))
        XCTAssertEqual(engine.replaceComposition(with: "nihk").candidates.first?.text, "你好")

        // 3. MSPY with `;`: "t; uo" -> 听说
        XCTAssertTrue(engine.selectSchema("shuishui_double_mspy"))
        var state = CompositionState.empty
        for scalar in "t;uo".unicodeScalars {
            state = engine.processASCII(scalar.value)
        }
        XCTAssertEqual(state.candidates.first?.text, "听说")

        // 4. Sogou with `;`: "b; j;" -> 北京? No, b; = bing, j; = jing -> 冰晶/背景(bzj;)
        XCTAssertTrue(engine.selectSchema("shuishui_double_sogou"))
        XCTAssertEqual(engine.replaceComposition(with: "bzj;").candidates.first?.text, "北京")
    }
}
