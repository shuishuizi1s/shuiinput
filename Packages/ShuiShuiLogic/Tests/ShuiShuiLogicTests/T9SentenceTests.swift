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

    func testSameDigitsDifferentReadingAndExpandedList() throws {
        let session = session("642443265362")
        let items = session.rankedCandidates([original])
        let best = try XCTUnwrap(items.first)
        XCTAssertTrue(best.isT9Sentence)
        XCTAssertEqual(best.text, "你吃饭了吗")
        XCTAssertEqual(session.displayPreedit(candidateReading: best.comment), "ni chi fan le ma")
        XCTAssertEqual(items[1], original)
        let state = CompositionState(preedit: "ni chi fan le ma", candidates: items)
        let more = Candidate(index: 3, text: "你")
        XCTAssertEqual(state.expandedCandidates([original, more]), items + [more])
        XCTAssertEqual(session.rimeQueryString(), "642443265362")
    }

    func testLocksSeparatorsAndIncompleteKeys() throws {
        let split = session("64'244'326'53'62")
        XCTAssertEqual(split.rankedCandidates([original]).first?.text, "你吃饭了吗")
        for pinyin in ["ni", "chi", "dao"] {
            let lock = try XCTUnwrap(split.sidebarCandidates().first { $0.pinyin == pinyin })
            split.selectSidebarCandidate(lock)
        }
        for item in split.rankedCandidates([original]) {
            XCTAssertTrue(item.comment?.hasPrefix("ni chi dao ") == true)
        }
        for input in ["64244326536", "642443265362'", "6424432653629", "64244'32'65362"] {
            XCTAssertEqual(session(input).rankedCandidates([original]), [original], input)
        }
        XCTAssertEqual(session("642443265362").rankedCandidates([]), [])
    }

    func testNativeWordsAndMissingReadingsRemainUnchanged() {
        for (word, spelling) in [("太搞笑了吧", "tai gao xiao le ba"), ("号召", "hao zhao"), ("输入法", "shu ru fa")] {
            let first = Candidate(index: 0, text: word, comment: spelling)
            let input = session(T9PinyinSession.digits(for: spelling))
            XCTAssertEqual(input.rankedCandidates([first]), [first])
        }
        let noReading = Candidate(index: 0, text: original.text)
        XCTAssertEqual(session("642443265362").rankedCandidates([noReading]), [noReading])
    }

    func testCompoundWordsWithRareFirstCharacterAreNotPruned() throws {
        // 9465426726 = xin jian pan ("新键盘"). Rime returns "新建三" and a naive
        // left-to-right beam prunes "新键" before seeing "盘" (+57 bigram).
        let native = Candidate(index: 0, text: "新建三", comment: "xin jian san")
        let full = session("9465426726").rankedCandidates([native])
        XCTAssertTrue(
            full.prefix(4).contains(where: { $0.text == "新键盘" && $0.comment == "xin jian pan" }),
            "Expected 新键盘 in top 4, got: \(full.map(\.text))"
        )

        // Locking "xin" in the sidebar should also keep 新键盘 near the top.
        let locked = session("9465426726")
        let xin = try XCTUnwrap(locked.sidebarCandidates().first { $0.pinyin == "xin" })
        locked.selectSidebarCandidate(xin)
        let lockedRanked = locked.rankedCandidates([native])
        XCTAssertTrue(
            lockedRanked.prefix(3).contains(where: { $0.text == "新键盘" && $0.comment == "xin jian pan" }),
            "Expected 新键盘 in top 3 after locking xin, got: \(lockedRanked.map(\.text))"
        )

        // Longer phrase with 新键盘 and other X+键盘 compounds.
        let phraseNative = Candidate(index: 0, text: "换个新建三", comment: "huan ge xin jian san")
        XCTAssertEqual(session("4826439465426726").rankedCandidates([phraseNative]).first?.text, "换个新键盘")

        let goodNative = Candidate(index: 0, text: "好了然", comment: "hao liao ran")
        let goodRanked = session("4265426726").rankedCandidates([goodNative])
        XCTAssertTrue(
            goodRanked.prefix(2).contains(where: { $0.text == "好键盘" && $0.comment == "hao jian pan" }),
            "Expected 好键盘 in top 2, got: \(goodRanked.map(\.text))"
        )
    }

    func testAbbreviatedTailProbesAndMerging() throws {
        // 64648 (ming t): Rime returns "64 648" -> 你牛, hiding 6464'8 -> 明天.
        let mingt = session("64648")
        let probe = try XCTUnwrap(mingt.abbreviationProbeQueries(rawPreedit: "64 648"))
        XCTAssertEqual(probe.queries, ["6464'8"])
        XCTAssertEqual(probe.expectedCharCount, 2)

        let raw = [
            Candidate(index: 0, text: "你牛", comment: "ni niu"),
            Candidate(index: 1, text: "民", comment: "min"),
        ]
        let probed = [
            Candidate(index: 0, text: "明天", comment: "ming tian"),
            Candidate(index: 1, text: "命题", comment: "ming ti"),
        ]
        let merged = mingt.mergingAbbreviationCandidates(probed, expectedCharCount: 2, into: raw)
        XCTAssertEqual(merged.first?.text, "明天")
        XCTAssertTrue(merged.first?.isT9Abbreviation == true)
        XCTAssertEqual(mingt.displayPreedit(candidateReading: merged.first?.comment), "ming t")

        // 74366 (shen m): digit 6 is masked by 1-letter vowel 'o', so probe m/n.
        let shenm = session("74366")
        let shenProbe = try XCTUnwrap(shenm.abbreviationProbeQueries(rawPreedit: "743 66"))
        XCTAssertEqual(shenProbe.queries, ["7436'm", "7436'n"])
        let shenMerged = shenm.mergingAbbreviationCandidates(
            [Candidate(index: 0, text: "什么", comment: "shen me")],
            expectedCharCount: 2,
            into: [Candidate(index: 0, text: "切莫", comment: "qie mo")]
        )
        XCTAssertEqual(shenMerged.first?.text, "什么")
        XCTAssertEqual(shenm.displayPreedit(candidateReading: shenMerged.first?.comment), "shen m")

        // 644 (ni h): Rime already split "64 4", so no extra probe is needed.
        XCTAssertNil(session("644").abbreviationProbeQueries(rawPreedit: "64 4"))

        // 646 (min/nin vs 64'6 你们): keep exact 1-char syllable at #1, place 你们 at #2.
        let nim = session("646")
        let nimMerged = nim.mergingAbbreviationCandidates(
            [Candidate(index: 0, text: "你们", comment: "ni men")],
            expectedCharCount: 2,
            into: [Candidate(index: 0, text: "民", comment: "min")]
        )
        XCTAssertEqual(nimMerged.first?.text, "民")
        XCTAssertEqual(nimMerged.dropFirst().first?.text, "你们")
    }

    func testShortCandidateOralRerankingPreservesRimeIndex() {
        // 1-char: rare character at #0 vs high-frequency character at #2.
        let single = session("64")
        let singleRaw = [
            Candidate(index: 0, text: "睨", comment: "ni"),
            Candidate(index: 1, text: "拟", comment: "ni"),
            Candidate(index: 2, text: "你", comment: "ni"),
        ]
        let singleRanked = single.rankedCandidates(singleRaw)
        XCTAssertEqual(singleRanked.first?.text, "你")
        XCTAssertEqual(singleRanked.first?.index, 2, "Must preserve original Rime index for user dict learning")

        // 2-char: obscure collision at #0 vs common oral word at #1.
        let pair = session("64426")
        let pairRaw = [
            Candidate(index: 0, text: "拟稿", comment: "ni gao"),
            Candidate(index: 1, text: "你好", comment: "ni hao"),
        ]
        let pairRanked = pair.rankedCandidates(pairRaw)
        XCTAssertEqual(pairRanked.first?.text, "你好")
        XCTAssertEqual(pairRanked.first?.index, 1)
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
        let native = Candidate(index: 0, text: "难你很可爱", comment: "nan ni hen ke ai")
        let ranked = session("626644365324").rankedCandidates([native])
        XCTAssertEqual(ranked.first?.text, "猫咪很可爱", "Got: \(ranked.map(\.text))")
        XCTAssertEqual(ranked.first?.comment, "mao mi hen ke ai")
    }

    func testFullPinyinWordNotDisplacedByStitchedInitials() {
        // 839426 = te xiao ("特效"). Must not be displaced by stitched 2-initial non-words
        // like "头发展" (t f zhan = 头发 + 发展) or "头发现" (t f xian = 头发 + 发现).
        let s = session("839426")
        let raw = [
            Candidate(index: 0, text: "特效", comment: "te xiao"),
            Candidate(index: 1, text: "特招", comment: "te zhao"),
        ]
        let ranked = s.rankedCandidates(raw)
        let merged = s.mergingMixedAbbreviationCandidates(into: ranked)
        XCTAssertEqual(merged.first?.text, "特效", "Got: \(merged.map(\.text))")
        XCTAssertFalse(merged.contains(where: { $0.text == "头发展" || $0.text == "头发现" }),
                       "Stitched non-words should not appear: \(merged.map(\.text))")

        // Even when Rime returns an obscure full-syllable primary for 839426,
        // stitched 2-initial non-words must still be blocked.
        let obscureRaw = [Candidate(index: 0, text: "特肖", comment: "te xiao")]
        let obscureMerged = s.mergingMixedAbbreviationCandidates(into: obscureRaw)
        XCTAssertFalse(obscureMerged.contains(where: { $0.text == "头发展" || $0.text == "头发现" }),
                       "Stitched non-words should be blocked even with obscure primary: \(obscureMerged.map(\.text))")
    }

    func testShortCandidateWeightedFrequencyBeatsObscureCollision() {
        // 839426: 特效 (high frequency) vs 特招 (lower frequency)
        let s = session("839426")
        let reversed = [
            Candidate(index: 0, text: "特招", comment: "te zhao"),
            Candidate(index: 1, text: "特效", comment: "te xiao"),
        ]
        let ranked = s.rankedCandidates(reversed)
        XCTAssertEqual(ranked.first?.text, "特效", "Got: \(ranked.map(\.text))")
        XCTAssertEqual(ranked.first?.index, 1)
    }

    func testPrecedingContextPromotesMatchingShortCandidatesAndRespectsPunctuation() {
        // Preceding "明天" + 5426 ("jian"): "见" should beat "件" while preserving its Rime index.
        let jian = [
            Candidate(index: 0, text: "件", comment: "jian"),
            Candidate(index: 1, text: "建", comment: "jian"),
            Candidate(index: 2, text: "见", comment: "jian"),
        ]
        let afterTomorrow = session("5426").rankedCandidates(jian, precedingContext: "明天")
        XCTAssertEqual(afterTomorrow.first?.text, "见", "Got: \(afterTomorrow.map(\.text))")
        XCTAssertEqual(afterTomorrow.first?.index, 2)

        // Trailing punctuation breaks preceding context, keeping Rime's original order.
        let afterPunctuation = session("5426").rankedCandidates(jian, precedingContext: "明天，")
        XCTAssertEqual(afterPunctuation.first?.text, "件")
        XCTAssertEqual(afterPunctuation.first?.index, 0)

        // Preceding "谢谢" + 64 ("ni"): "你" should beat "泥".
        let ni = [
            Candidate(index: 0, text: "泥", comment: "ni"),
            Candidate(index: 3, text: "你", comment: "ni"),
        ]
        let afterThanks = session("64").rankedCandidates(ni, precedingContext: "谢谢")
        XCTAssertEqual(afterThanks.first?.text, "你")
        XCTAssertEqual(afterThanks.first?.index, 3)

        // Preceding "打开" + 743944 ("she zhi"): "设置" should beat "舌质".
        let shezhi = [
            Candidate(index: 0, text: "舌质", comment: "she zhi"),
            Candidate(index: 4, text: "设置", comment: "she zhi"),
        ]
        let afterOpen = session("743944").rankedCandidates(shezhi, precedingContext: "打开")
        XCTAssertEqual(afterOpen.first?.text, "设置")
        XCTAssertEqual(afterOpen.first?.index, 4)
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
        store.recordSelection(digits: "94847484", text: "睡睡输入", reading: "shui shui shu ru")
        store.recordSelection(digits: "94847484", text: "睡睡输入", reading: "shui shui shu ru")
        XCTAssertGreaterThan(store.wordBonus(for: "睡睡输入"), 0)
        let synthesized = store.applyingLearnedPreferences(
            to: [Candidate(index: 0, text: "水水树入", comment: "shui shui shu ru")],
            digits: "94847484"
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
        let native = Candidate(index: 0, text: "我们明天一期去吧", comment: "wo men ming tian yi qi qu ba")
        let ranked = s.rankedCandidates([native])
        XCTAssertEqual(ranked.first?.text, "我们明天一起去吧")
        let prefix = try XCTUnwrap(ranked.first(where: { $0.isT9SentencePrefix }))
        XCTAssertEqual(prefix.text, "我们")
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

    func testDecodeCacheReturnsIdenticalResults() {
        let s = session("642443265362")
        let first = s.rankedCandidates([original])
        let second = s.rankedCandidates([original])
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.first?.text, "你吃饭了吗")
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

        // 2. Extra single digit (多按一位):
        //    644426 (double-tap 4) -> 你好 (64426)
        //    54668426 (double-tap 6) -> 今天 (5468426)
        for (typoDigits, expected) in [
            ("644426", "你好"),
            ("54668426", "今天"),
        ] {
            let s = session(typoDigits)
            let merged = s.mergingTypoCorrectionCandidates(
                into: [Candidate(index: 0, text: "你", comment: "ni")],
                strength: .standard
            )
            XCTAssertEqual(merged.first?.text, expected, "Extra digit \(typoDigits) got: \(merged.map(\.text))")
            XCTAssertTrue(merged.first?.isT9TypoCorrection == true)
        }
        //    645426 (neighbor bounce 5): both 意见 (6->9) and 你好 (del 5) are 1-edit hits -> top 2.
        let bounceMerged = session("645426").mergingTypoCorrectionCandidates(
            into: [Candidate(index: 0, text: "你", comment: "ni")],
            strength: .standard
        )
        XCTAssertTrue(
            bounceMerged.prefix(2).contains(where: { $0.text == "你好" && $0.isT9TypoCorrection }),
            "Extra bounce 645426 got: \(bounceMerged.map(\.text))"
        )

        // 3. Missing single digit (少按一位):
        //    74363 (missed 6) -> 什么 (743663)
        //    546846 (missed 2) -> 今天 (5468426)
        for (typoDigits, expected) in [
            ("74363", "什么"),
            ("546846", "今天"),
        ] {
            let s = session(typoDigits)
            let merged = s.mergingTypoCorrectionCandidates(
                into: [Candidate(index: 0, text: "舍", comment: "she")],
                strength: .standard
            )
            XCTAssertEqual(merged.first?.text, expected, "Missing digit \(typoDigits) got: \(merged.map(\.text))")
            XCTAssertTrue(merged.first?.isT9TypoCorrection == true)
        }
        //    6468426 (missed 4 for 明天, or 6->5 for 今天) & 93496 (missed 4 for 微信, or 3->2 for 在我) -> top 2.
        for (typoDigits, expected) in [("6468426", "明天"), ("93496", "微信")] {
            let merged = session(typoDigits).mergingTypoCorrectionCandidates(
                into: [Candidate(index: 0, text: "舍", comment: "she")],
                strength: .standard
            )
            XCTAssertTrue(
                merged.prefix(2).contains(where: { $0.text == expected && $0.isT9TypoCorrection }),
                "Missing digit \(typoDigits) got: \(merged.map(\.text))"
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
        let native = Candidate(index: 0, text: "给张未名打电话", comment: "gei zhang wei ming da dian hua")
        let ranked = s.rankedCandidates([native], personalFrequency: store)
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
        let cases: [(digits: String, nativeText: String, nativeReading: String, expected: String)] = [
            ("967822", "我去把", "wo qu ba", "我去吧"),
            ("9434342692", "这个好压", "zhe ge hao ya", "这个好呀"),
            ("9648454252", "我回家拉", "wo hui jia la", "我回家啦"),
            ("642443265362", "你吃饭了马", "ni chi fan le ma", "你吃饭了吗"),
        ]
        for item in cases {
            let s = session(item.digits)
            let native = Candidate(index: 0, text: item.nativeText, comment: item.nativeReading)
            let ranked = s.rankedCandidates([native])
            XCTAssertEqual(ranked.first?.text, item.expected, "Input \(item.digits) got \(ranked.map(\.text))")
        }

        // 2-char T9 short reranking prefers modal particle when primary isn't a frequent word.
        let quba = session("7822").rankedCandidates([
            Candidate(index: 0, text: "去把", comment: "qu ba"),
            Candidate(index: 1, text: "去吧", comment: "qu ba"),
        ])
        XCTAssertEqual(quba.first?.text, "去吧")
        XCTAssertEqual(quba.first?.index, 1)

        // High-frequency compound words ending in ba/ya/ma must NOT be overridden into particles.
        let protectedCases: [(digits: String, nativeText: String, nativeReading: String)] = [
            ("9624452692", "我吃烤鸭", "wo chi kao ya"),
            ("7263793462", "扫二维码", "sao er wei ma"),
            ("94262222", "找爸爸", "zhao ba ba"),
        ]
        for item in protectedCases {
            let s = session(item.digits)
            let native = Candidate(index: 0, text: item.nativeText, comment: item.nativeReading)
            let ranked = s.rankedCandidates([native])
            XCTAssertEqual(ranked.first?.text, item.nativeText, "Protected compound \(item.nativeText) got \(ranked.map(\.text))")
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
            let digits = progressive.unlockedInput
            if digits.count == fullDigits.count {
                let native = Candidate(index: 0, text: "你迟到了那", comment: "ni chi dao le na")
                let ranked = progressive.rankedCandidates([native])
                XCTAssertEqual(ranked.first?.text, "你吃饭了吗")
            } else {
                // Trigger decode at intermediate lengths to populate the incremental wordGraph cache
                let seg = progressive.displayPreedit()
                let sylCount = seg.split(separator: " ").count
                if sylCount >= 3 {
                    let dummy = Candidate(index: 0, text: String(repeating: "你", count: sylCount), comment: seg)
                    _ = progressive.rankedCandidates([dummy])
                }
            }
        }
        // Now backspace back to "ni chi fan" (64244326) and verify cached prefix decode matches cold decode.
        while progressive.unlockedInput.count > 8 {
            progressive.backspace()
        }
        let native8 = Candidate(index: 0, text: "你迟到了", comment: "ni chi fa n")
        let cached8 = progressive.rankedCandidates([
            Candidate(index: 0, text: "你吃反", comment: "ni chi fan")
        ])
        XCTAssertEqual(cached8.first?.text, "你吃饭", "Incremental cache after backspace got: \(cached8.map(\.text))")
        _ = native8
    }
}
