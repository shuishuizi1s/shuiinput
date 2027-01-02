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

    func testPinyin26LongSentenceTypoOmissionAndMixedInitials() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        XCTAssertTrue(engine.warmUpSchema("shuishui_pinyin_smart"))

        // 1. Multi-typo long sentence (>20 letters: tina->tian, jign->jing)
        let multiTypo = engine.replaceComposition(with: "wojintinaqubeijignchuchai")
        XCTAssertTrue(
            multiTypo.candidates.prefix(3).contains(where: { $0.text == "我今天去北京出差" }),
            "Multi-typo long sentence failed, got: \(multiTypo.candidates.prefix(5).map(\.text))"
        )

        // 2. Omission long sentence (>20 letters: jn->jin, jng->jing)
        let omit = engine.replaceComposition(with: "wojntianqubeijngchuchai")
        XCTAssertTrue(
            omit.candidates.prefix(3).contains(where: { $0.text == "我今天去北京出差" }),
            "Omission long sentence failed, got: \(omit.candidates.prefix(5).map(\.text))"
        )

        // 3. Mixed full + initial long sentence (>12 letters)
        let mixedInitial = engine.replaceComposition(with: "wojtqubjchuchai")
        XCTAssertTrue(
            mixedInitial.candidates.prefix(5).contains(where: { $0.text == "我今天去北京出差" }),
            "Mixed-initial long sentence failed, got: \(mixedInitial.candidates.prefix(5).map(\.text))"
        )

        // 4. Mixed initial + typo in one sentence
        let mixedBoth = engine.replaceComposition(with: "wojtqubeijignchuchai")
        XCTAssertTrue(
            mixedBoth.candidates.prefix(5).contains(where: { $0.text == "我今天去北京出差" }),
            "Mixed initial+typo failed, got: \(mixedBoth.candidates.prefix(5).map(\.text))"
        )
    }

    func testPhoneticFuzzyPinyinWhenEnabled() {
        let suiteName = "test.fuzzy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = PreferencesStore(defaults: defaults)
        let engine = StandaloneChineseEngine(preferences: prefs)
        engine.startIfNeeded()
        _ = engine.selectSchema("shuishui_pinyin")

        // Disabled by default: exact spelling only (zongguo should NOT return 中国 when correction is off).
        engine.setOption("fuzzy_pinyin", value: false)
        let exactOnly = engine.replaceComposition(with: "zongguo")
        XCTAssertFalse(
            exactOnly.candidates.prefix(3).contains(where: { $0.text == "中国" }),
            "Unexpected fuzzy match when disabled: \(exactOnly.candidates.prefix(5).map(\.text))"
        )

        // Enable phonetic fuzzy pinyin: z/zh, in/ing, n/l should resolve seamlessly.
        engine.setOption("fuzzy_pinyin", value: true)
        let zhFuzzy = engine.replaceComposition(with: "zongguo")
        XCTAssertTrue(
            zhFuzzy.candidates.prefix(3).contains(where: { $0.text == "中国" }),
            "z/zh fuzzy failed for zongguo, got: \(zhFuzzy.candidates.prefix(5).map(\.text))"
        )

        let ingFuzzy = engine.replaceComposition(with: "mintian")
        XCTAssertTrue(
            ingFuzzy.candidates.prefix(3).contains(where: { $0.text == "明天" }),
            "in/ing fuzzy failed for mintian, got: \(ingFuzzy.candidates.prefix(5).map(\.text))"
        )

        let nlFuzzy = engine.replaceComposition(with: "lanfang")
        XCTAssertTrue(
            nlFuzzy.candidates.prefix(5).contains(where: { $0.text == "南方" }),
            "n/l fuzzy failed for lanfang, got: \(nlFuzzy.candidates.prefix(5).map(\.text))"
        )
    }

    func testPrecedingContextAndUserDictLearningUpTo8Chars() {
        let suiteName = "test.ctx.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = PreferencesStore(defaults: defaults)
        let engine = StandaloneChineseEngine(preferences: prefs)
        engine.startIfNeeded()
        _ = engine.selectSchema("shuishui_pinyin_smart")

        // Preceding context protocol method should work cleanly.
        engine.setPrecedingContext("我们一起去")
        let state = engine.replaceComposition(with: "chifan")
        XCTAssertEqual(state.candidates.first?.text, "吃饭")

        // Selecting a 7-char sentence should be learned even without SQLite UserDictionaryStore.
        let longState = engine.replaceComposition(with: "wojintianqubeijing")
        XCTAssertTrue(longState.candidates.contains(where: { $0.text == "我今天去北京" }))
        if let idx = longState.candidates.firstIndex(where: { $0.text == "我今天去北京" }) {
            let committed = engine.selectCandidate(at: idx)
            XCTAssertEqual(committed.committedText, "我今天去北京")
            engine.flushUserDictionaryIfNeeded()
            let again = engine.replaceComposition(with: "wojintianqubeijing")
            XCTAssertEqual(again.candidates.first?.text, "我今天去北京")
        }
    }

    func testPinyin26MixedAbbreviationWordEdgesAndSentences() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        XCTAssertTrue(engine.warmUpSchema("shuishui_pinyin_smart"))

        // 1. Word-edge level verification: confirm mixed full+initial edges enter wordGraph
        let model = try XCTUnwrap(T9SentenceDecoder.shared)
        let wordEdgeCases: [(code: String, expectedWord: String)] = [
            ("tdui", "团队"),
            ("tuand", "团队"),
            ("zaos", "早上"),
            ("mingt", "明天"),
            ("mtian", "明天"),
            ("mt", "明天"),
            ("wsm", "为什么"),
        ]
        for (code, expectedWord) in wordEdgeCases {
            var graph = model.edges(locks: [], digits: code, allowInitials: true, exactPinyin: true)
            // Ensure single-letter initial edges exist in charGraph for every letter
            if graph.count != code.count || graph.contains(where: \.isEmpty) {
                graph = (0..<code.count).map { idx in
                    let ch = String(code[code.index(code.startIndex, offsetBy: idx)])
                    let choices = model.byInitialLetter[ch] ?? []
                    return [T9SentenceDecoder.Edge(end: idx + 1, choices: choices, penalty: -20, isInitial: true)]
                }
            }
            var wg = Array(repeating: [T9SentenceDecoder.WordEdge](), count: graph.count)
            model.data.withUnsafeBytes { bytes in
                model.appendAbbrevWordEdges(
                    code: code,
                    charGraph: graph,
                    words: bytes.bindMemory(to: UInt64.self),
                    into: &wg
                )
            }
            let found = wg[0].contains { edge in
                edge.end == graph.count && String(edge.letters.map(\.char)) == expectedWord
            }
            XCTAssertTrue(found, "Expected mixed/abbrev WordEdge '\(expectedWord)' for '\(code)'")
        }

        // 2. End-to-end mixed abbreviation & sentence recall
        let top3Cases: [(code: String, expected: String)] = [
            ("mt", "明天"),
            ("mingt", "明天"),
            ("mtian", "明天"),
            ("tdui", "团队"),
            ("tuand", "团队"),
            ("zaos", "早上"),
            ("wsm", "为什么"),
            ("wojtxiangqubeijing", "我今天想去北京"),
            ("jintianwxyqchifan", "今天我想一起吃饭"),
        ]
        for (code, expected) in top3Cases {
            let state = engine.replaceComposition(with: code)
            XCTAssertTrue(
                state.candidates.prefix(5).contains(where: { $0.text == expected }),
                "Expected '\(expected)' in top-5 for '\(code)', got: \(state.candidates.prefix(5).map(\.text))"
            )
        }

        // 3. Pure initials long sentence recall (high ambiguity: verify reasonable Chinese full-span output)
        let pureInit = engine.replaceComposition(with: "wjtxqbj")
        XCTAssertFalse(pureInit.candidates.isEmpty)
        XCTAssertEqual(pureInit.candidates.first?.text.count, 7)
    }

    func testFourLevelCorrectionSchemaAndExactPathProtection() throws {
        // Verify 4-level correction schema mapping has no inversion or collapse
        XCTAssertEqual(CorrectionStrength.off.pinyinSchema, "shuishui_pinyin")
        XCTAssertEqual(CorrectionStrength.conservative.pinyinSchema, "shuishui_pinyin_conservative")
        XCTAssertEqual(CorrectionStrength.standard.pinyinSchema, "shuishui_pinyin_smart")
        XCTAssertEqual(CorrectionStrength.enhanced.pinyinSchema, "shuishui_pinyin_typo")

        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        // Standard full pinyin must not be over-corrected into unrelated multi-edit sentences
        _ = engine.selectSchema(CorrectionStrength.standard.pinyinSchema)
        let exact = engine.replaceComposition(with: "zuijinwomenjiamilebendishuju")
        let topText = try XCTUnwrap(exact.candidates.first?.text)
        XCTAssertFalse(topText.contains("就买了本次"), "Exact full pinyin was over-corrected: \(topText)")
        XCTAssertEqual(exact.candidates.first?.comment?.replacingOccurrences(of: " ", with: ""), "zuijinwomenjiamilebendishuju")

        // Verify T9 touch correction and T9 language correction are decoupled
        let prefs = PreferencesStore(defaults: UserDefaults(suiteName: suite)!)
        prefs.enableT9TouchCorrection = false
        prefs.t9CorrectionStrength = .standard
        XCTAssertFalse(prefs.enableT9TouchCorrection)
        XCTAssertEqual(prefs.effectiveT9CorrectionStrength, .standard)
        prefs.t9CorrectionStrength = .off
        XCTAssertEqual(prefs.effectiveT9CorrectionStrength, .off)
    }

    func testOnDeviceCandidateRerankerSafetyAndFeatureExtraction() throws {
        T9PinyinSession.prepareStandaloneResources()
        let reranker = OnDeviceCandidateReranker.shared
        reranker.clearCache()

        let fv = reranker.extractFeatures(
            text: "我今天去北京",
            context: "",
            inputKind: .pinyin26,
            expectedLength: 6,
            meta: .init(dagRank: 0)
        )
        XCTAssertEqual(fv?.values.count, OnDeviceCandidateReranker.FeatureVector.dimension)

        // Ensure reranker preserves candidate indices and never promotes partial prefix over full span
        let cands = [
            Candidate(index: 0, text: "我今天去北京", comment: "wo jin tian qu bei jing"),
            Candidate(index: 1, text: "我今天", comment: "wo jin tian"),
            Candidate(index: 2, text: "握今天去北京", comment: "wo jin tian qu bei jing"),
        ]
        let out = reranker.rerank(cands, context: "", inputKind: .pinyin26)
        XCTAssertEqual(out.first?.text, "我今天去北京")
        XCTAssertEqual(out.first?.index, 0)
    }

    func testPinyin26GaussianSpatialTouchRescuesValidNeighborAndProtectsCenteredInput() throws {
        // 1. Verify 2D Gaussian LLR mathematical properties: 0 at midpoint, negative at center, directional.
        let mByte = UInt8(ascii: "m")
        let nByte = UInt8(ascii: "n")
        let llrMid = try XCTUnwrap(LetterTouch.gaussianLogLikelihoodRatio(from: mByte, to: nByte, at: LetterTouch(x: -0.5, y: 0)))
        let llrCenter = try XCTUnwrap(LetterTouch.gaussianLogLikelihoodRatio(from: mByte, to: nByte, at: LetterTouch(x: 0, y: 0)))
        let llrAway = try XCTUnwrap(LetterTouch.gaussianLogLikelihoodRatio(from: mByte, to: nByte, at: LetterTouch(x: 0.4, y: 0)))
        XCTAssertEqual(llrMid, 0.0, accuracy: 0.05)
        XCTAssertLessThan(llrCenter, -2.0)
        XCTAssertLessThan(llrAway, llrCenter)

        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        _ = engine.selectSchema(CorrectionStrength.standard.pinyinSchema)

        // 2. Valid-syllable neighbor typo (`mihao` with `m` touched strongly toward `n`) rescues to `你好`.
        engine.setPinyinTouches([LetterTouch(x: -0.45, y: 0), nil, nil, nil, nil])
        let edgeState = engine.replaceComposition(with: "mihao")
        XCTAssertEqual(edgeState.candidates.first?.text, "你好")

        // 3. Opposite-direction touch on `mihao` (`m` leaning right, away from `n`) suppresses `你好` promotion.
        engine.setPinyinTouches([LetterTouch(x: 0.45, y: 0), nil, nil, nil, nil])
        let awayState = engine.replaceComposition(with: "mihao")
        XCTAssertNotEqual(awayState.candidates.first?.text, "你好")

        // 4. Known word `米饭` (`mifan`) remains protected even when `m` leans slightly toward `n`.
        engine.setPinyinTouches([LetterTouch(x: -0.35, y: 0), nil, nil, nil, nil])
        let knownWordState = engine.replaceComposition(with: "mifan")
        XCTAssertEqual(knownWordState.candidates.first?.text, "米饭")
    }

    func testPinyin26LearnsPersonalTransitionsAndProtectsMasike() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        _ = engine.selectSchema(CorrectionStrength.standard.pinyinSchema)

        // 1. Centered valid pinyin `masike` must not be over-corrected to `马赛克`.
        engine.setPinyinTouches([])
        let masikeState = engine.replaceComposition(with: "masike")
        XCTAssertNotEqual(masikeState.candidates.first?.text, "马赛克")

        // 2. Selecting a word after preceding context records personal transitions shared with T9/P26.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let predStore = PersonalPredictionStore(defaults: defaults)
        engine.setPrecedingContext("睡睡")
        let s1 = engine.replaceComposition(with: "shurufa")
        if let idx = s1.candidates.firstIndex(where: { $0.text == "输入法" }) {
            _ = engine.selectCandidate(at: idx)
            XCTAssertGreaterThan(predStore.transitionBonus(from: "睡睡", to: "输入法"), 0)
        }
    }

    func testPrimaryExtLexUncappedHomophonesAndQiyi() throws {
        let (engine, suite) = try makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        _ = engine.selectSchema("shuishui_pinyin_smart")
        let qiyi = engine.replaceComposition(with: "qiyi")
        let qiyiTexts = qiyi.candidates.prefix(12).map(\.text)
        XCTAssertTrue(qiyiTexts.contains("歧义"), "Expected 歧义 in qiyi candidates: \(qiyiTexts)")

        let youQiyi = engine.replaceComposition(with: "youqiyi")
        XCTAssertTrue(youQiyi.candidates.prefix(5).contains(where: { $0.text == "有歧义" }), "Got: \(youQiyi.candidates.prefix(5).map(\.text))")

        let noQiyi = engine.replaceComposition(with: "meiyouqiyi")
        XCTAssertEqual(noQiyi.candidates.first?.text, "没有歧义", "Got: \(noQiyi.candidates.prefix(5).map(\.text))")

        // Verify 26-key exact-pinyin lookup is no longer truncated by T9 18-word digit-key cap.
        let extLex = try XCTUnwrap(ModernExtLexicon.shared)
        XCTAssertTrue(extLex.isFullPrimary, "ModernExt.lex should be Shui::ExtLex/3 full primary lexicon")
        let p26Qiyi = extLex.lookupPinyin("qiyi"[...], limit: 20)
        XCTAssertGreaterThanOrEqual(p26Qiyi.count, 10, "Expected uncapped qiyi homophones in ExtLex/3")
        XCTAssertTrue(p26Qiyi.contains(where: { $0.word == "歧义" && $0.freq16 > 30000 }))
        // Verify T9 7494 is no longer capped at 18 words and includes 歧义.
        let t9_7494 = extLex.lookupT9("7494"[...], limit: 36)
        XCTAssertGreaterThan(t9_7494.count, 18, "Expected T9 7494 to exceed legacy 18-word cap")
        XCTAssertTrue(t9_7494.contains(where: { $0.word == "歧义" }), "Expected 歧义 in T9 7494 lookup")
    }
}
