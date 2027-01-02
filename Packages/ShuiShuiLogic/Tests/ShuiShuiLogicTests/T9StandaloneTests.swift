import XCTest
@testable import ShuiShuiLogic

final class T9StandaloneTests: XCTestCase {
    private func session(_ input: String) -> T9PinyinSession {
        let s = T9PinyinSession()
        for ch in input {
            if ch == "'" { s.appendSegmentSeparator() }
            else { s.appendDigit(ch) }
        }
        return s
    }

    func testStandaloneFullSentenceDecoding() {
        let cases: [(pinyin: String, accepted: Set<String>)] = [
            ("ni chi fan le ma", ["你吃饭了吗"]),
            ("ni zai gan ma ne", ["你在干嘛呢"]),
            // In T9, `g` and `h` share key 4 (426 = gao/hao), so both everyday phrases are exact homophones.
            ("tai gao xiao le ba", ["太搞笑了吧", "太好笑了吧"]),
            ("mao mi hen ke ai", ["猫咪很可爱"]),
            ("wo jin tian qu bei jing", ["我今天去北京"]),
        ]
        for (pinyin, accepted) in cases {
            let s = session(T9PinyinSession.digits(for: pinyin))
            let (cands, _) = s.decodeStandaloneCandidates(enableEmoji: false)
            let top1 = cands.first?.text ?? ""
            XCTAssertTrue(accepted.contains(top1), "Failed for \(pinyin): got '\(top1)', top5=\(cands.prefix(5).map(\.text))")
            XCTAssertTrue(cands.first?.isT9StandaloneFull == true, "Expected full-span index for \(top1)")
        }
    }

    func testStandaloneIncludesPrefixWordsAndSingleCharsForPartialCommit() throws {
        let s = session(T9PinyinSession.digits(for: "ni chi fan le ma"))
        let (cands, hasMore) = s.decodeStandaloneCandidates(enableEmoji: false, limit: 24)
        XCTAssertEqual(cands.first?.text, "你吃饭了吗")
        XCTAssertTrue(hasMore, "Long input should have more candidates available for drawer pagination")
        let prefixCandidates = cands.filter(\.isT9SentencePrefix)
        XCTAssertFalse(prefixCandidates.isEmpty, "Should include prefix words and leading single chars")
        XCTAssertTrue(prefixCandidates.contains(where: { $0.text == "你" }), "Leading single char '你' should be selectable")

        let firstChar = try XCTUnwrap(prefixCandidates.first(where: { $0.text == "你" }))
        let hasRemaining = s.consumeLeadingDigits(forReading: firstChar.comment)
        XCTAssertTrue(hasRemaining)
        let (afterCommit, _) = s.decodeStandaloneCandidates(precedingContext: "你", enableEmoji: false)
        XCTAssertEqual(afterCommit.first?.text, "吃饭了吗")
    }

    func testStandaloneRare8105CharactersReachableViaPagination() {
        // Test characters that are in 8105.dict.yaml but outside Mandarin.t9's 4,093 hot alphabet.
        let rareCases: [(pinyin: String, char: String)] = [
            ("zhe", "喆"),
            ("miao", "淼"),
            ("yue", "玥"),
        ]
        for (pinyin, rareChar) in rareCases {
            let s = session(T9PinyinSession.digits(for: pinyin))
            let lock = T9SyllableCandidate(pinyin: pinyin, digits: T9PinyinSession.digits(for: pinyin), isSelected: false)
            s.selectSidebarCandidate(lock)
            let all = s.fetchStandaloneCandidates(offset: 0, limit: 300, enableEmoji: false)
            XCTAssertTrue(
                all.contains(where: { $0.text == rareChar }),
                "Expected rare 8105 char '\(rareChar)' (\(pinyin)) in standalone pool of size \(all.count)"
            )
        }
    }

    func testStandaloneEmojiAndTraditionalChineseOptions() {
        let haha = session(T9PinyinSession.digits(for: "ha ha"))
        let (withEmoji, _) = haha.decodeStandaloneCandidates(enableEmoji: true)
        XCTAssertTrue(withEmoji.contains(where: \.isT9EmojiCandidate), "Expected emoji candidate for 哈哈: \(withEmoji.map(\.text))")

        let (noEmoji, _) = haha.decodeStandaloneCandidates(enableEmoji: false)
        XCTAssertFalse(noEmoji.contains(where: \.isT9EmojiCandidate))

        let sentence = session(T9PinyinSession.digits(for: "ni chi fan le ma"))
        let (trad, _) = sentence.decodeStandaloneCandidates(enableEmoji: false, traditionalChinese: true)
        XCTAssertEqual(trad.first?.text, "你吃飯了嗎")
    }

    func testStandalonePaginationReturnsDisjointPages() {
        let s = session("64")
        let page1 = s.fetchStandaloneCandidates(offset: 0, limit: 20, enableEmoji: false)
        let page2 = s.fetchStandaloneCandidates(offset: 20, limit: 20, enableEmoji: false)
        XCTAssertEqual(page1.count, 20)
        XCTAssertFalse(page2.isEmpty)
        let set1 = Set(page1.map(\.text))
        let set2 = Set(page2.map(\.text))
        XCTAssertTrue(set1.isDisjoint(with: set2), "Paginated candidate slices should not overlap")
    }

    func testStandaloneT9InitialFallbackConsumesOnlyFirstDigit() throws {
        // "7942" has no leading exact syllable in byDigits (7=pqrs, 9=wxyz), so single chars use initial fallback.
        let s = session("7942")
        let (candidates, _) = s.decodeStandaloneCandidates(enableEmoji: false)
        let firstSingle = try XCTUnwrap(candidates.first(where: { $0.text.count == 1 && $0.isT9SentencePrefix }))
        let hasRemaining = s.consumeLeadingDigits(forReading: firstSingle.comment)
        XCTAssertTrue(hasRemaining, "Selecting first initial-fallback char must keep remaining digits")
        XCTAssertEqual(s.fullDigitString, "942")
    }

    func testStandalonePinyin26InitialPrefixKeepsRemainingCode() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        let engine = StandaloneChineseEngine(preferences: prefs)
        engine.startIfNeeded()
        _ = engine.selectSchema("shuishui_pinyin_smart")

        let initial = engine.replaceComposition(with: "jttq")
        let expanded = engine.fetchCandidates(offset: 0, limit: 40)
        let singleChar = try XCTUnwrap(expanded.first(where: { $0.text.count == 1 }))
        XCTAssertTrue(initial.isComposing)

        let afterFirst = engine.selectCandidate(at: singleChar.index)
        XCTAssertTrue(afterFirst.isComposing, "Selecting first initial char on 'jttq' must keep 'ttq' composing")
        XCTAssertNil(afterFirst.committedText)
        XCTAssertTrue(afterFirst.preedit.contains(singleChar.text))
        XCTAssertTrue(afterFirst.preedit.contains("ttq"))
    }

    func testUnpinnedPreferencePreservedOnBackspaceAndClearedOnNewDigit() throws {
        let s = session("64")
        let miOption = try XCTUnwrap(s.sidebarCandidates().first(where: { $0.pinyin == "mi" }))
        s.selectSidebarCandidate(miOption)
        XCTAssertEqual(s.lockedSegments.first?.pinyin, "mi")

        // Backspace unpins `mi` back to `64`, remembering temporary preference `mi`.
        XCTAssertTrue(s.backspace())
        XCTAssertTrue(s.lockedSegments.isEmpty)
        XCTAssertEqual(s.unlockedInput, "64")
        XCTAssertEqual(s.unpinnedPreference?.pinyin, "mi")

        let (candsAfterUnpin, _) = s.decodeStandaloneCandidates(enableEmoji: false)
        XCTAssertEqual(candsAfterUnpin.first?.comment, "mi", "Unpinned preference should keep 'mi' at top instead of snapping back to 'ni'")
        XCTAssertEqual(s.sidebarCandidates(from: candsAfterUnpin).first?.pinyin, "mi")

        // Typing a new digit clears the temporary unpinned preference.
        XCTAssertTrue(s.appendDigit("4"))
        XCTAssertNil(s.unpinnedPreference)
    }

    func testHighAmbiguitySpanExpandedChoiceLimit() throws {
        let model = try XCTUnwrap(T9SentenceDecoder.shared)
        // `7426` maps to multiple full syllables (qian/shan/piao/qiao/rao/shao...).
        let sylCount = model.digitSyllableCount["7426"] ?? 0
        XCTAssertGreaterThanOrEqual(sylCount, 3, "Expected high-ambiguity syllable count for 7426, got \(sylCount)")
        let graph = model.edges(locks: [], digits: "7426", allowInitials: false)
        let spanEdge = try XCTUnwrap(graph[0].first(where: { $0.end == 4 }))
        let expanded = T9SentenceDecoder.expandedChoiceLimit(base: 24, edge: spanEdge, exactPinyinMode: false)
        XCTAssertGreaterThan(expanded, 24, "High-ambiguity T9 edge should scale choice limit above base 24")

        // `8847426` = `tui piao` -> `退票`
        let s = session("8847426")
        let (cands, _) = s.decodeStandaloneCandidates(enableEmoji: false)
        XCTAssertTrue(cands.prefix(3).contains(where: { $0.text == "退票" }), "Expected '退票' in top 3, got \(cands.prefix(5).map(\.text))")
    }

    func testWordLevelTrailingPrefixCompletionWithoutHijackingExactSentence() {
        // Incomplete mid-syllable input `6442` (`ni ha`) should surface word-level prefix completion `你好`.
        let partial = session("6442")
        let (partialCands, _) = partial.decodeStandaloneCandidates(enableEmoji: false)
        XCTAssertTrue(partialCands.prefix(6).contains(where: { $0.text == "你好" }), "Expected '你好' via word-level prefix completion for 6442, got \(partialCands.prefix(6).map(\.text))")

        // Exact full-syllable sentence `8847426` (`tui piao`) must keep exact sentence top-1 without prefix hijacking.
        let exact = session("8847426")
        let (exactCands, _) = exact.decodeStandaloneCandidates(enableEmoji: false)
        XCTAssertEqual(exactCands.first?.text, "退票", "Exact trailing full syllable must not be hijacked, got \(exactCands.prefix(5).map(\.text))")
    }

    func testT9AbbreviationModePersistenceAndTrailingInitialOnly() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.t9AbbreviationMode, .mixed)
        prefs.t9AbbreviationMode = .trailingOnly
        XCTAssertEqual(prefs.t9AbbreviationMode, .trailingOnly)
        prefs.t9AbbreviationMode = .fullOnly
        XCTAssertEqual(prefs.t9AbbreviationMode, .fullOnly)

        let model = try XCTUnwrap(T9SentenceDecoder.shared)
        // `965468` = `wo jin t` -> trailing initial only allows initial edge strictly at index 5 (last digit).
        let trailingGraph = model.edges(locks: [], digits: "965468", allowInitials: true, trailingInitialOnly: true)
        for idx in 0..<5 {
            XCTAssertFalse(trailingGraph[idx].contains(where: \.isInitial), "Mid-sentence index \(idx) must not have initial edge in trailingOnly mode")
        }
        XCTAssertTrue(trailingGraph[5].contains(where: \.isInitial), "Final digit must allow initial edge in trailingOnly mode")

        let s = session("965468")
        let raw = [Candidate(index: 0, text: "我进", comment: "wo jin")]
        let merged = s.mergingMixedAbbreviationCandidates(into: raw, trailingInitialOnly: true)
        XCTAssertTrue(merged.prefix(3).contains(where: { $0.text == "我今天" }), "Expected '我今天' in trailingOnly mode for 965468, got \(merged.prefix(5).map(\.text))")
    }

    func testT9AndFullPinyinShareLearnedVocabularyByPinyinKey() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        let sharedStore = T9PersonalFrequencyStore(defaults: defaults, saveDebounceInterval: 0)

        // 1. Learn a personal phrase in T9 (`74847426` / `shui shan` -> `水杉`).
        sharedStore.recordSelection(
            digits: T9PinyinSession.digits(for: "shui shan"),
            text: "水杉",
            reading: "shui shan",
            wasCorrection: true
        )
        XCTAssertEqual(sharedStore.learnedEntries(forPinyin: "shuishan").first?.text, "水杉")

        // 2. Switch to 26-key Full Pinyin (`StandaloneChineseEngine`): typing `shuishan` surfaces `水杉` at #1.
        let engine = StandaloneChineseEngine(preferences: prefs, personalFreqStore: sharedStore)
        engine.startIfNeeded()
        _ = engine.selectSchema("shuishui_pinyin_smart")
        let state = engine.replaceComposition(with: "shuishan")
        XCTAssertEqual(state.candidates.first?.text, "水杉", "T9-learned phrase must surface in 26-key full pinyin: \(state.candidates.prefix(5).map(\.text))")

        // 3. Reverse direction: learn a phrase in 26-key full pinyin and verify T9 receives it.
        let p26State = engine.replaceComposition(with: "qingshan")
        let targetIdx = try XCTUnwrap(p26State.candidates.firstIndex(where: { $0.text == "青山" }))
        _ = engine.selectCandidate(at: p26State.candidates[targetIdx].index)
        let t9Digits = T9PinyinSession.digits(for: "qing shan")
        XCTAssertTrue(
            sharedStore.learnedEntries(forDigits: t9Digits).contains(where: { $0.text == "青山" }),
            "26-key full-pinyin selection must be shared back into T9 personal store"
        )
    }
}
