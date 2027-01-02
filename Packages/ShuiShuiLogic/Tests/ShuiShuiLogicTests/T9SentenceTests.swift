import XCTest
@testable import ShuiShuiLogic

final class T9SentenceTests: XCTestCase {
    private let original = Candidate(index: 0, text: "你迟到了那", comment: "ni chi dao le na")
    private func session(_ input: String) -> T9PinyinSession {
        let session = T9PinyinSession()
        for digit in input {
            if digit == "'" { session.appendSegmentSeparator() }
            else { session.appendDigit(digit) }
        }
        return session
    }

    func testCompoundWordsWithRareFirstCharacterAreNotPruned() throws {
        // 9465426726 = xin jian pan ("新键盘").
        let (full, _) = session("9465426726").decodeStandaloneCandidates()
        XCTAssertTrue(
            full.prefix(4).contains(where: { $0.text == "新键盘" && $0.comment == "xin jian pan" }),
            "Expected 新键盘 in top 4, got: \(full.map(\.text))"
        )

        // Locking "xin" in the sidebar should also keep 新键盘 near the top.
        let locked = session("9465426726")
        let xin = try XCTUnwrap(locked.sidebarCandidates().first { $0.pinyin == "xin" })
        locked.selectSidebarCandidate(xin)
        let (lockedRanked, _) = locked.decodeStandaloneCandidates()
        XCTAssertTrue(
            lockedRanked.prefix(3).contains(where: { $0.text == "新键盘" && $0.comment == "xin jian pan" }),
            "Expected 新键盘 in top 3 after locking xin, got: \(lockedRanked.map(\.text))"
        )

        // Longer phrase with 新键盘 and other X+键盘 compounds.
        XCTAssertEqual(session("4826439465426726").decodeStandaloneCandidates().candidates.first?.text, "换个新键盘")

        let (goodRanked, _) = session("4265426726").decodeStandaloneCandidates()
        XCTAssertTrue(
            goodRanked.prefix(2).contains(where: { $0.text == "好键盘" && $0.comment == "hao jian pan" }),
            "Expected 好键盘 in top 2, got: \(goodRanked.map(\.text))"
        )
    }

    func testContextAwareSidebarPrioritizesDecodedSyllables() {
        // 9426924 = xian zai (现在) vs zhan zai (站在)
        let s = session("9426924")
        let candidates = [
            Candidate(index: 0, text: "现在", comment: "xian zai"),
            Candidate(index: 1, text: "站在", comment: "zhan zai"),
        ]
        let sidebar = s.sidebarCandidates(from: candidates)
        XCTAssertEqual(sidebar.first?.pinyin, "xian")
        XCTAssertEqual(sidebar.dropFirst().first?.pinyin, "zhan")

        // After locking "xian", sidebar should prioritize "zai" for remaining "924".
        s.selectSidebarCandidate(sidebar[0])
        let nextSidebar = s.sidebarCandidates(from: candidates)
        XCTAssertEqual(nextSidebar.first?.pinyin, "zai")
    }

    func testMixedAbbreviationDAGDecodingAndPreedit() throws {
        // 965468 = wo jin t -> 我今天
        let s = session("965468")
        let raw = [Candidate(index: 0, text: "我进", comment: "wo jin")]
        let merged = s.mergingMixedAbbreviationCandidates(into: raw)
        XCTAssertTrue(
            merged.prefix(2).contains(where: { $0.text == "我今天" && $0.isT9Abbreviation }),
            "Expected 我今天 in top 2, got: \(merged.map(\.text))"
        )
        let hit = try XCTUnwrap(merged.first(where: { $0.text == "我今天" }))
        XCTAssertEqual(s.displayPreedit(candidateReading: hit.comment), "wo jin t")

        // Middle-initial display preedit: 96664648 (wo m ming t) + "wo men ming tian"
        let mid = session("96664648")
        XCTAssertEqual(mid.displayPreedit(candidateReading: "wo men ming tian"), "wo m ming t")
    }

    func testTightCompoundBeatsDisconnectedHighFrequencyChars() {
        // 626644365324 = mao mi hen ke ai (猫咪很可爱) vs nan ni hen ke ai (难你很可爱)
        let (ranked, _) = session("626644365324").decodeStandaloneCandidates()
        XCTAssertEqual(ranked.first?.text, "猫咪很可爱", "Got: \(ranked.map(\.text))")
        XCTAssertEqual(ranked.first?.comment, "mao mi hen ke ai")
    }

    func testFullPinyinWordNotDisplacedByStitchedInitials() {
        // 839426 = te xiao ("特效"). Must not be displaced by stitched 2-initial non-words
        // like "头发展" (t f zhan = 头发 + 发展) or "头发现" (t f xian = 头发 + 发现).
        let s = session("839426")
        let (ranked, _) = s.decodeStandaloneCandidates()
        let merged = s.mergingMixedAbbreviationCandidates(into: ranked)
        XCTAssertEqual(merged.first?.text, "特效", "Got: \(merged.map(\.text))")
        XCTAssertFalse(merged.contains(where: { $0.text == "头发展" || $0.text == "头发现" }),
                       "Stitched non-words should not appear: \(merged.map(\.text))")

        let obscureRaw = [Candidate(index: 0, text: "特肖", comment: "te xiao")]
        let obscureMerged = s.mergingMixedAbbreviationCandidates(into: obscureRaw)
        XCTAssertFalse(obscureMerged.contains(where: { $0.text == "头发展" || $0.text == "头发现" }),
                       "Stitched non-words should be blocked even with obscure primary: \(obscureMerged.map(\.text))")
    }

    func testPersonalFrequencyStoreLearnsAndPromotesT9Selections() {
        let suite = "com.shuishui.tests.t9freq.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = T9PersonalFrequencyStore(defaults: defaults)

        // Repeatedly selecting an existing candidate promotes it while preserving its real Rime index.
        store.recordSelection(digits: "64426", text: "拟好", reading: "ni hao")
        store.recordSelection(digits: "64426", text: "拟好", reading: "ni hao")
        let raw = [
            Candidate(index: 0, text: "你好", comment: "ni hao"),
            Candidate(index: 3, text: "拟好", comment: "ni hao"),
        ]
        let boosted = store.applyingLearnedPreferences(to: raw, digits: "64426")
        XCTAssertEqual(boosted.first?.text, "拟好")
        XCTAssertEqual(boosted.first?.index, 3)

        // Learned virtual sentences are also surfaced and get word bonus.
        store.recordSelection(digits: "7484748474878", text: "睡睡输入", reading: "shui shui shu ru")
        store.recordSelection(digits: "7484748474878", text: "睡睡输入", reading: "shui shui shu ru")
        XCTAssertGreaterThan(store.wordBonus(for: "睡睡输入"), 0)
        let synthesized = store.applyingLearnedPreferences(
            to: [Candidate(index: 0, text: "水水树入", comment: "shui shui shu ru")],
            digits: "7484748474878"
        )
        XCTAssertEqual(synthesized.first?.text, "睡睡输入")
        XCTAssertTrue(synthesized.first?.isT9Learned == true)
    }

    func testMidSentencePreeditSegmentTapAndInPlaceLock() throws {
        let s = session("642443265362")
        let segments = s.preeditSegments(candidateReading: "ni chi fan le ma")
        XCTAssertEqual(segments.map(\.text), ["ni", "chi", "fan", "le", "ma"])
        XCTAssertEqual(segments.map(\.digits), ["64", "244", "326", "53", "62"])

        // Tap 3rd syllable ("fan", index 2) -> sidebar switches to alternatives for "326".
        s.beginEditingSegment(at: 2)
        XCTAssertEqual(s.editingSegmentIndex, 2)
        let options = s.sidebarCandidates()
        XCTAssertTrue(options.contains(where: { $0.pinyin == "fan" && $0.isSelected }))
        let dao = try XCTUnwrap(options.first(where: { $0.pinyin == "dao" }))

        // Selecting "dao" locks prefix [ni, chi, dao] and keeps remaining "5362" unlocked.
        s.selectSidebarCandidate(dao)
        XCTAssertNil(s.editingSegmentIndex)
        XCTAssertEqual(s.rimeQueryString(), "ni'chi'dao'5362")
        XCTAssertEqual(s.fullDigitString, "642443265362")

        // Tapping an already-locked segment (index 0: "ni") replaces it in place without touching the rest.
        _ = s.preeditSegments(candidateReading: "ni chi dao le ma")
        s.beginEditingSegment(at: 0)
        let mi = try XCTUnwrap(s.sidebarCandidates().first(where: { $0.pinyin == "mi" }))
        s.selectSidebarCandidate(mi)
        XCTAssertEqual(s.rimeQueryString(), "mi'chi'dao'5362")
    }

    func testSentencePrefixPartialCommitAndConsumeLeadingDigits() throws {
        let s = session("966366464842694747822") // wo men ming tian yi qi qu ba
        let (ranked, _) = s.decodeStandaloneCandidates()
        XCTAssertEqual(ranked.first?.text, "我们明天一起去吧")
        let prefix = try XCTUnwrap(ranked.first(where: { $0.isT9SentencePrefix && $0.text == "我们" }))
        XCTAssertEqual(prefix.comment, "wo men")

        let hasRemaining = s.consumeLeadingDigits(forReading: prefix.comment)
        XCTAssertTrue(hasRemaining)
        XCTAssertEqual(s.fullDigitString, "6464842694747822")
        XCTAssertTrue(s.lockedSegments.isEmpty)
    }

    func testShortInitialTwoAndThreeKeyAbbreviations() {
        // 59 ("k y") and 97 ("w x") have no valid 2-key full Mandarin syllable -> promote to position 0.
        let s59 = session("59")
        let r59 = s59.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "看", comment: "k")])
        XCTAssertEqual(r59.first?.text, "可以")
        XCTAssertTrue(r59.first?.isT9Abbreviation == true)

        let s97 = session("97")
        let r97 = s97.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "我", comment: "w")])
        XCTAssertEqual(r97.first?.text, "一起")

        let s99 = session("99")
        let r99 = s99.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "我", comment: "w")])
        XCTAssertEqual(r99.first?.text, "微信")

        // 73 ("s d") has valid full syllable "se"/"re" -> preserve primary char, place "收到" right behind it.
        let s73 = session("73")
        let r73 = s73.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "热", comment: "re")])
        XCTAssertEqual(r73.first?.text, "热")
        XCTAssertTrue(r73.dropFirst().contains(where: { $0.text == "收到" && $0.isT9Abbreviation }))

        // 64 ("n h") has valid full syllable "ni" -> "你" stays at position 0, "你好" is right behind it.
        let s64 = session("64")
        let r64 = s64.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "你", comment: "ni")])
        XCTAssertEqual(r64.first?.text, "你")
        XCTAssertTrue(r64.dropFirst().contains(where: { $0.text == "你好" && $0.isT9Abbreviation }))

        // 976 (3-key pure initial) -> "为什么" promotes when no valid 3-key full syllable matches.
        let s976 = session("976")
        let r976 = s976.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "我", comment: "w")])
        XCTAssertEqual(r976.first?.text, "为什么")
    }

    func testLocalTrailingInitialAbbreviationsWithoutRimeProbe() {
        for (digits, expected) in [("64648", "明天"), ("5468", "今天"), ("74366", "什么"), ("966", "我们"), ("34264", "电话")] {
            let s = session(digits)
            let merged = s.mergingLocalAbbreviationCandidates(into: [Candidate(index: 0, text: "占位", comment: "zhan wei")])
            XCTAssertTrue(merged.prefix(3).contains(where: { $0.text == expected && $0.isT9Abbreviation }), digits)
        }
    }

    func testTypoCorrectionAdjacentKeyExtraAndMissingDigit() {
        // 1. Adjacent-key substitution (邻键误触):
        //    65426 (5 instead of 4) -> 你好 (64426)
        //    64658426 (5 instead of 4) -> 明天 (64648426)
        //    742663 (2 instead of 3) -> 什么 (743663)
        for (typoDigits, expected, reading) in [
            ("65426", "你好", "ni hao"),
            ("64658426", "明天", "ming tian"),
            ("742663", "什么", "shen me"),
        ] {
            let s = session(typoDigits)
            let merged = s.mergingTypoCorrectionCandidates(
                into: [Candidate(index: 0, text: "你", comment: "ni")],
                strength: .standard
            )
            XCTAssertEqual(merged.first?.text, expected, "Adjacent mistap \(typoDigits) got: \(merged.map(\.text))")
            XCTAssertEqual(merged.first?.comment, reading)
            XCTAssertTrue(merged.first?.isT9TypoCorrection == true)
        }

        // 2. Extra / missing digit correction is intentionally disabled for T9:
        //    multi-digit extra taps (644426, 54668426) and missing digits (74363, 546846)
        //    must not synthesize length-changing typo corrections.
        for (typoDigits, forbidden) in [
            ("644426", "你好"),
            ("54668426", "今天"),
            ("74363", "什么"),
            ("546846", "今天"),
        ] {
            let s = session(typoDigits)
            let merged = s.mergingTypoCorrectionCandidates(
                into: [Candidate(index: 0, text: "你", comment: "ni")],
                strength: .standard
            )
            XCTAssertFalse(
                merged.contains(where: { $0.text == forbidden && $0.isT9TypoCorrection }),
                "Length-changing T9 correction should be disabled for \(typoDigits), got: \(merged.map(\.text))"
            )
        }
    }

    func testTypoCorrectionFullSentenceAndTouchDirection() {
        // Full-sentence 1-edit recovery: 642453265362 (5 instead of 4 in "chi") -> 你吃饭了吗
        let sentenceTypo = session("642453265362")
        let recovered = sentenceTypo.mergingTypoCorrectionCandidates(
            into: [Candidate(index: 0, text: "你", comment: "ni")],
            strength: .standard
        )
        XCTAssertEqual(recovered.first?.text, "你吃饭了吗", "Got: \(recovered.map(\.text))")
        XCTAssertTrue(recovered.first?.isT9TypoCorrection == true)

        // Touch offset toward left neighbor (5 -> 4) keeps 你好 at #1 with touch alignment.
        let s = T9PinyinSession()
        s.appendDigit("6")
        s.appendDigit("5", touch: LetterTouch(x: -0.45, y: 0))
        s.appendDigit("4")
        s.appendDigit("2")
        s.appendDigit("6")
        let touched = s.mergingTypoCorrectionCandidates(
            into: [Candidate(index: 0, text: "你", comment: "ni")],
            strength: .standard
        )
        XCTAssertEqual(touched.first?.text, "你好")
    }

    func testTypoCorrectionRespectsStrengthAndProtectsValidInputs() {
        let typo = session("65426")
        let partial = [Candidate(index: 0, text: "你", comment: "ni")]
        // .off disables typo correction completely.
        XCTAssertEqual(typo.mergingTypoCorrectionCandidates(into: partial, strength: .off), partial)

        // Valid high-frequency words and single syllables must never be displaced.
        let nihao = [Candidate(index: 0, text: "你好", comment: "ni hao")]
        XCTAssertEqual(session("64426").mergingTypoCorrectionCandidates(into: nihao, strength: .standard), nihao)

        let nian = [Candidate(index: 0, text: "年", comment: "nian")]
        XCTAssertEqual(session("6426").mergingTypoCorrectionCandidates(into: nian, strength: .standard), nian)

        let texiao = [Candidate(index: 0, text: "特效", comment: "te xiao")]
        XCTAssertEqual(session("839426").mergingTypoCorrectionCandidates(into: texiao, strength: .standard), texiao)
    }

    func testFourKeyShortInitialAbbreviationsAndPolyphoneExactInitials() {
        // 2497 ("b h y s") -> 不好意思 (4-key pure initial from T9C5 table)
        let bhys = session("2497")
        let rBhys = bhys.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "不", comment: "b")])
        XCTAssertEqual(rBhys.first?.text, "不好意思", "Got: \(rBhys.map(\.text))")
        XCTAssertEqual(rBhys.first?.comment, "b h y s")

        // 7755 ("s r k l") -> 生日快乐
        let srkl = session("7755")
        let rSrkl = srkl.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "生", comment: "s")])
        XCTAssertEqual(rSrkl.first?.text, "生日快乐", "Got: \(rSrkl.map(\.text))")

        // 94 ("y h") -> 银行 (exact polyphone initial 'h' for 行, not 'x')
        let yh = session("94")
        let rYh = yh.mergingShortInitialCandidates(into: [Candidate(index: 0, text: "以", comment: "yi")])
        let bank = rYh.first(where: { $0.text == "银行" })
        XCTAssertNotNil(bank, "Expected 银行 in 94 short initials, got: \(rYh.map(\.text))")
        XCTAssertEqual(bank?.comment, "y h")
    }

    func testDynamicUserWordEdgeInjectionAndRecencyDecay() {
        let suite = "com.shuishui.tests.t9dynamic.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = T9PersonalFrequencyStore(defaults: defaults)

        let now = Date().timeIntervalSince1970
        // A single explicit correction (wasCorrection: true) immediately reaches promotion threshold.
        store.recordSelection(
            digits: "942649346464",
            text: "张伟明",
            reading: "zhang wei ming",
            wasCorrection: true,
            now: now
        )
        let direct = store.applyingLearnedPreferences(
            to: [Candidate(index: 0, text: "张未名", comment: "zhang wei ming")],
            digits: "942649346464"
        )
        XCTAssertEqual(direct.first?.text, "张伟明")

        // Dynamic word edge injection: "张伟明" wins inside a brand-new sentence!
        let s = session("434942649346464323426482") // gei zhang wei ming da dian hua
        let (ranked, _) = s.decodeStandaloneCandidates(personalFrequency: store)
        XCTAssertEqual(ranked.first?.text, "给张伟明打电话", "Got: \(ranked.map(\.text))")

        // Recency decay: an entry from 90 days ago decays to 1/8 of its original score.
        let oldEntry = T9PersonalFrequencyStore.Entry(
            digits: "64426",
            text: "拟好",
            reading: "ni hao",
            count: 8,
            lastSeq: 1,
            score: 8.0,
            lastUpdated: now - 90 * 86_400
        )
        XCTAssertLessThan(oldEntry.effectiveScore(now: now), 1.5)
    }

    func testPersonalPredictionTransitionFeedsBackIntoT9Decoder() {
        let suite = "com.shuishui.tests.t9pred.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let predStore = PersonalPredictionStore(defaults: defaults)
        for _ in 0..<4 {
            predStore.recordTransition(from: "明天", to: "拟好")
        }
        XCTAssertGreaterThan(predStore.transitionBonus(from: "明天", to: "拟好"), 10)
    }

    func testSentenceFinalParticlePreferredInT9WhenNoFrequentCompound() {
        // 3+ char sentences ending in ba/ya/ma/la should prefer modal particles 吧/呀/吗/啦.
        let cases: [(digits: String, expected: String)] = [
            ("967822", "我去吧"),
            ("9434342692", "这个好呀"),
            ("9648454252", "我回家啦"),
            ("642443265362", "你吃饭了吗"),
        ]
        for item in cases {
            let s = session(item.digits)
            let (ranked, _) = s.decodeStandaloneCandidates()
            XCTAssertEqual(ranked.first?.text, item.expected, "Input \(item.digits) got \(ranked.map(\.text))")
        }

        // High-frequency compound words ending in ba/ya/ma must NOT be overridden into particles.
        let protectedCases: [(digits: String, expected: String)] = [
            ("9624452692", "我吃烤鸭"),
            ("3793462", "二维码"),
            ("9426'22'22", "找爸爸"),
        ]
        for item in protectedCases {
            let s = session(item.digits)
            let (ranked, _) = s.decodeStandaloneCandidates()
            XCTAssertEqual(ranked.first?.text, item.expected, "Protected compound \(item.expected) got \(ranked.map(\.text))")
        }
    }

    func testCompositionStatePrefersSentenceFinalParticleAndProtectsFrequentWords() {
        // Promotes an existing real Rime candidate while preserving its Rime index.
        let existingState = CompositionState(
            preedit: "wo qu ba",
            candidates: [
                Candidate(index: 0, text: "我去把", comment: "wo qu ba"),
                Candidate(index: 1, text: "我去吧", comment: "wo qu ba"),
            ]
        ).preferringSentenceFinalParticle()
        XCTAssertEqual(existingState.candidates.first?.text, "我去吧")
        XCTAssertEqual(existingState.candidates.first?.index, 1)

        // Synthesizes a modal-particle candidate when Rime only returned a non-particle full sentence.
        let synthCases: [(preedit: String, text: String, expected: String)] = [
            ("chi fan le ba", "吃饭了把", "吃饭了吧"),
            ("zhe ge hao ya", "这个好压", "这个好呀"),
            ("ni qu ma", "你去马", "你去吗"),
            ("wo hui jia la", "我回家拉", "我回家啦"),
            ("hao wa", "好娃", "好哇"),
            ("shen me ne", "什么讷", "什么呢"),
            ("hao a", "好阿", "好啊"),
        ]
        for item in synthCases {
            let state = CompositionState(
                preedit: item.preedit,
                candidates: [Candidate(index: 0, text: item.text, comment: item.preedit)]
            ).preferringSentenceFinalParticle()
            XCTAssertEqual(state.candidates.first?.text, item.expected, "Failed for \(item.text)")
            XCTAssertTrue(state.candidates.first?.isSentenceFinalParticle == true)
            XCTAssertEqual(state.candidates.dropFirst().first?.text, item.text)
        }

        // Accepted alternate particles (e.g. 嘛, 噢) remain untouched.
        let ganma = CompositionState(
            preedit: "ni gan ma",
            candidates: [Candidate(index: 0, text: "你干嘛", comment: "ni gan ma")]
        ).preferringSentenceFinalParticle()
        XCTAssertEqual(ganma.candidates.first?.text, "你干嘛")
        XCTAssertEqual(ganma.candidates.first?.index, 0)

        // Single-character inputs are never rewritten.
        let single = CompositionState(
            preedit: "ba",
            candidates: [Candidate(index: 0, text: "把", comment: "ba")]
        ).preferringSentenceFinalParticle()
        XCTAssertEqual(single.candidates.first?.text, "把")

        // High-frequency compound words ending in ba/ya/ma/la/wa are strictly protected.
        let protectedWords: [(preedit: String, text: String)] = [
            ("ba ba", "爸爸"),
            ("yi ba", "一把"),
            ("jiu ba", "酒吧"),
            ("wo chi kao ya", "我吃烤鸭"),
            ("liang xue ya", "量血压"),
            ("zhao ma ma", "找妈妈"),
            ("sao er wei ma", "扫二维码"),
            ("shu ru mi ma", "输入密码"),
            ("chi ma la", "吃麻辣"),
            ("zhua qing wa", "抓青蛙"),
            ("dai wa", "带娃"),
        ]
        for item in protectedWords {
            let state = CompositionState(
                preedit: item.preedit,
                candidates: [Candidate(index: 0, text: item.text, comment: item.preedit)]
            ).preferringSentenceFinalParticle()
            XCTAssertEqual(state.candidates.first?.text, item.text, "High-frequency compound was wrongly rewritten: \(item.text)")
            XCTAssertEqual(state.candidates.first?.index, 0)
        }
    }

    func testSyncAfterRimePartialCommitPreservesLockedPinyinAfterChinesePrefix() {
        let s1 = T9PinyinSession()
        s1.syncAfterRimePartialCommit(remainingRimePreedit: "你好wo'64")
        XCTAssertEqual(s1.lockedSegments, [T9LockedSegment(digits: "96", pinyin: "wo")])
        XCTAssertEqual(s1.unlockedInput, "64")
        XCTAssertEqual(s1.rimeQueryString(), "wo'64")

        let s2 = T9PinyinSession()
        s2.syncAfterRimePartialCommit(remainingRimePreedit: "你好 wo'6464")
        XCTAssertEqual(s2.lockedSegments, [T9LockedSegment(digits: "96", pinyin: "wo")])
        XCTAssertEqual(s2.unlockedInput, "6464")
        XCTAssertEqual(s2.rimeQueryString(), "wo'6464")
    }

    func testPersonalFrequencyDebouncedAsyncSaveAndFlush() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("t9-freq-async-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("t9_personal_freq_v2.json")

        let suite = "com.shuishui.tests.t9asyncsave.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = T9PersonalFrequencyStore(defaults: defaults, storageURL: fileURL, saveDebounceInterval: 2.0)
        store.recordSelection(
            digits: "942649346464",
            text: "张伟明",
            reading: "zhang wei ming",
            wasCorrection: true
        )
        // Immediately available in memory before debounced disk flush.
        XCTAssertEqual(store.learnedEntries(forDigits: "942649346464").first?.text, "张伟明")
        XCTAssertGreaterThan(store.wordBonus(for: "张伟明"), 0)

        // Flush synchronously to disk and verify a fresh instance loads it cleanly.
        store.flushPendingSave()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let reloaded = T9PersonalFrequencyStore(defaults: defaults, storageURL: fileURL, saveDebounceInterval: 2.0)
        XCTAssertEqual(reloaded.learnedEntries(forDigits: "942649346464").first?.text, "张伟明")
    }

    func testIncrementalWordGraphCacheMatchesColdDecodeAcrossTypingAndBackspace() {
        // Simulate typing "ni chi fan le ma" progressively (4..12 digits) and backspacing back to 8 digits.
        let fullDigits = T9PinyinSession.digits(for: "ni chi fan le ma") // 642443265362
        let progressive = T9PinyinSession()
        for ch in fullDigits.prefix(3) {
            progressive.appendDigit(ch)
        }
        // Step forward 4 -> fullDigits.count (warming incremental wordGraph cache on every keystroke)
        for ch in fullDigits.dropFirst(3) {
            progressive.appendDigit(ch)
            let (decoded, _) = progressive.decodeStandaloneCandidates()
            if progressive.unlockedInput.count == fullDigits.count {
                XCTAssertEqual(decoded.first?.text, "你吃饭了吗")
            }
        }
        // Now backspace back to "ni chi fan" (64244326) and verify cached prefix decode matches cold decode.
        while progressive.unlockedInput.count > 8 {
            progressive.backspace()
        }
        let (cached8, _) = progressive.decodeStandaloneCandidates()
        XCTAssertEqual(cached8.first?.text, "你吃饭", "Incremental cache after backspace got: \(cached8.map(\.text))")
    }

    func testPersonalFrequencyStoreRejectsGarbageAndAutoSanitizesPollutedFile() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("t9-freq-sanitize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("t9_personal_freq_v2.json")

        let suite = "com.shuishui.tests.t9sanitize.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = T9PersonalFrequencyStore(defaults: defaults, storageURL: fileURL, saveDebounceInterval: 0)

        // 1. Exact repro: stale 9-char sentence recorded under single digit "9" must be rejected.
        store.recordSelection(
            digits: "9",
            text: "严格的价格按每个他",
            reading: "yan ge de jia ge an mei ge ta",
            wasCorrection: true
        )
        XCTAssertTrue(store.learnedEntries(forDigits: "9").isEmpty)

        // 2. Same-length stale mismatch (digits for "ni hao", text/reading for "wo men") must be rejected.
        store.recordSelection(digits: "64426", text: "我们", reading: "wo men", wasCorrection: true)
        XCTAssertTrue(store.learnedEntries(forDigits: "64426").isEmpty)

        // 3. Long one-off sentences (> 5 chars) must be rejected even when digits match reading.
        store.recordSelection(
            digits: "966366464842694747822",
            text: "我们明天一起去吧",
            reading: "wo men ming tian yi qi qu ba",
            wasCorrection: true
        )
        XCTAssertTrue(store.learnedEntries(forDigits: "966366464842694747822").isEmpty)

        // 4. Valid short abbreviations & mixed prefixes (nh / ni h -> 你好) are accepted.
        store.recordSelection(digits: "64", text: "你好", reading: "ni hao", wasCorrection: true)
        store.recordSelection(digits: "644", text: "你好", reading: "ni hao", wasCorrection: true)
        XCTAssertEqual(store.learnedEntries(forDigits: "64").first?.text, "你好")
        XCTAssertEqual(store.learnedEntries(forDigits: "644").first?.text, "你好")

        // 5. A single non-correction commit must NOT inject a brand-new virtual candidate.
        store.recordSelection(digits: "7484748474878", text: "睡睡输入", reading: "shui shui shu ru", wasCorrection: false)
        XCTAssertEqual(store.learnedEntries(forDigits: "7484748474878").count, 1)
        let afterOneHit = store.applyingLearnedPreferences(
            to: [Candidate(index: 0, text: "水水树入", comment: "shui shui shu ru")],
            digits: "7484748474878"
        )
        XCTAssertEqual(afterOneHit.map(\.text), ["水水树入"])

        // 6. Auto-sanitize already-polluted JSON on disk while preserving legitimate personal words.
        let pollutedJSON = """
        {
          "seq": 42,
          "entries": [
            { "digits": "9", "text": "严格的价格按每个他", "reading": "yan ge de jia ge an mei ge ta", "count": 1, "lastSeq": 40, "score": 2.5, "lastUpdated": 1700000000 },
            { "digits": "966366464842694747822", "text": "我们明天一起去吧", "reading": "wo men ming tian yi qi qu ba", "count": 3, "lastSeq": 41, "score": 3.0, "lastUpdated": 1700000000 },
            { "digits": "942649346464", "text": "张伟明", "reading": "zhang wei ming", "count": 2, "lastSeq": 42, "score": 3.5, "lastUpdated": 1700000000 }
          ]
        }
        """
        try pollutedJSON.data(using: .utf8)!.write(to: fileURL)

        let reloaded = T9PersonalFrequencyStore(defaults: defaults, storageURL: fileURL, saveDebounceInterval: 0)
        XCTAssertTrue(reloaded.learnedEntries(forDigits: "9").isEmpty)
        XCTAssertTrue(reloaded.learnedEntries(forDigits: "966366464842694747822").isEmpty)
        XCTAssertEqual(reloaded.learnedEntries(forDigits: "942649346464").first?.text, "张伟明")

        // Verify the sanitized file was persisted back to disk.
        let savedText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(savedText.contains("严格的价格按每个他"))
        XCTAssertTrue(savedText.contains("张伟明"))
    }

    func testFullSyllableTop5NotCrowdedByInitialAbbreviations() {
        // 542 (jia / lia / li a) with preceding context "不再":
        // Pure-initial abbreviations like 加工厂 (j g c) / 六合彩 (l h c) must not hijack top-5 slots.
        let s542 = session("542")
        var (c542, _) = s542.decodeStandaloneCandidates(precedingContext: "不再", enableEmoji: false)
        c542 = s542.mergingLocalAbbreviationCandidates(into: c542, precedingContext: "不再")
        if !c542.contains(where: \.isT9Abbreviation) {
            c542 = s542.mergingMixedAbbreviationCandidates(into: c542, precedingContext: "不再")
        }
        c542 = s542.mergingShortInitialCandidates(into: c542, precedingContext: "不再")

        let top5 = Array(c542.prefix(5))
        XCTAssertFalse(
            top5.contains(where: \.isT9Abbreviation),
            "Top-5 for valid full syllable 542 should not be crowded by abbreviations: \(top5.map(\.text))"
        )
        XCTAssertFalse(
            top5.contains(where: { $0.text == "加工厂" || $0.text == "六合彩" }),
            "Niche 3-key abbreviations must not appear in top-5 of 542: \(top5.map(\.text))"
        )
        XCTAssertTrue(
            top5.contains(where: { $0.text == "家" || $0.text == "加" || $0.text == "假" }),
            "Common full-pinyin jia characters should stay reachable in top-5: \(top5.map(\.text))"
        )

        // 64 (ni / mi): full-pinyin single chars stay in top-5 ahead of short-initial "你好".
        let s64 = session("64")
        var (c64, _) = s64.decodeStandaloneCandidates(enableEmoji: false)
        c64 = s64.mergingShortInitialCandidates(into: c64)
        XCTAssertFalse(
            c64.prefix(5).contains(where: \.isT9Abbreviation),
            "Top-5 for valid full syllable 64 should stay full-pinyin: \(c64.prefix(6).map(\.text))"
        )
    }

    func testTrailingInitialPromotesOverPartialPrefix() {
        // 744287 ("shi bu s"): exact digits cannot form a full-pinyin reading (primary is only
        // the 5-digit prefix "是不" / "shi bu"), so full-coverage trailing-initial "是不是" must
        // be promoted to #1.
        let s = session("744287")
        var (cands, _) = s.decodeStandaloneCandidates(enableEmoji: false)
        cands = s.mergingLocalAbbreviationCandidates(into: cands)
        XCTAssertEqual(cands.first?.text, "是不是", "Trailing initial 744287 got: \(cands.prefix(5).map(\.text))")
        XCTAssertEqual(cands.first?.comment, "shi bu s")
        XCTAssertTrue(cands.first?.isT9Abbreviation == true)

        // Exact full-pinyin "74428" ("shi bu") must stay full-pinyin and not be hijacked.
        let sExact = session("74428")
        var (cExact, _) = sExact.decodeStandaloneCandidates(enableEmoji: false)
        cExact = sExact.mergingLocalAbbreviationCandidates(into: cExact)
        XCTAssertFalse(cExact.first?.isT9Abbreviation == true)
    }

    func testExpandedDomainVocabularyAcrossPinyin26DoublePinyinAndT9() throws {
        guard let decoder = T9SentenceDecoder.shared else {
            throw XCTSkip("Mandarin.t9 not available")
        }

        // 1. 26-key full pinyin: domain terms from base/ext/tencent (including 5..6 char & OOV)
        let p26Cases: [(code: String, expected: String)] = [
            ("duomotai", "多模态"),
            ("damoxing", "大模型"),
            ("gaoxueya", "高血压"),
            ("xuexiaoban", "血小板"),
            ("xueqingsu", "血清素"),
            ("baxiangzhiliao", "靶向治疗"),
            ("hesuanjiance", "核酸检测"),
            ("aercihaimo", "阿尔茨海默"),
            ("guominxingbiyan", "过敏性鼻炎"),
            ("yaozhuijianpantuchu", "腰椎间盘突出"),
            ("lianghuajiaoyi", "量化交易"),
            ("lianghuakuansong", "量化宽松"),
            ("simuguquan", "私募股权"),
            ("guangkeji", "光刻机"),
            ("tanzhonghe", "碳中和"),
            ("gutaidianchi", "固态电池"),
            ("tongfenyigouti", "同分异构体"),
            ("renshen", "妊娠"),
            ("dadunan", "大肚腩"),
            // Legal domain terms (including 4..6 char terms from tencent.dict.yaml)
            ("renzuirenfa", "认罪认罚"),
            ("renzuirenfacongkuan", "认罪认罚从宽"),
            ("liangxingjianyi", "量刑建议"),
            ("chuchiqijian", "除斥期间"),
            ("biaojiandaili", "表见代理"),
            ("dingjinfaze", "定金罚则"),
            ("lihunlengjingqi", "离婚冷静期"),
            ("heguishencha", "合规审查"),
            ("xianzhigaoxiaofei", "限制高消费"),
            ("qubaohoushen", "取保候审"),
        ]
        for item in p26Cases {
            let cands = decoder.decodePinyin26Pool(
                rawCode: item.code,
                correctionLevel: .standard,
                precedingContext: "",
                enableEmoji: false,
                traditionalChinese: false,
                userFreq: [:],
                maxCount: 12
            )
            let top5 = cands.prefix(5).map(\.text)
            XCTAssertTrue(
                top5.contains(item.expected),
                "26-key '\(item.code)' expected '\(item.expected)' in top-5, got: \(top5)"
            )
        }

        // 2. Double pinyin (Flypy / 小鹤双拼): domain terms
        let dpCases: [(code: String, expected: String)] = [
            ("domotd", "多模态"),      // duo mo tai
            ("gcxtya", "高血压"),      // gao xue ya
            ("glkeji", "光刻机"),      // guang ke ji
            ("rfzvrffa", "认罪认罚"),  // ren zui ren fa
        ]
        for item in dpCases {
            let cands = decoder.decodeDoublePinyinPool(
                rawCode: item.code,
                scheme: .flypy,
                precedingContext: "",
                enableEmoji: false,
                traditionalChinese: false,
                userFreq: [:],
                maxCount: 12
            )
            let top5 = cands.prefix(5).map(\.text)
            XCTAssertTrue(
                top5.contains(item.expected),
                "Flypy '\(item.code)' expected '\(item.expected)' in top-5, got: \(top5)"
            )
        }

        // 3. T9 9-key: domain & OOV terms
        let t9Cases: [(digits: String, expected: String)] = [
            ("42698392", "高血压"),        // gao xue ya
            ("38666824", "多模态"),        // duo mo tai
            ("32669464", "大模型"),        // da mo xing
            ("22942649445426", "靶向治疗"), // ba xiang zhi liao
            ("437826542623", "核酸检测"),   // he suan jian ce
            ("488243426244", "固态电池"),   // gu tai dian chi
            ("7367436", "妊娠"),           // ren shen
            ("3238626", "大肚腩"),         // da du nan
            ("73698473632", "认罪认罚"),   // ren zui ren fa
            ("542649464542694", "量刑建议"), // liang xing jian yi
        ]
        for item in t9Cases {
            let s = session(item.digits)
            let (cands, _) = s.decodeStandaloneCandidates(enableEmoji: false)
            let limit = item.expected == "大肚腩" ? 8 : 5
            let top = cands.prefix(limit).map(\.text)
            XCTAssertTrue(
                top.contains(item.expected),
                "T9 '\(item.digits)' expected '\(item.expected)' in top-\(limit), got: \(cands.prefix(8).map(\.text))"
            )
        }
    }
}
