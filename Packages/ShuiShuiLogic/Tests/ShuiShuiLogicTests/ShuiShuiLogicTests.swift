import XCTest
@testable import ShuiShuiLogic

final class ShuiShuiLogicTests: XCTestCase {

    // MARK: - InputMode Cycling & Brand Labels

    func testInputModeBrandAndCycling() {
        XCTAssertEqual(InputMode.allCases.map(\.shortTitle), ["九", "全", "英", "五"])
        XCTAssertEqual(InputMode.allCases.map { $0.nextCycled() }, [.pinyin26, .english, .wubi86, .t9])
    }

    func testInputModeRimeSchemas() {
        XCTAssertEqual(InputMode.t9.rimeSchemaID, "shuishui_t9")
        XCTAssertEqual(InputMode.pinyin26.rimeSchemaID, "shuishui_pinyin")
        XCTAssertEqual(InputMode.wubi86.rimeSchemaID, "wubi86")
        XCTAssertNil(InputMode.english.rimeSchemaID)
    }

    // MARK: - MultiTapPunctuationEngine (， -> 。 -> ？ -> ！)

    func testMultiTapPunctuationCycleAndTimeout() {
        var now: TimeInterval = 100.0
        let engine = MultiTapPunctuationEngine(timeoutInterval: 0.75, clock: { now })

        // 1st tap -> ，
        let a1 = engine.tap(precedingCharacter: "好")
        XCTAssertEqual(a1, .init(deleteBackwardCount: 0, insertText: "，", activeIndex: 0))
        XCTAssertEqual(engine.activeSymbol, "，")

        // 2nd tap within timeout -> replace ， with 。
        now += 0.2
        let a2 = engine.tap(precedingCharacter: "，")
        XCTAssertEqual(a2, .init(deleteBackwardCount: 1, insertText: "。", activeIndex: 1))

        // 3rd tap -> ？
        now += 0.2
        let a3 = engine.tap(precedingCharacter: "。")
        XCTAssertEqual(a3, .init(deleteBackwardCount: 1, insertText: "？", activeIndex: 2))

        // 4th tap -> ！
        now += 0.2
        let a4 = engine.tap(precedingCharacter: "？")
        XCTAssertEqual(a4, .init(deleteBackwardCount: 1, insertText: "！", activeIndex: 3))

        // 5th tap wraps -> ，
        now += 0.2
        let a5 = engine.tap(precedingCharacter: "！")
        XCTAssertEqual(a5, .init(deleteBackwardCount: 1, insertText: "，", activeIndex: 0))

        // After timeout -> inserts fresh ， without deleting previous
        now += 1.0
        XCTAssertNil(engine.activeSymbol)
        let a6 = engine.tap(precedingCharacter: "，")
        XCTAssertEqual(a6, .init(deleteBackwardCount: 0, insertText: "，", activeIndex: 0))
    }

    func testMultiTapResetsOnContextMismatchOrReset() {
        var now: TimeInterval = 10.0
        let engine = MultiTapPunctuationEngine(timeoutInterval: 0.75, clock: { now })

        _ = engine.tap(precedingCharacter: nil)
        now += 0.1
        // User moved cursor elsewhere so preceding char is no longer "，"
        let mismatch = engine.tap(precedingCharacter: "我")
        XCTAssertEqual(mismatch, .init(deleteBackwardCount: 0, insertText: "，", activeIndex: 0))

        engine.reset()
        now += 0.1
        let afterReset = engine.tap(precedingCharacter: "，")
        XCTAssertEqual(afterReset, .init(deleteBackwardCount: 0, insertText: "，", activeIndex: 0))
    }

    // MARK: - HitTestBiasEngine

    func testHitTestEliminatesGapsAndAppliesBias() {
        let engine = HitTestBiasEngine(maxSnapDistance: 12.0, biasBonusDistance: 3.0)
        let rects = [
            KeyHitRect(id: "a", x: 0, y: 0, width: 32, height: 42),
            KeyHitRect(id: "s", x: 38, y: 0, width: 32, height: 42), // 6pt gap between 32 and 38
        ]

        // Direct hit
        XCTAssertEqual(engine.resolveKeyID(atX: 10, y: 20, in: rects), "a")
        // Dead center of gap (x = 35): closer to "a" or biased toward "s" when preferred
        XCTAssertEqual(engine.resolveKeyID(atX: 35, y: 20, in: rects, preferredKeyIDs: ["s"]), "s")
        XCTAssertEqual(engine.resolveKeyID(atX: 35, y: 20, in: rects, preferredKeyIDs: ["a"]), "a")
        // Too far outside
        XCTAssertNil(engine.resolveKeyID(atX: 200, y: 200, in: rects))
    }

    // MARK: - TouchGestureStateMachine

    func testFlickUpPunctuationAndCancelBack() {
        let sm = TouchGestureStateMachine()
        XCTAssertEqual(sm.begin(kind: .character(primary: "q", flickUp: "，"), x: 20, y: 50), .showPopup(label: "q", isFlick: false))
        // Drag up past threshold (18pt)
        XCTAssertEqual(sm.move(x: 20, y: 28), .showPopup(label: "，", isFlick: true))
        XCTAssertEqual(sm.end(), .commitFlick("，"))

        // Drag up then back down cancels flick -> commits primary
        _ = sm.begin(kind: .character(primary: "w", flickUp: "。"), x: 20, y: 50)
        XCTAssertEqual(sm.move(x: 20, y: 28), .showPopup(label: "。", isFlick: true))
        XCTAssertEqual(sm.move(x: 20, y: 46), .showPopup(label: "w", isFlick: false))
        XCTAssertEqual(sm.end(), .commitPrimary)
    }

    func testSpacebarTrackpadAndNormalTap() {
        let sm = TouchGestureStateMachine()
        // Short tap -> normal space
        _ = sm.begin(kind: .space, x: 100, y: 20)
        XCTAssertEqual(sm.move(x: 104, y: 20), .none)
        XCTAssertEqual(sm.end(), .commitPrimary)

        // Horizontal drag -> trackpad cursor stepping, end does NOT insert space
        _ = sm.begin(kind: .space, x: 100, y: 20)
        _ = sm.move(x: 112, y: 20) // activate
        XCTAssertEqual(sm.move(x: 136, y: 20), .moveCursor(delta: 2))
        XCTAssertEqual(sm.move(x: 124, y: 20), .moveCursor(delta: -1))
        XCTAssertEqual(sm.end(), .none)
    }

    func testSpaceDriftKeepsTapUnlessCursorActuallyMoved() {
        let gesture = TouchGestureStateMachine()
        for drift in [-16.0, 13.0] {
            _ = gesture.begin(kind: .space, x: 100, y: 20)
            XCTAssertEqual(gesture.move(x: 100 + drift, y: 20), .none)
            XCTAssertEqual(gesture.move(x: 100, y: 20), .none)
            XCTAssertEqual(gesture.end(), .commitPrimary)
        }
        _ = gesture.begin(kind: .space, x: 100, y: 20)
        XCTAssertEqual(gesture.move(x: 64, y: 20), .moveCursor(delta: -2))
        XCTAssertEqual(gesture.end(), .none)
    }

    func testDeleteSwipeLeftAndAcceleratedInterval() {
        let sm = TouchGestureStateMachine()
        _ = sm.begin(kind: .delete, x: 300, y: 20)
        XCTAssertEqual(sm.move(x: 265, y: 20), .deleteClearAll)
        XCTAssertTrue(sm.isDeleteSwipeTriggered)
        XCTAssertEqual(sm.end(), .none)

        // Normal tap
        _ = sm.begin(kind: .delete, x: 300, y: 20)
        XCTAssertEqual(sm.end(), .deleteSingle)

        // Repeat acceleration check
        XCTAssertGreaterThan(TouchGestureStateMachine.deleteRepeatInterval(heldDuration: 0.2),
                             TouchGestureStateMachine.deleteRepeatInterval(heldDuration: 1.0))
        XCTAssertGreaterThan(TouchGestureStateMachine.deleteRepeatInterval(heldDuration: 1.0),
                             TouchGestureStateMachine.deleteRepeatInterval(heldDuration: 2.5))

        // Linear committed-text delete rate check
        let r0 = TouchGestureStateMachine.committedDeleteRate(repeatElapsed: 0.0)
        let rMid = TouchGestureStateMachine.committedDeleteRate(repeatElapsed: 0.8)
        let rEnd = TouchGestureStateMachine.committedDeleteRate(repeatElapsed: 1.6)
        let rClamped = TouchGestureStateMachine.committedDeleteRate(repeatElapsed: 3.0)
        XCTAssertEqual(r0, 10.0, accuracy: 1e-6)
        XCTAssertEqual(rMid, 22.0, accuracy: 1e-6)
        XCTAssertEqual(rEnd, 34.0, accuracy: 1e-6)
        XCTAssertEqual(rClamped, rEnd, accuracy: 1e-6)
        XCTAssertEqual(TouchGestureStateMachine.committedDeleteRate(repeatElapsed: -0.5), r0, accuracy: 1e-6)
    }

    func testT9DirectionalLongPressOptionsMapping() {
        let cells = Dictionary(uniqueKeysWithValues: LayoutDefinitions.t9Cells.map { ($0.id, $0.action) })
        XCTAssertEqual(
            cells["t9.punc"]?.directionalLongPressOptions,
            DirectionalLongPressOptions(left: "，", up: "。", right: "？", down: "！")
        )
        XCTAssertEqual(
            cells["t9.2"]?.directionalLongPressOptions,
            DirectionalLongPressOptions(left: "a", up: "b", right: "c", down: nil)
        )
        XCTAssertEqual(
            cells["t9.7"]?.directionalLongPressOptions,
            DirectionalLongPressOptions(left: "p", up: "q", right: "r", down: "s")
        )
        XCTAssertEqual(
            cells["t9.9"]?.directionalLongPressOptions,
            DirectionalLongPressOptions(left: "w", up: "x", right: "y", down: "z")
        )
        XCTAssertNil(cells["t9.space"]?.directionalLongPressOptions)
        XCTAssertNil(cells["t9.del"]?.directionalLongPressOptions)
        XCTAssertNil(cells["t9.123"]?.directionalLongPressOptions)
    }

    func testDirectionalLongPressThreeWayAndCancel() {
        let sm = TouchGestureStateMachine()
        let abc = DirectionalLongPressOptions(left: "a", up: "b", right: "c")

        // Short tap before long-press activates commits primary
        XCTAssertEqual(
            sm.begin(kind: .directionalCharacter(primary: "ABC", options: abc), x: 100, y: 100),
            .showPopup(label: "ABC", isFlick: false)
        )
        XCTAssertEqual(sm.move(x: 102, y: 100), .none)
        XCTAssertEqual(sm.end(), .commitPrimary)

        // Long-press activates with center empty; releasing without moving cancels input
        _ = sm.begin(kind: .directionalCharacter(primary: "ABC", options: abc), x: 100, y: 100)
        XCTAssertEqual(sm.activateDirectionalLongPress(), .showDirectionalPopup(options: abc, selected: nil))
        XCTAssertTrue(sm.isDirectionalLongPressActive)
        XCTAssertEqual(sm.end(), .none)

        // Left -> Up -> Right -> Down (unsupported on 3-way -> nil) -> Left -> commit
        _ = sm.begin(kind: .directionalCharacter(primary: "ABC", options: abc), x: 100, y: 100)
        _ = sm.activateDirectionalLongPress()
        XCTAssertEqual(sm.move(x: 80, y: 100), .showDirectionalPopup(options: abc, selected: .left))
        XCTAssertEqual(sm.move(x: 100, y: 78), .showDirectionalPopup(options: abc, selected: .up))
        XCTAssertEqual(sm.move(x: 122, y: 100), .showDirectionalPopup(options: abc, selected: .right))
        XCTAssertEqual(sm.move(x: 100, y: 122), .showDirectionalPopup(options: abc, selected: nil))
        XCTAssertEqual(sm.move(x: 80, y: 100), .showDirectionalPopup(options: abc, selected: .left))
        XCTAssertEqual(sm.end(), .commitDirectional("a"))
    }

    func testDirectionalLongPressFourWayAndReturnToCenter() {
        let sm = TouchGestureStateMachine()
        let pqrs = DirectionalLongPressOptions(left: "p", up: "q", right: "r", down: "s")

        _ = sm.begin(kind: .directionalCharacter(primary: "PQRS", options: pqrs), x: 100, y: 100)
        // Small drift before activation re-anchors center to current finger position
        _ = sm.move(x: 104, y: 102)
        XCTAssertEqual(sm.activateDirectionalLongPress(), .showDirectionalPopup(options: pqrs, selected: nil))

        // Slide down -> selects "s"
        XCTAssertEqual(sm.move(x: 104, y: 122), .showDirectionalPopup(options: pqrs, selected: .down))
        // Return inside cancel threshold -> clears selection
        XCTAssertEqual(sm.move(x: 104, y: 106), .showDirectionalPopup(options: pqrs, selected: nil))
        // Release in center -> cancels
        XCTAssertEqual(sm.end(), .none)

        // Slide down again and release -> commits "s"
        _ = sm.begin(kind: .directionalCharacter(primary: "PQRS", options: pqrs), x: 100, y: 100)
        _ = sm.activateDirectionalLongPress()
        XCTAssertEqual(sm.move(x: 100, y: 124), .showDirectionalPopup(options: pqrs, selected: .down))
        XCTAssertEqual(sm.end(), .commitDirectional("s"))
    }

    // MARK: - iOS 26 Customized T9 Layout Spec

    func testT9LayoutMatchesIOS26CustomSpec() {
        let cells = LayoutDefinitions.t9Cells
        // Verify 1st punctuation cell at row 0, col 1
        let punc = cells.first { $0.id == "t9.punc" }
        XCTAssertEqual(punc?.row, 0)
        XCTAssertEqual(punc?.col, 1)
        XCTAssertEqual(punc?.title, ",。?!")

        // Verify 分词 key between Delete (row 0, col 4) and Return (row 2..3, col 4)
        let seg = cells.first { $0.id == "t9.seg" }
        XCTAssertEqual(seg?.row, 1)
        XCTAssertEqual(seg?.col, 4)
        XCTAssertEqual(seg?.title, "分词")

        // Verify double-height Return key
        let ret = cells.first { $0.id == "t9.ret" }
        XCTAssertEqual(ret?.row, 2)
        XCTAssertEqual(ret?.col, 4)
        XCTAssertEqual(ret?.rowSpan, 2)
        XCTAssertEqual(ret?.sfSymbolName, "return")

        // Verify Space is shortened to cols 1..2 with 中/英 on its right (col 3)
        let space = cells.first { $0.id == "t9.space" }
        XCTAssertEqual(space?.row, 3)
        XCTAssertEqual(space?.col, 1)
        XCTAssertEqual(space?.colSpan, 2)
        XCTAssertEqual(space?.title, "空格")

        let lang = cells.first { $0.id == "t9.lang" }
        XCTAssertEqual(lang?.row, 3)
        XCTAssertEqual(lang?.col, 3)
        XCTAssertEqual(lang?.colSpan, 1)
        XCTAssertEqual(lang?.title, "中/英")
        XCTAssertEqual(lang?.isFunctionStyle, true)
        XCTAssertEqual(lang?.action, .switchToEnglish)
    }

    func testNumberPadAlignsWithT9KeyPositions() {
        let t9 = LayoutDefinitions.t9Cells
        let num = LayoutDefinitions.numberPadCells

        // Top-left Back aligns with T9 `123`
        let t9NumToggle = t9.first { $0.id == "t9.123" }
        let numBack = num.first { $0.id == "num.back" }
        XCTAssertEqual(numBack?.row, 0)
        XCTAssertEqual(numBack?.col, 0)
        XCTAssertEqual(numBack?.row, t9NumToggle?.row)
        XCTAssertEqual(numBack?.col, t9NumToggle?.col)
        XCTAssertEqual(numBack?.title, "返回")

        // Delete matches T9 Delete position & symbol
        let t9Del = t9.first { $0.id == "t9.del" }
        let numDel = num.first { $0.id == "num.del" }
        XCTAssertEqual(numDel?.row, t9Del?.row)
        XCTAssertEqual(numDel?.col, t9Del?.col)
        XCTAssertEqual(numDel?.sfSymbolName, t9Del?.sfSymbolName)

        // Return matches T9 double-height Return position & symbol
        let t9Ret = t9.first { $0.id == "t9.ret" }
        let numRet = num.first { $0.id == "num.ret" }
        XCTAssertEqual(numRet?.row, t9Ret?.row)
        XCTAssertEqual(numRet?.col, t9Ret?.col)
        XCTAssertEqual(numRet?.rowSpan, t9Ret?.rowSpan)

        // Bottom-left key is forward slash "/"
        let numSlash = num.first { $0.row == 3 && $0.col == 0 }
        XCTAssertEqual(numSlash?.id, "num.slash")
        XCTAssertEqual(numSlash?.title, "/")
        XCTAssertEqual(numSlash?.action, .insert("/"))
        XCTAssertEqual(numRet?.sfSymbolName, t9Ret?.sfSymbolName)

        // Core 3x3 digits 1..9 sit in rows 0..2, cols 1..3
        let digits = (1...9).compactMap { d in num.first { $0.id == "num.\(d)" } }
        XCTAssertEqual(digits.count, 9)
        for (idx, cell) in digits.enumerated() {
            XCTAssertEqual(cell.row, idx / 3)
            XCTAssertEqual(cell.col, (idx % 3) + 1)
        }

        // Bottom row: #@¥ at col 1, centered 0 at col 2, decimal dot at col 3; Space sits on right rail (row 1, col 4)
        let sym = num.first { $0.id == "num.sym" }
        let zero = num.first { $0.id == "num.0" }
        let dot = num.first { $0.id == "num.dot" }
        let numSpace = num.first { $0.id == "num.space" }
        XCTAssertEqual(sym?.col, 1)
        XCTAssertEqual(sym?.title, "#@¥")
        XCTAssertEqual(zero?.col, 2)
        XCTAssertEqual(zero?.colSpan, 1)
        XCTAssertEqual(dot?.row, 3)
        XCTAssertEqual(dot?.col, 3)
        XCTAssertEqual(dot?.colSpan, 1)
        XCTAssertEqual(dot?.isFunctionStyle, false)
        XCTAssertEqual(numSpace?.row, 1)
        XCTAssertEqual(numSpace?.col, 4)
        XCTAssertEqual(numSpace?.isFunctionStyle, true)
    }

    func testQwertySymbolPageSpecAndSentenceBreakRule() {
        let zhNumbers = LayoutDefinitions.qwertySymbolPageSpec(page: .numbers, isEnglish: false)
        XCTAssertEqual(zhNumbers.row0, ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        XCTAssertEqual(zhNumbers.row1.count, 10)
        XCTAssertEqual(zhNumbers.toggleTitle, "#+=")

        let zhMore = LayoutDefinitions.qwertySymbolPageSpec(page: .more, isEnglish: false)
        XCTAssertEqual(zhMore.row0, ["【", "】", "{", "}", "#", "%", "^", "*", "+", "="])
        XCTAssertEqual(zhMore.row1, ["_", "—", "\\", "|", "~", "«", "»", "$", "&", "·"])
        XCTAssertEqual(zhMore.toggleTitle, "123")
        XCTAssertEqual(zhMore.row2, ["…", "，", "^_^", "？", "！", "'"])

        for s in ["，", "。", "？", "！", ",", ".", "?", "!"] {
            XCTAssertTrue(LayoutDefinitions.shouldAutoReturnFromQwertySymbolPanel(afterInserting: s), s)
        }
        for s in ["1", "0", "-", "/", "【", "】", "#", "%", "；", "、", "…", "^_^", " "] {
            XCTAssertFalse(LayoutDefinitions.shouldAutoReturnFromQwertySymbolPanel(afterInserting: s), s)
        }
    }

    // MARK: - PhraseClipboardStore

    func testPhraseAndClipboardStoreDeduplicatesAndCaps() {
        let suite = UserDefaults(suiteName: "test.shuishui.store.\(UUID().uuidString)")!
        let store = PhraseClipboardStore(defaults: suite)

        store.addPhrase("测试短语")
        XCTAssertEqual(store.phrases.first, "测试短语")

        for i in 0..<40 {
            store.recordClipboardText("clip-\(i)")
        }
        XCTAssertEqual(store.clipboardHistory.count, PhraseClipboardStore.maxClipboardItems)
        XCTAssertEqual(store.clipboardHistory.first, "clip-39")

        store.clearClipboard()
        XCTAssertTrue(store.clipboardHistory.isEmpty)
    }

    func testPreferencesKeyboardHeightDefaultAndClamping() {
        let suite = UserDefaults(suiteName: "test.shuishui.prefs.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)

        XCTAssertEqual(prefs.keyboardHeight, PreferencesStore.defaultKeyboardHeight)
        XCTAssertEqual(PreferencesStore.defaultKeyboardHeight, 244)

        prefs.keyboardHeight = 100
        XCTAssertEqual(prefs.keyboardHeight, PreferencesStore.minKeyboardHeight)

        prefs.keyboardHeight = 500
        XCTAssertEqual(prefs.keyboardHeight, PreferencesStore.maxKeyboardHeight)

        prefs.keyboardHeight = 288
        XCTAssertEqual(prefs.keyboardHeight, 288)
    }

    func testPreferencesKeyboardHeightMigratesLegacyDefaultOnce() {
        let legacySuite = UserDefaults(suiteName: "test.shuishui.prefs.legacy.\(UUID().uuidString)")!
        legacySuite.set(264.0, forKey: "ss.keyboardHeight")
        let legacyPrefs = PreferencesStore(defaults: legacySuite)
        XCTAssertEqual(legacyPrefs.keyboardHeight, PreferencesStore.defaultKeyboardHeight)

        // Explicit user changes after migration are preserved.
        legacyPrefs.keyboardHeight = 264
        XCTAssertEqual(legacyPrefs.keyboardHeight, 264)

        // Non-default custom values are never overwritten by migration.
        let customSuite = UserDefaults(suiteName: "test.shuishui.prefs.custom.\(UUID().uuidString)")!
        customSuite.set(288.0, forKey: "ss.keyboardHeight")
        let customPrefs = PreferencesStore(defaults: customSuite)
        XCTAssertEqual(customPrefs.keyboardHeight, 288)
    }

    func testPreferencesCandidateFontSizeDefaultAndClamping() {
        let suite = UserDefaults(suiteName: "test.shuishui.prefs.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)

        XCTAssertEqual(prefs.candidateFontSize, PreferencesStore.defaultCandidateFontSize)

        prefs.candidateFontSize = 8
        XCTAssertEqual(prefs.candidateFontSize, PreferencesStore.minCandidateFontSize)

        prefs.candidateFontSize = 40
        XCTAssertEqual(prefs.candidateFontSize, PreferencesStore.maxCandidateFontSize)

        prefs.candidateFontSize = 24
        XCTAssertEqual(prefs.candidateFontSize, 24)
    }

    // MARK: - T9PinyinSession (Display Preedit, Sidebar Candidates, Lock & Advance, Smooth Backspace)

    func testT9PinyinSessionDisplayAndSidebarLockAdvance() {
        let session = T9PinyinSession()
        for ch in "64426" {
            session.appendDigit(ch)
        }

        // Top bar shows segmented pinyin (never raw digits)
        XCTAssertEqual(session.displayPreedit(), "ni hao")
        XCTAssertEqual(session.rimeQueryString(), "64426")

        // Left sidebar offers ni, mi before single letters
        let cands = session.sidebarCandidates()
        XCTAssertTrue(cands.contains(where: { $0.pinyin == "ni" && $0.digits == "64" }))
        XCTAssertTrue(cands.contains(where: { $0.pinyin == "mi" && $0.digits == "64" }))

        // Tap "mi" -> locks "mi" and auto-advances to "426"
        let mi = cands.first(where: { $0.pinyin == "mi" })!
        session.selectSidebarCandidate(mi)
        XCTAssertEqual(session.rimeQueryString(), "mi'426")
        XCTAssertEqual(session.displayPreedit(), "mi hao")

        let nextCands = session.sidebarCandidates()
        XCTAssertTrue(nextCands.contains(where: { $0.pinyin == "hao" && $0.digits == "426" }))
        XCTAssertTrue(nextCands.contains(where: { $0.pinyin == "gao" && $0.digits == "426" }))

        // Tap "gao" -> locks final segment, sidebar highlights "gao"
        let gao = nextCands.first(where: { $0.pinyin == "gao" })!
        session.selectSidebarCandidate(gao)
        XCTAssertEqual(session.rimeQueryString(), "mi'gao")
        XCTAssertEqual(session.displayPreedit(), "mi gao")

        let lockedCands = session.sidebarCandidates()
        XCTAssertTrue(lockedCands.contains(where: { $0.pinyin == "gao" && $0.isSelected }))

        // Tapping highlighted "gao" toggles lock off back to digits "426"
        let selectedGao = lockedCands.first(where: { $0.isSelected })!
        session.selectSidebarCandidate(selectedGao)
        XCTAssertEqual(session.rimeQueryString(), "mi'426")
        XCTAssertEqual(session.displayPreedit(), "mi hao")
    }

    func testT9UsesOnlyExactCandidateReadingsAndPreservesManualInput() throws {
        let session = T9PinyinSession()
        for digit in "824426" { session.appendDigit(digit) }
        session.appendSegmentSeparator()
        for digit in "94265322" { session.appendDigit(digit) }
        let hint = "tai gao xiao le ba"
        XCTAssertEqual(session.displayPreedit(candidateReading: hint), "tai gao'xiao le ba")
        for invalid in ["tai gao", "tai gao xiao le ba ma", "tai gao xiao le ma", "tai gao! xiao le ba"] {
            XCTAssertEqual(session.displayPreedit(candidateReading: invalid), session.displayPreedit())
        }
        for lock in ["tai", "hao"] {
            session.selectSidebarCandidate(try XCTUnwrap(session.sidebarCandidates().first { $0.pinyin == lock }))
        }
        XCTAssertEqual(session.displayPreedit(candidateReading: "tai gao zhao le ba"), "tai hao xiao le ba")
        XCTAssertEqual(session.displayPreedit(candidateReading: "tai hao zhao le ba"), "tai hao zhao le ba")
        XCTAssertEqual(session.rimeQueryString(), "tai'hao'94265322")

        session.reset()
        for digit in "94" { session.appendDigit(digit) }
        session.appendSegmentSeparator()
        for digit in "26" { session.appendDigit(digit) }
        XCTAssertEqual(session.displayPreedit(candidateReading: "xiao"), session.displayPreedit())
    }

    func testT9PinyinSessionBackspaceUnlocksLockedSyllablesBeforeDeletingDigits() throws {
        let session = T9PinyinSession()
        // Sentence typed first, then first syllable locked ("ni hao" -> lock "mi")
        for ch in "64426" {
            session.appendDigit(ch)
        }
        let mi = try XCTUnwrap(session.sidebarCandidates().first(where: { $0.pinyin == "mi" }))
        session.selectSidebarCandidate(mi)
        XCTAssertEqual(session.rimeQueryString(), "mi'426")

        // 1st backspace unlocks "mi" back to "64" while keeping trailing "426" intact
        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "64426")
        XCTAssertEqual(session.lockedSegments.count, 0)
        XCTAssertEqual(session.displayPreedit(), "ni hao")

        // 2nd backspace deletes trailing digit '6' now that no locked syllable remains
        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "6442")

        // Multi-lock long sentence: LIFO unlock one by one before deleting trailing digits
        session.reset()
        for ch in "64244326" {
            session.appendDigit(ch)
        }
        session.selectSidebarCandidate(try XCTUnwrap(session.sidebarCandidates().first(where: { $0.pinyin == "mi" })))
        session.selectSidebarCandidate(try XCTUnwrap(session.sidebarCandidates().first(where: { $0.pinyin == "chi" })))
        XCTAssertEqual(session.rimeQueryString(), "mi'chi'326")

        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "mi'244326")
        XCTAssertEqual(session.lockedSegments.map(\.pinyin), ["mi"])

        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "64244326")
        XCTAssertTrue(session.lockedSegments.isEmpty)

        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "6424432")

        // Digits typed AFTER locking: still unlocks locked syllable first
        session.reset()
        for ch in "64" {
            session.appendDigit(ch)
        }
        session.selectSidebarCandidate(try XCTUnwrap(session.sidebarCandidates().first(where: { $0.pinyin == "mi" })))
        for ch in "426" {
            session.appendDigit(ch)
        }
        XCTAssertEqual(session.rimeQueryString(), "mi'426")
        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "64426")

        // Preserves manual segment separator when unlocking
        session.reset()
        for ch in "64" { session.appendDigit(ch) }
        session.appendSegmentSeparator()
        for ch in "426" { session.appendDigit(ch) }
        session.selectSidebarCandidate(try XCTUnwrap(session.sidebarCandidates().first(where: { $0.pinyin == "mi" })))
        XCTAssertEqual(session.rimeQueryString(), "mi'426")
        XCTAssertTrue(session.backspace())
        XCTAssertEqual(session.rimeQueryString(), "64'426")
    }

    // MARK: - Visual Style & Graded Curvature Tokens

    func testNeutralKeySurfacesMatchInputKeys() {
        for isDark in [false, true] {
            let theme = KeyboardThemeTokens.tokens(style: .nativePrecision, isDark: isDark)
            XCTAssertFalse(theme.isPureFlat)
            XCTAssertNotEqual(theme.functionKeyBackground, theme.keyBackground)
            XCTAssertEqual(theme.toolbarIcon, theme.primaryText)
            XCTAssertEqual(theme.keyPressedBackground, theme.keyBackground)
            XCTAssertEqual(theme.popupBackground, theme.keyBackground)
        }
        for isDark in [false, true] {
            let seamless = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: isDark)
            XCTAssertTrue(seamless.isSeamlessGrid)
            XCTAssertNotEqual(seamless.functionKeyBackground, seamless.keyBackground)
            XCTAssertNotEqual(seamless.keyPressedBackground, seamless.keyBackground)
            XCTAssertEqual(seamless.t9CornerRadius, 0.0)
            XCTAssertEqual(seamless.qwertyCornerRadius, 0.0)
            XCTAssertEqual(seamless.pressScale, 1.0)
            XCTAssertEqual(seamless.shadowOpacity, 0.0)
        }
    }

    func testVisualStylePersistenceAndGradedCurvatureTokens() {
        let suite = UserDefaults(suiteName: "test.shuishui.style.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)

        XCTAssertEqual(
            KeyboardVisualStyle.allCases,
            [.nativePrecision, .nativeFlat, .seamlessGrid, .titaniumMatte, .graphiteBraun]
        )
        XCTAssertEqual(prefs.visualStyle, .nativePrecision)
        prefs.visualStyle = .seamlessGrid
        XCTAssertEqual(prefs.visualStyle, .seamlessGrid)
        prefs.visualStyle = .titaniumMatte
        XCTAssertEqual(prefs.visualStyle, .titaniumMatte)

        for style in [KeyboardVisualStyle.nativeFlat, .titaniumMatte, .graphiteBraun] {
            for isDark in [false, true] {
                let tokens = KeyboardThemeTokens.tokens(style: style, isDark: isDark)
                XCTAssertTrue(tokens.isPureFlat)
                XCTAssertFalse(tokens.isSeamlessGrid)
                XCTAssertEqual(tokens.shadowOpacity, 0.0)
                XCTAssertEqual(tokens.topHighlightAlpha, 0.0)
                XCTAssertEqual(tokens.pressScale, 1.0)
            }
        }

        // Removed legacy style rawValues fall back to default nativePrecision.
        for removedRaw in ["sharpStudio", "pureMono", "pianoBW"] {
            suite.set(removedRaw, forKey: "ss.visualStyle")
            XCTAssertEqual(prefs.visualStyle, .nativePrecision)
        }

        let native = KeyboardThemeTokens.tokens(style: .nativePrecision, isDark: false)
        XCTAssertEqual(native.t9CornerRadius, 13.0)
        XCTAssertEqual(native.qwertyCornerRadius, 8.5)
        XCTAssertEqual(native.numberRowCornerRadius, 7.5)
        XCTAssertEqual(native.sidebarPillCornerRadius, 9.0)
        XCTAssertFalse(native.showsT9DigitIndex)
        XCTAssertTrue(native.usesCapsuleBrand)
    }

    func testEnabledModesToggleAndCyclingGuard() {
        let suite = UserDefaults(suiteName: "test.shuishui.modes.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)

        XCTAssertEqual(prefs.enabledModes, InputMode.allCases)
        XCTAssertTrue(prefs.toggleModeEnabled(.wubi86))
        XCTAssertEqual(prefs.enabledModes, [.t9, .pinyin26, .english])
        XCTAssertEqual(prefs.nextEnabledMode(after: .pinyin26), .english)
        XCTAssertEqual(prefs.nextEnabledMode(after: .english), .t9)

        // Disabling active mode falls back to first enabled mode
        prefs.defaultMode = .t9
        prefs.currentMode = .t9
        XCTAssertTrue(prefs.toggleModeEnabled(.t9))
        XCTAssertEqual(prefs.defaultMode, .pinyin26)
        XCTAssertEqual(prefs.currentMode, .pinyin26)

        // Cannot disable last remaining mode
        XCTAssertTrue(prefs.toggleModeEnabled(.english))
        XCTAssertEqual(prefs.enabledModes, [.pinyin26])
        XCTAssertFalse(prefs.toggleModeEnabled(.pinyin26))
        XCTAssertEqual(prefs.enabledModes, [.pinyin26])
    }

    // MARK: - Symbol Categories Completeness

    func testSymbolCategoriesCoverStandardPunctuationWithoutDuplicates() {
        let categories = LayoutDefinitions.symbolCategories
        XCTAssertEqual(categories.map(\.name), ["常用", "英文", "数学", "序号"])

        for category in categories {
            XCTAssertFalse(category.symbols.isEmpty, "\(category.name) should not be empty")
            XCTAssertEqual(
                Set(category.symbols).count,
                category.symbols.count,
                "\(category.name) should not contain duplicate symbols"
            )
        }

        let common = Set(categories.first { $0.name == "常用" }?.symbols ?? [])
        XCTAssertTrue(common.contains("/"))
        XCTAssertTrue(common.contains("\\"))
        XCTAssertTrue(common.contains("【"))
        XCTAssertTrue(common.contains("】"))

        let english = Set(categories.first { $0.name == "英文" }?.symbols ?? [])
        let allASCIIPunctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
        for ch in allASCIIPunctuation {
            XCTAssertTrue(english.contains(String(ch)), "英文 category missing ASCII punctuation: \(ch)")
        }
    }

    // MARK: - Custom Theme Accent Color

    func testAccentColorPreferencePersistenceAndDefaultReset() {
        let suite = UserDefaults(suiteName: "test.shuishui.accent.\(UUID().uuidString)")!
        let prefs = PreferencesStore(defaults: suite)

        XCTAssertNil(prefs.accentColorHex)

        prefs.accentColorHex = 0xFF453A
        XCTAssertEqual(prefs.accentColorHex, 0xFF453A)

        // Pure black (0x000000) is a valid custom color, distinct from nil
        prefs.accentColorHex = 0x000000
        XCTAssertEqual(prefs.accentColorHex, 0x000000)

        // Default blue resets storage back to nil
        prefs.accentColorHex = KeyboardThemeTokens.defaultAccentHex
        XCTAssertNil(prefs.accentColorHex)
    }

    func testCustomAccentColorTokensAndContrast() {
        let defaultTokens = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: false, accentColorHex: nil)
        XCTAssertEqual(defaultTokens.accentBackground.hexRGB, KeyboardThemeTokens.defaultAccentHex)
        XCTAssertEqual(defaultTokens.accentText.hexRGB, 0xFFFFFF)

        // Saturated red: white foreground, darkened pressed state
        let redTokens = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: false, accentColorHex: 0xFF453A)
        XCTAssertEqual(redTokens.accentBackground.hexRGB, 0xFF453A)
        XCTAssertEqual(redTokens.accentText.hexRGB, 0xFFFFFF)
        XCTAssertLessThan(redTokens.accentPressedBackground.r, redTokens.accentBackground.r)

        // Bright yellow: dark ink foreground for legibility
        let yellowTokens = KeyboardThemeTokens.tokens(style: .nativePrecision, isDark: true, accentColorHex: 0xFFEE58)
        XCTAssertEqual(yellowTokens.accentBackground.hexRGB, 0xFFEE58)
        XCTAssertEqual(yellowTokens.accentText.hexRGB, 0x111317)

        // Near-black: lightened pressed state so press feedback stays visible
        let blackTokens = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: true, accentColorHex: 0x050505)
        XCTAssertEqual(blackTokens.accentBackground.hexRGB, 0x050505)
        XCTAssertEqual(blackTokens.accentText.hexRGB, 0xFFFFFF)
        XCTAssertGreaterThan(blackTokens.accentPressedBackground.r, blackTokens.accentBackground.r)
    }

    func testFeedbackStrengthAndVolumePreferences() throws {
        let suite = "test.feedback.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertTrue(prefs.enableHaptics)
        XCTAssertEqual(prefs.hapticStrength, .medium)
        XCTAssertFalse(prefs.enableKeySound)
        XCTAssertEqual(prefs.keySoundVolume, PreferencesStore.defaultKeySoundVolume, accuracy: 0.0001)

        prefs.hapticStrength = .heavy
        prefs.enableHaptics = false
        XCTAssertFalse(prefs.enableHaptics)
        XCTAssertEqual(prefs.hapticStrength, .heavy)
        XCTAssertEqual(HapticStrength.clamped(0), .light)
        XCTAssertEqual(HapticStrength.clamped(99), .heavy)

        prefs.keySoundVolume = 0.01
        XCTAssertEqual(prefs.keySoundVolume, PreferencesStore.minKeySoundVolume, accuracy: 0.0001)
        prefs.keySoundVolume = 2.5
        XCTAssertEqual(prefs.keySoundVolume, PreferencesStore.maxKeySoundVolume, accuracy: 0.0001)
        prefs.keySoundVolume = 0.4
        prefs.enableKeySound = false
        XCTAssertEqual(prefs.keySoundVolume, 0.4, accuracy: 0.0001)

        XCTAssertEqual(prefs.keySoundStyle, PreferencesStore.defaultKeySoundStyle)
        prefs.keySoundStyle = .warm
        XCTAssertEqual(prefs.keySoundStyle, .warm)
        XCTAssertEqual(prefs.keySoundEQ, KeySoundStyle.warm.defaultEQ)

        let customEQ = KeySoundEQSettings(bassDB: 20, midDB: -4, trebleDB: 5, pitchSemitones: -9)
        XCTAssertEqual(customEQ.bassDB, KeySoundEQSettings.maxGainDB)
        XCTAssertEqual(customEQ.pitchSemitones, KeySoundEQSettings.minPitchSemitones)
        prefs.keySoundEQ = customEQ
        XCTAssertEqual(prefs.keySoundEQ, customEQ)
        XCTAssertEqual(KeySoundStyle.allCases.count, 6)
    }

    func testKeySoundCatalogResourcesAndGain() {
        XCTAssertEqual(KeySoundCatalog.outputGain(forVolume: 0.0), 0, accuracy: 0.0001)
        let lowGain = KeySoundCatalog.outputGain(forVolume: 0.2)
        let midGain = KeySoundCatalog.outputGain(forVolume: 0.7)
        let maxGain = KeySoundCatalog.outputGain(forVolume: 1.0)
        XCTAssertGreaterThan(lowGain, 0.25)
        XCTAssertGreaterThan(midGain, lowGain)
        XCTAssertGreaterThan(maxGain, midGain)
        XCTAssertGreaterThanOrEqual(maxGain, 1.6)

        for style in KeySoundStyle.allCases {
            let chars = KeySoundCatalog.sampleURLs(style: style, role: .character)
            XCTAssertEqual(chars.count, KeySoundCatalog.characterVariantCount, "\(style) should have 4 char variants")
            let del = KeySoundCatalog.sampleURLs(style: style, role: .delete)
            XCTAssertEqual(del.count, 1, "\(style) should have delete sample")
            let mod = KeySoundCatalog.sampleURLs(style: style, role: .modifier)
            XCTAssertEqual(mod.count, 1, "\(style) should have modifier sample")
            for url in chars + del + mod {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing sample at \(url.path)")
            }
        }

        // Verify 3-band Biquad EQ + pitch shift produces finite, bounded, non-silent output.
        let impulse: [Float] = (0..<1024).map { i in
            Float(sin(Double(i) * 0.15) * exp(-Double(i) / 220.0))
        }
        let processed = KeySoundDSP.process(
            impulse,
            sampleRate: 44_100,
            eq: KeySoundEQSettings(bassDB: 8, midDB: -3, trebleDB: 6, pitchSemitones: 3)
        )
        XCTAssertLessThan(processed.count, impulse.count)
        XCTAssertTrue(processed.allSatisfy(\.isFinite))
        let peak = processed.reduce(Float(0)) { max($0, abs($1)) }
        XCTAssertGreaterThan(peak, 0.1)
        XCTAssertLessThanOrEqual(peak, 0.985)
    }

    func testPinyinNextKeyPredictorDynamicHitTargets() {
        XCTAssertEqual(
            PinyinNextKeyPredictor.preferredKeyIDs(for: "zh"),
            ["qwerty.a", "qwerty.e", "qwerty.i", "qwerty.o", "qwerty.u"]
        )
        XCTAssertEqual(PinyinNextKeyPredictor.preferredKeyIDs(for: "zho"), ["qwerty.n", "qwerty.u"])
        XCTAssertEqual(PinyinNextKeyPredictor.preferredKeyIDs(for: "zhon"), ["qwerty.g"])
        XCTAssertEqual(PinyinNextKeyPredictor.preferredKeyIDs(for: "ni hao zh"), ["qwerty.a", "qwerty.e", "qwerty.i", "qwerty.o", "qwerty.u"])
        XCTAssertEqual(PinyinNextKeyPredictor.preferredKeyIDs(for: "nihaozh"), ["qwerty.a", "qwerty.e", "qwerty.i", "qwerty.o", "qwerty.u"])
        XCTAssertTrue(PinyinNextKeyPredictor.preferredKeyIDs(for: "ni").isEmpty)
        XCTAssertTrue(PinyinNextKeyPredictor.preferredKeyIDs(for: "zhong").isEmpty)
        XCTAssertTrue(PinyinNextKeyPredictor.preferredKeyIDs(for: "v").isEmpty)
        XCTAssertTrue(PinyinNextKeyPredictor.preferredKeyIDs(for: "").isEmpty)
    }

    func testEnglishNextKeyPredictorDynamicHitTargets() {
        XCTAssertEqual(EnglishNextKeyPredictor.preferredKeyIDs(for: "q"), ["qwerty.u"])
        XCTAssertEqual(EnglishNextKeyPredictor.preferredKeyIDs(for: "qu"), ["qwerty.a", "qwerty.e", "qwerty.i", "qwerty.o"])
        XCTAssertEqual(EnglishNextKeyPredictor.preferredKeyIDs(for: "tio"), ["qwerty.n"])
        XCTAssertEqual(EnglishNextKeyPredictor.preferredKeyIDs(for: "hello th"), ["qwerty.e", "qwerty.a", "qwerty.i", "qwerty.o", "qwerty.r", "qwerty.u"])
        XCTAssertTrue(EnglishNextKeyPredictor.preferredKeyIDs(for: "hello ").isEmpty)
        XCTAssertTrue(EnglishNextKeyPredictor.preferredKeyIDs(for: "").isEmpty)
    }

    func testHitTestBiasEngineGuardZoneAndVerticalThumbBias() {
        let engine = HitTestBiasEngine(maxSnapDistance: 14.0, biasBonusDistance: 3.0, guardPenaltyDistance: 4.0)
        let rects = [
            KeyHitRect(id: "qwerty.m", x: 200, y: 100, width: 32, height: 42),
            KeyHitRect(id: "qwerty.return", x: 240, y: 100, width: 52, height: 42), // 8pt gap [232..240]
            KeyHitRect(id: "qwerty.space", x: 100, y: 150, width: 140, height: 42), // 8pt vertical gap [142..150]
        ]

        // Touch in the gap closer to guarded return (x=237.5, 2.5pt from return, 5.5pt from m):
        // guard penalty (+4pt) makes return effective distance 6.5pt > 5.5pt, so letter 'm' wins.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 237.5, y: 120, in: rects, guardedKeyIDs: ["qwerty.return"]),
            "qwerty.m"
        )

        // Direct tap inside guarded return still reliably hits return.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 255, y: 120, in: rects, guardedKeyIDs: ["qwerty.return"]),
            "qwerty.return"
        )

        // Vertical thumb bias (1.5pt upward) shifts a midpoint vertical gap tap (y=146.5) toward upper letter 'm'.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 216, y: 146.5, in: rects, verticalThumbBias: 1.5),
            "qwerty.m"
        )

        // Preferred key receives vertical expansion (1.5pt) in addition to horizontal expansion.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 216, y: 143.0, in: rects, preferredKeyIDs: ["qwerty.m"]),
            "qwerty.m"
        )
    }

    func testHitTestBiasEngineProtectsCoreInteriorAndResolvesSpaceRim() {
        let engine = HitTestBiasEngine(maxSnapDistance: 14.0, biasBonusDistance: 3.0, guardPenaltyDistance: 4.0)
        let rects = [
            KeyHitRect(id: "qwerty.a", x: 0, y: 100, width: 32, height: 42),
            KeyHitRect(id: "qwerty.s", x: 34, y: 100, width: 32, height: 42), // tight 2pt gap [32..34]
            KeyHitRect(id: "qwerty.space", x: 0, y: 147, width: 120, height: 42), // 5pt vertical gap [142..147]
        ]

        // Deliberate tap inside 'a' core interior (2.5pt from right edge) must never be stolen by preferred 's'.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 29.5, y: 120, in: rects, preferredKeyIDs: ["qwerty.s"]),
            "qwerty.a"
        )

        // When two preferred keys compete in a gap, the physically closer one wins regardless of array order.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 33.4, y: 120, in: rects, preferredKeyIDs: ["qwerty.a", "qwerty.s"]),
            "qwerty.s"
        )

        // Composing-state guarded spacebar: grazing its top 0.5pt outer rim rescues to upper letter 'a',
        // while tapping inside spacebar's core interior reliably hits space.
        XCTAssertEqual(
            engine.resolveKeyID(atX: 16, y: 147.5, in: rects, guardedKeyIDs: ["qwerty.space"], verticalThumbBias: 1.5),
            "qwerty.a"
        )
        XCTAssertEqual(
            engine.resolveKeyID(atX: 16, y: 160, in: rects, guardedKeyIDs: ["qwerty.space"], verticalThumbBias: 1.5),
            "qwerty.space"
        )
    }

    func testPinyinSchemeAndOpenCCPreferences() throws {
        let suite = "test.pinyin.opencc.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.pinyinScheme, .full)
        XCTAssertTrue(prefs.enableEmojiCandidates)
        XCTAssertFalse(prefs.traditionalChinese)
        XCTAssertTrue(prefs.enableSpaceTrackpad)

        XCTAssertEqual(PinyinScheme.full.rimeSchemaID(correctionStrength: .standard), "shuishui_pinyin_smart")
        XCTAssertEqual(PinyinScheme.flypy.rimeSchemaID(correctionStrength: .standard), "shuishui_double_flypy")
        XCTAssertEqual(PinyinScheme.zrm.rimeSchemaID(correctionStrength: .off), "shuishui_double_zrm")
        XCTAssertEqual(PinyinScheme.mspy.rimeSchemaID(correctionStrength: .conservative), "shuishui_double_mspy")
        XCTAssertEqual(PinyinScheme.sogou.rimeSchemaID(correctionStrength: .enhanced), "shuishui_double_sogou")

        prefs.pinyinScheme = .flypy
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = true
        prefs.enableSpaceTrackpad = false
        XCTAssertEqual(prefs.pinyinScheme, .flypy)
        XCTAssertFalse(prefs.enableEmojiCandidates)
        XCTAssertTrue(prefs.traditionalChinese)
        XCTAssertFalse(prefs.enableSpaceTrackpad)
    }
}
