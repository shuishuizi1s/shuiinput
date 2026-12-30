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
        let cases: [(pinyin: String, expected: String)] = [
            ("ni chi fan le ma", "你吃饭了吗"),
            ("ni zai gan ma ne", "你在干嘛呢"),
            ("tai gao xiao le ba", "太搞笑了吧"),
            ("mao mi hen ke ai", "猫咪很可爱"),
            ("wo jin tian qu bei jing", "我今天去北京"),
        ]
        for (pinyin, expected) in cases {
            let s = session(T9PinyinSession.digits(for: pinyin))
            let (cands, _) = s.decodeStandaloneCandidates(enableEmoji: false)
            XCTAssertEqual(cands.first?.text, expected, "Failed for \(pinyin): \(cands.prefix(5).map(\.text))")
            XCTAssertTrue(cands.first?.isT9StandaloneFull == true, "Expected full-span index for \(expected)")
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
}
