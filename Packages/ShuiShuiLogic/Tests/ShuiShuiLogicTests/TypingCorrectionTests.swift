import XCTest
@testable import ShuiShuiLogic

final class TypingCorrectionTests: XCTestCase {
    func testPinyinUsesOnlyRealRimeIndicesAndKeepsRawPreedit() {
        let items = [Candidate(index: 0, text: "你是", comment: "ni shi"),
                     Candidate(index: 1, text: "你还", comment: "ni hai"),
                     Candidate(index: 2, text: "你好", comment: "ni hao")]
        let raw = CompositionState(preedit: "ni jao", candidates: items, hasMoreCandidates: true)
        let state = raw.correctingPinyin(strength: .standard, touches: [])
        XCTAssertEqual(state.preedit, raw.preedit)
        XCTAssertEqual(state.correctionReading, "ni hao")
        XCTAssertEqual(state.candidates.map(\.index), [2, 0, 1])
        XCTAssertTrue(state.hasMoreCandidates)
        XCTAssertEqual(state.expandedCandidates(items + [Candidate(index: 3, text: "拟")]).map(\.index), [2, 0, 1, 3])
        XCTAssertEqual(state.expandedCandidates([]), state.candidates)
        XCTAssertEqual(raw.correctingPinyin(strength: .off, touches: []), raw)
        XCTAssertEqual(raw.correctingPinyin(strength: .conservative, touches: []), raw)
    }

    func testPinyinTouchBiasAndExactInputProtection() {
        let items = [Candidate(index: 0, text: "你搞", comment: "ni gao"),
                     Candidate(index: 1, text: "你好", comment: "ni hao")]
        let touch: [LetterTouch?] = [nil, nil, LetterTouch(x: 0.45, y: 0), nil, nil]
        let valid = CompositionState(preedit: "ni gao", candidates: items)
        XCTAssertEqual(valid.correctingPinyin(strength: .enhanced, touches: touch), valid)
        let abbr = CompositionState(preedit: "zhong g", candidates: [Candidate(index: 0, text: "中国", comment: "zhong guo")])
        XCTAssertNil(abbr.correctionReading)
        XCTAssertEqual(abbr.correctingPinyin(strength: .enhanced, touches: []), abbr)
        let ambiguous = CompositionState(preedit: "ni yao", candidates: items)
        let towardH: [LetterTouch?] = [nil, nil, LetterTouch(x: 0.4, y: 0.4), nil, nil]
        XCTAssertEqual(ambiguous.correctingPinyin(strength: .standard, touches: towardH).candidates.first?.text, "你好")
    }

    func testSymSpellIndexAndContext() throws {
        let spell = try XCTUnwrap(SymSpell.english)
        for (word, expected) in [("teh", "the"), ("keybaord", "keyboard"), ("tomorow", "tomorrow"),
                                 ("lettter", "letter"), ("wprk", "work"), ("recieve", "receive")] {
            XCTAssertTrue(spell.lookup(word, maxEditDistance: 1).contains { $0.term == expected }, word)
        }
        XCTAssertEqual(spell.lookup("world", maxEditDistance: 1).first?.distance, 0)
        XCTAssertGreaterThan(spell.frequency(after: "hello", of: "world"), 0)
        XCTAssertEqual(spell.frequency(after: "hello", of: "xyz"), 0)
        XCTAssertTrue(spell.lookup("keybaordd", maxEditDistance: 2).contains { $0.term == "keyboard" })
    }

    private let doc = UUID()
    private func typing(_ word: String) -> EnglishCorrectionSession {
        var session = EnglishCorrectionSession()
        for ch in word { session.record(letter: String(ch), in: doc) }
        return session
    }

    func testEnglishAtBoundariesAndImmediateUndo() {
        for (word, correct) in [("Teh", "The"), ("wrold", "world"), ("hellp", "hello"),
                                ("jellp", "jello"), ("keybaord", "keyboard"), ("lettter", "letter"),
                                ("missng", "missing"), ("wprk", "work")] {
            for delimiter in [" ", ".", "\n"] {
                var session = typing(word)
                let edit = session.finish(delimiter: delimiter, before: "Go " + word, after: nil, in: doc) { _ in [correct] }
                guard let edit else { XCTFail(word); continue }
                let result = String(word.dropLast(edit.deleteCount)) + edit.insertion
                XCTAssertEqual(result, correct + delimiter)
                guard let undo = session.backspace(before: "Go " + result, in: doc) else { XCTFail(word); continue }
                XCTAssertEqual(String(result.dropLast(undo.deleteCount)) + undo.insertion, word)
                XCTAssertNil(session.finish(delimiter: " ", before: word, after: nil, in: doc) { _ in [correct] })
            }
        }
    }

    func testEnglishUsesPreviousWordAndTouchDirection() {
        func result(_ prefix: String, _ touch: LetterTouch? = nil) -> String {
            var session = typing("hell")
            session.record(letter: "p", in: doc, touch: touch)
            let word = "hellp"
            guard let edit = session.finish(delimiter: " ", before: prefix + word, after: nil, in: doc,
                                            guessesIfMisspelled: { _ in ["hello", "hella", "hells", "help"] })
            else { return word }
            return String(word.dropLast(edit.deleteCount)) + edit.insertion
        }
        XCTAssertEqual(result("say "), "hello ")
        XCTAssertEqual(result("please "), "help ")
        XCTAssertEqual(result("please\n"), "hello ")
        XCTAssertEqual(result("", LetterTouch(x: -0.48, y: 0)), "hello ")
        XCTAssertEqual(result("", LetterTouch(x: 0.48, y: 0)), "help ")
    }

    func testEnglishStrengthAndDictionaryProtection() {
        var off = typing("teh")
        XCTAssertNil(off.finish(delimiter: " ", before: "teh", after: nil, in: doc, strength: .off) { _ in
            XCTFail("The checker should be skipped when off")
            return ["the"]
        })
        var cautious = typing("wprk")
        XCTAssertNil(cautious.finish(delimiter: " ", before: "wprk", after: nil, in: doc, strength: .conservative) { _ in ["work"] })
        var valid = typing("world")
        XCTAssertNil(valid.finish(delimiter: " ", before: "world", after: nil, in: doc, strength: .enhanced) { _ in ["word"] })
        var strong = typing("keybaordd")
        let edit = strong.finish(delimiter: " ", before: "keybaordd", after: nil, in: doc, strength: .enhanced) { _ in ["keyboard"] }
        XCTAssertEqual(edit.map { String("keybaordd".dropLast($0.deleteCount)) + $0.insertion }, "keyboard ")
    }

    func testOrdinaryWordBoundariesSkipDocumentReadsAndSystemSpellCheck() {
        func unexpectedRead() -> String? {
            XCTFail("No correction is possible for this input")
            return nil
        }
        for word in ["", "a", "World", "keyboard"] {
            for delimiter in [" ", ".", ","] {
                var session = typing(word)
                let edit = session.finish(delimiter: delimiter, before: unexpectedRead(),
                                          after: unexpectedRead(), in: doc) { _ in
                    XCTFail("Unexpected spell check for \(word)")
                    return nil
                }
                XCTAssertNil(edit)
            }
        }
    }

    func testEnglishTypoAfterManualEdit() {
        var session = typing("teq")
        XCTAssertNil(session.backspace(before: "teq", in: doc))
        session.record(letter: "h", in: doc)
        let edit = session.finish(delimiter: " ", before: "teh", after: nil, in: doc) { _ in ["the"] }
        XCTAssertEqual(edit?.deleteCount, 2)
        XCTAssertEqual(edit?.insertion, "he ")
    }

    func testEnglishLeavesValidWordsAcronymsAddressesAndOtherDocumentsAlone() {
        for prefix in ["name@", "example.", "it's_", "abc", "/", "#", "42", "'"] {
            var session = typing("teh")
            XCTAssertNil(session.finish(delimiter: " ", before: prefix + "teh", after: nil, in: doc) { _ in ["the"] })
        }
        for word in ["iOS", "TEH", "ok", "HeLlo"] {
            var session = typing(word)
            XCTAssertNil(session.finish(delimiter: " ", before: word, after: nil, in: doc) { _ in XCTFail(); return [] })
        }
        var valid = typing("jello")
        XCTAssertNil(valid.finish(delimiter: " ", before: "jello", after: nil, in: doc) { _ in nil })
        var different = typing("teh")
        XCTAssertNil(different.finish(delimiter: " ", before: "teh", after: nil, in: UUID()) { _ in ["the"] })
        var middle = typing("teh")
        XCTAssertNil(middle.finish(delimiter: " ", before: "teh", after: "re", in: doc) { _ in ["the"] })
        var changed = typing("teh")
        XCTAssertNotNil(changed.finish(delimiter: " ", before: "teh", after: nil, in: doc) { _ in ["the"] })
        XCTAssertNil(changed.backspace(before: "other ", in: doc))
    }

    func testSlideRequiresIntentAndDoesNotStealFlickOrFunctionKeys() {
        let engine = HitTestBiasEngine()
        let keys = [KeyHitRect(id: "qwerty.a", x: 0, y: 0, width: 30, height: 44),
                    KeyHitRect(id: "qwerty.s", x: 35, y: 0, width: 30, height: 44),
                    KeyHitRect(id: "fn.delete", x: 70, y: 0, width: 42, height: 44)]
        for x in [32.0, 36, 85] {
            XCTAssertNil(engine.slideTarget(from: "qwerty.a", atX: x, y: 22, in: keys))
        }
        XCTAssertEqual(engine.slideTarget(from: "qwerty.a", atX: 50, y: 22, in: keys), "qwerty.s")
        XCTAssertNil(engine.slideTarget(from: "fn.delete", atX: 50, y: 22, in: keys))
        let gesture = TouchGestureStateMachine()
        let a = KeyGestureKind.character(primary: "a", flickUp: "@")
        let s = KeyGestureKind.character(primary: "s", flickUp: "#")
        _ = gesture.begin(kind: a, x: 32, y: 22)
        XCTAssertEqual(gesture.retargetLetter(to: s, x: 39, y: 22), .none)
        XCTAssertEqual(gesture.retargetLetter(to: s, x: 50, y: 22), .showPopup(label: "s", isFlick: false))
        XCTAssertEqual(gesture.move(x: 50, y: 2), .showPopup(label: "#", isFlick: true))
        XCTAssertEqual(gesture.retargetLetter(to: a, x: 10, y: 0), .none)
        XCTAssertEqual(gesture.end(), .commitFlick("#"))
    }

    func testIndependentCorrectionPreferences() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PreferencesStore(defaults: defaults)
        XCTAssertEqual(preferences.pinyinCorrectionStrength, .standard)
        defaults.set(false, forKey: "ss.pinyinAutocorrection")
        XCTAssertEqual(preferences.pinyinCorrectionStrength, .off)
        preferences.pinyinCorrectionStrength = .enhanced
        XCTAssertEqual(PreferencesStore(defaults: defaults).pinyinCorrectionStrength, .enhanced)
        XCTAssertEqual(preferences.englishCorrectionStrength, .standard)
    }

    func testT9TouchCorrectionPreferenceDefaultsOffAndGatesStrength() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PreferencesStore(defaults: defaults)

        XCTAssertFalse(preferences.enableT9TouchCorrection)
        XCTAssertEqual(preferences.effectiveT9CorrectionStrength, .off)

        preferences.enableT9TouchCorrection = true
        XCTAssertTrue(PreferencesStore(defaults: defaults).enableT9TouchCorrection)
        XCTAssertEqual(preferences.effectiveT9CorrectionStrength, .standard)

        preferences.pinyinCorrectionStrength = .enhanced
        XCTAssertEqual(preferences.effectiveT9CorrectionStrength, .enhanced)

        preferences.pinyinCorrectionStrength = .off
        XCTAssertEqual(preferences.effectiveT9CorrectionStrength, .standard)

        preferences.enableT9TouchCorrection = false
        XCTAssertEqual(preferences.effectiveT9CorrectionStrength, .off)
    }
}
