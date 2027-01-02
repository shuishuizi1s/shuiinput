import XCTest
import UIKit
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

@MainActor
private final class KeyTap: UITouch {
    var point: CGPoint

    init(_ key: String, on layout: BaseTouchKeyboardView) throws {
        let rect = try XCTUnwrap(layout.hitRects.first { $0.id == key })
        point = CGPoint(x: rect.midX, y: rect.midY)
        super.init()
        layout.touchesBegan([self], with: nil)
    }

    init(at point: CGPoint, on layout: BaseTouchKeyboardView) {
        self.point = point
        super.init()
        layout.touchesBegan([self], with: nil)
    }

    override func location(in view: UIView?) -> CGPoint { point }
}

final class RapidTypingTests: XCTestCase {
    @MainActor
    func testRolledLettersCommitInOrderBeforeOldFingersLift() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            let a = try KeyTap("qwerty.a", on: keyboard)
            XCTAssertEqual(proxy.text, "")
            let b = try KeyTap("qwerty.b", on: keyboard)
            XCTAssertEqual(proxy.text, "a")
            a.point.y -= 30
            keyboard.touchesMoved([a], with: nil)
            let secondB = try KeyTap("qwerty.b", on: keyboard)
            XCTAssertEqual(proxy.text, "ab")
            keyboard.touchesEnded([secondB], with: nil)
            XCTAssertEqual(proxy.text, "abb")
            keyboard.touchesCancelled([b], with: nil)
            keyboard.touchesEnded([a], with: nil)
            XCTAssertEqual(proxy.text, "abb")
            XCTAssertFalse(keyboard.hasTypingTouch)
            XCTAssertTrue(keyboard.keyViews.values.allSatisfy { !$0.isPressed })
        }
    }

    @MainActor
    func testLongEnglishRollWithShiftReturnAndNoSlideRetarget() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            let shift = try KeyTap("fn.shift", on: keyboard)
            let a = try KeyTap("qwerty.a", on: keyboard)
            let s = try XCTUnwrap(keyboard.hitRects.first { $0.id == "qwerty.s" })
            a.point = CGPoint(x: s.midX, y: s.midY)
            keyboard.touchesMoved([a], with: nil)
            let enter = try KeyTap("fn.return", on: keyboard)
            keyboard.touchesEnded([enter], with: nil)
            XCTAssertEqual(proxy.text, "A\n")
            var expected = "A\n"
            var held: KeyTap?
            for letter in String(repeating: "mississippi", count: 100) {
                let tap = try KeyTap("qwerty.\(letter)", on: keyboard)
                if let held {
                    held.point.y -= 30
                    keyboard.touchesMoved([held], with: nil)
                    keyboard.touchesEnded([held], with: nil)
                    guard proxy.text == expected else {
                        XCTFail("Lost ordering at letter \(expected.count)")
                        return
                    }
                }
                expected.append(letter)
                held = tap
            }
            keyboard.touchesEnded([try XCTUnwrap(held), a, shift], with: nil)
            XCTAssertEqual(proxy.text, expected)
            XCTAssertFalse(keyboard.hasTypingTouch)
        }
    }

    @MainActor
    func testEnglishEditBurstSkipsContextWhenThereIsNothingToCorrect() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            proxy.text = String(repeating: "字", count: 60)
            let initialReads = proxy.contextReadCount
            for id in ["fn.delete", "fn.return"] {
                for _ in 0..<60 {
                    let tap = try KeyTap(id, on: keyboard)
                    keyboard.touchesEnded([tap], with: nil)
                }
            }
            XCTAssertEqual(proxy.text, String(repeating: "\n", count: 60))
            XCTAssertEqual(proxy.contextReadCount, initialReads)
        }
    }

    @MainActor
    func testDeleteThenRetypeDoesNotBlockOrDeleteNewLetter() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            proxy.text = "ax"
            let delete = try KeyTap("fn.delete", on: keyboard)
            XCTAssertEqual(proxy.text, "a")
            let b = try KeyTap("qwerty.b", on: keyboard)
            keyboard.touchesEnded([b], with: nil)
            XCTAssertEqual(proxy.text, "ab")
            delete.point.x -= 45
            keyboard.touchesMoved([delete], with: nil)
            keyboard.touchesEnded([delete], with: nil)
            XCTAssertEqual(proxy.text, "ab")
        }
    }

    @MainActor
    func testSideMarginsReachOuterLettersWithoutMovingKeycaps() throws {
        for mode in [InputMode.english, .pinyin26] {
            try withKeyboard(mode) { keyboard, proxy, engine in
                let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
                for width in [320, 393, 844] {
                    root.frame.size.width = CGFloat(width)
                    root.layoutIfNeeded()
                    proxy.text = ""
                    root.layoutDidDeleteClearAll()
                    for id in ["q", "p", "a", "l"] {
                        let key = try XCTUnwrap(keyboard.hitRects.first { $0.id == "qwerty." + id })
                        let insets: [CGFloat] = (id == "a" || id == "l") ? [1, 7, 14] : [1, 7]
                        for inset in insets {
                            let x = key.midX < keyboard.bounds.midX ? inset : root.bounds.width - inset
                            let point = CGPoint(x: x, y: keyboard.convert(CGPoint(x: key.midX, y: key.midY), to: root).y)
                            XCTAssertTrue(root.hitTest(point, with: nil) === keyboard)
                            let tap = KeyTap(at: keyboard.convert(point, from: root), on: keyboard)
                            keyboard.touchesEnded([tap], with: nil)
                        }
                    }
                    if mode == .english {
                        XCTAssertEqual(proxy.text, "qqppaaalll")
                    } else {
                        XCTAssertEqual(engine.typedASCII, "qqppaaalll")
                    }
                }
            }
        }
    }

    @MainActor
    func testFullPinyinRepeatedSpaceWithPrebuiltDictionary() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.enableHaptics = false
        let engine = StandaloneChineseEngine(preferences: prefs)
        XCTAssertTrue(engine.selectSchema(prefs.pinyinCorrectionStrength.pinyinSchema))
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        let keyboard = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? QwertyKeyboardView }.first)
        // Roll an entire sentence, allowing only the newest touch to remain
        // editable. Time the key dispatch and layout separately from setup.
        var durations: [Double] = []
        for _ in 0..<10 {
            var held: KeyTap?
            var code = ""
            for letter in "wojintianqubeijing" {
                let start = CACurrentMediaTime()
                let tap = try KeyTap("qwerty.\(letter)", on: keyboard)
                if let held {
                    keyboard.touchesCancelled([held], with: nil)
                    XCTAssertEqual(root.composition.preedit.filter { $0 != " " }, code)
                }
                root.layoutIfNeeded()
                durations.append((CACurrentMediaTime() - start) * 1000)
                code.append(letter)
                held = tap
            }
            let select = try KeyTap("fn.space", on: keyboard)
            XCTAssertEqual(proxy.text, "我今天去北京")
            keyboard.touchesEnded([try XCTUnwrap(held), select], with: nil)
            proxy.text = ""
        }
        durations.sort()
        print("Rolling pinyin dispatch + layout (ms) median=\(durations[durations.count / 2]) p95=\(durations[durations.count * 95 / 100])")

        var expected = ""
        var heldSpace: KeyTap?
        for round in 0..<12 {
            prefs.predictionMode = round < 6 ? .local : .off
            for (input, word) in [("nihao", "你好"), ("jintian", "今天"), ("zhongguo", "中国"), ("shurufa", "输入法")] {
                var heldLetter: KeyTap?
                var code = ""
                for (index, letter) in input.enumerated() {
                    let tap = try KeyTap("qwerty.\(letter)", on: keyboard)
                    if round.isMultiple(of: 2), index == input.count - 1 {
                        // Space lands before the last letter has lifted.
                        heldLetter = tap
                        break
                    }
                    keyboard.touchesEnded([tap], with: nil)
                    if let prior = heldSpace {
                        // The previous space lifts and the host echoes its insert
                        // only after the first letter of the new word.
                        keyboard.touchesEnded([prior], with: nil)
                        heldSpace = nil
                        root.documentDidChange()
                    }
                    code.append(letter)
                    XCTAssertEqual(root.composition.preedit.filter { $0 != " " }, code)
                    root.layoutIfNeeded()
                }
                let space = try KeyTap("fn.space", on: keyboard)
                expected += word
                XCTAssertEqual(proxy.text, expected, "Space must commit before lift")
                if let heldLetter { keyboard.touchesEnded([heldLetter], with: nil) }
                space.point.x += 36
                keyboard.touchesMoved([space], with: nil)
                if round.isMultiple(of: 3) {
                    keyboard.touchesEnded([space], with: nil)
                } else {
                    heldSpace = space
                }
                root.documentDidChange()
                root.layoutIfNeeded()
                XCTAssertEqual(proxy.text, expected)
            }
        }
        if let heldSpace { keyboard.touchesEnded([heldSpace], with: nil) }
        XCTAssertEqual(proxy.text, expected)
        XCTAssertFalse(keyboard.hasTypingTouch)
        XCTAssertTrue(keyboard.keyViews.values.allSatisfy { !$0.isPressed })
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testFullPinyinSpaceWithoutCandidatesCommitsOnTouchDown() throws {
        try withKeyboard(.pinyin26) { keyboard, proxy, engine in
            let space1 = try KeyTap("fn.space", on: keyboard)
            XCTAssertEqual(proxy.text, " ")
            space1.point.x += 36
            keyboard.touchesMoved([space1], with: nil)
            keyboard.touchesEnded([space1], with: nil)
            XCTAssertEqual(proxy.text, " ")
            let space2 = try KeyTap("fn.space", on: keyboard)
            XCTAssertEqual(proxy.text, "  ")
            keyboard.touchesEnded([space2], with: nil)
            XCTAssertEqual(proxy.text, "  ")
            XCTAssertEqual(engine.selections, 0)
        }
    }

    @MainActor
    private func withKeyboard(_ mode: InputMode, style: KeyboardVisualStyle = .nativePrecision,
                              flickEnabled: Bool = true,
                              test: (BaseTouchKeyboardView, Proxy, TestEngine) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.visualStyle = style
        prefs.currentMode = mode
        prefs.enableFlickPunctuation = flickEnabled
        prefs.enableHaptics = false
        let proxy = Proxy()
        let engine = TestEngine()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let layouts = root.subviews.flatMap(\.subviews).compactMap { $0 as? BaseTouchKeyboardView }
        let keyboard = try XCTUnwrap(layouts.first { !$0.isHidden })
        try withExtendedLifetime(root) { try test(keyboard, proxy, engine) }
    }

    @MainActor
    func testRollingAcrossSpaceAndMultiTapPunctuationCommitsImmediately() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            let a = try KeyTap("qwerty.a", on: keyboard)
            let space = try KeyTap("fn.space", on: keyboard)
            space.point.x += 13
            keyboard.touchesMoved([space], with: nil)
            let b = try KeyTap("qwerty.b", on: keyboard)
            XCTAssertEqual(proxy.text, "a ")
            keyboard.touchesEnded([b, space, a], with: nil)
            XCTAssertEqual(proxy.text, "a b")

            let comma = try KeyTap("fn.punc", on: keyboard)
            XCTAssertEqual(proxy.text, "a b,")
            comma.point.y -= 25
            keyboard.touchesMoved([comma], with: nil)
            let period = try KeyTap("fn.punc", on: keyboard)
            XCTAssertEqual(proxy.text, "a b.")
            let c = try KeyTap("qwerty.c", on: keyboard)
            keyboard.touchesEnded([c, period, comma], with: nil)
            XCTAssertEqual(proxy.text, "a b.c")
        }
    }

    @MainActor
    func testRepeatedWordBoundariesKeepEveryFollowingLetter() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            let text = String(repeating: "hello world,", count: 10)
            var expected = ""
            var heldSeparator: KeyTap?
            for character in text {
                let key: String
                switch character {
                case " ": key = "fn.space"
                case ",": key = "fn.punc"
                default: key = "qwerty.\(character)"
                }
                let tap = try KeyTap(key, on: keyboard)
                expected.append(character)
                if character.isLetter {
                    keyboard.touchesEnded([tap], with: nil)
                    if let heldSeparator { keyboard.touchesEnded([heldSeparator], with: nil) }
                    heldSeparator = nil
                } else {
                    heldSeparator = tap
                }
                XCTAssertEqual(proxy.text, expected)
            }
            if let heldSeparator { keyboard.touchesEnded([heldSeparator], with: nil) }
            XCTAssertEqual(proxy.text, text)
        }
    }

    @MainActor
    func testDragAndCancellationNeverDoubleCommitOrFlick() throws {
        for style in KeyboardVisualStyle.allCases {
            try withKeyboard(.english, style: style, flickEnabled: false) { keyboard, proxy, _ in
                let space = try KeyTap("fn.space", on: keyboard)
                space.point.x += 36
                keyboard.touchesMoved([space], with: nil)
                let q = try KeyTap("qwerty.q", on: keyboard)
                q.point.y -= 25
                keyboard.touchesMoved([q], with: nil)
                let next = try KeyTap("qwerty.a", on: keyboard)
                keyboard.touchesEnded([next], with: nil)
                XCTAssertEqual(proxy.text, " qa")
                keyboard.touchesCancelled([q, space], with: nil)

                let punc = try KeyTap("fn.punc", on: keyboard)
                keyboard.touchesCancelled([punc], with: nil)
                let last = try KeyTap("qwerty.b", on: keyboard)
                keyboard.touchesEnded([last], with: nil)
                XCTAssertEqual(proxy.text, " qa,b")
                XCTAssertTrue(keyboard.keyViews.values.allSatisfy { !$0.isPressed })
            }
        }
    }

    @MainActor
    func testQwertyFlickUpInputsSymbolAndDisplaysCornerHints() throws {
        func cornerHintText(on cap: KeyCapView) -> String? {
            let labels = cap.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
            return labels.first { $0.textAlignment == .right }?.text
        }

        for style in KeyboardVisualStyle.allCases {
            for mode in [InputMode.pinyin26, .english, .wubi86] {
                try withKeyboard(mode, style: style, flickEnabled: true) { keyboard, proxy, _ in
                    // Every letter key shows its corresponding flick symbol in the top-right corner.
                    for row in LayoutDefinitions.qwertyRows {
                        for spec in row {
                            let cap = try XCTUnwrap(keyboard.keyViews[spec.id])
                            XCTAssertEqual(cornerHintText(on: cap), spec.flickPunctuation, "\(mode.rawValue) \(spec.id)")
                        }
                    }

                    // Flicking upward on row 1 (even across into row 0) commits the row-1 symbol, not a row-0 letter.
                    let a = try KeyTap("qwerty.a", on: keyboard)
                    a.point.y -= 28
                    keyboard.touchesMoved([a], with: nil)
                    keyboard.touchesEnded([a], with: nil)
                    XCTAssertEqual(proxy.text, "@", mode.rawValue)

                    // Flicking upward on row 0 commits its digit.
                    let q = try KeyTap("qwerty.q", on: keyboard)
                    q.point.y -= 24
                    keyboard.touchesMoved([q], with: nil)
                    keyboard.touchesEnded([q], with: nil)
                    XCTAssertEqual(proxy.text, "@1", mode.rawValue)

                    // Flicking up and returning below cancel threshold commits the primary letter instead.
                    let w = try KeyTap("qwerty.w", on: keyboard)
                    w.point.y -= 24
                    keyboard.touchesMoved([w], with: nil)
                    w.point.y += 20
                    keyboard.touchesMoved([w], with: nil)
                    keyboard.touchesEnded([w], with: nil)
                    if mode == .english {
                        XCTAssertEqual(proxy.text, "@1w")
                    } else {
                        // In Chinese composing mode, a subsequent flick commits the active composition then inserts the symbol.
                        let v = try KeyTap("qwerty.v", on: keyboard)
                        v.point.y -= 24
                        keyboard.touchesMoved([v], with: nil)
                        keyboard.touchesEnded([v], with: nil)
                        XCTAssertEqual(proxy.text, "@1今天？", mode.rawValue)
                    }

                    // Disabling flick hides corner hints and restores zero-latency touch-down commit.
                    keyboard.flickEnabled = false
                    for row in LayoutDefinitions.qwertyRows {
                        for spec in row {
                            let cap = try XCTUnwrap(keyboard.keyViews[spec.id])
                            XCTAssertNil(cornerHintText(on: cap))
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testNextCompositionStartsBeforeSpaceOrPunctuationLifts() throws {
        for mode in [InputMode.pinyin26, .wubi86, .t9] {
            try withKeyboard(mode) { keyboard, proxy, engine in
                let code = mode == .t9 ? "t9.6" : "qwerty.j"
                let space = mode == .t9 ? "t9.space" : "fn.space"
                let punctuation = mode == .t9 ? "t9.punc" : "fn.punc"
                let first = try KeyTap(code, on: keyboard)
                keyboard.touchesEnded([first], with: nil)
                let select = try KeyTap(space, on: keyboard)
                let second = try KeyTap(code, on: keyboard)
                keyboard.touchesEnded([second], with: nil)
                XCTAssertEqual(proxy.text, "今天", mode.rawValue)
                XCTAssertEqual(engine.selections, 1)
                keyboard.touchesEnded([select], with: nil)

                let mark = try KeyTap(punctuation, on: keyboard)
                let third = try KeyTap(code, on: keyboard)
                keyboard.touchesEnded([third], with: nil)
                let expected = "今天今天，"
                XCTAssertEqual(proxy.text, expected, mode.rawValue)
                keyboard.touchesEnded([mark], with: nil)
                let last = try KeyTap(space, on: keyboard)
                keyboard.touchesEnded([last], with: nil)
                XCTAssertEqual(proxy.text, expected + "今天", mode.rawValue)
                XCTAssertEqual(engine.selections, 3)
            }
        }
    }

    @MainActor
    func testNonLetterEdgeKeysBottomRowAndTopBarExpandedHitTargets() throws {
        // 1. QWERTY: fn.delete, fn.shift, fn.sym, fn.return in side & bottom margins
        try withKeyboard(.english) { keyboard, proxy, _ in
            let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
            root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
            root.layoutIfNeeded()

            proxy.text = "ab"
            let delRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "fn.delete" })
            let delRightEdge = CGPoint(x: root.bounds.width - 1, y: keyboard.convert(CGPoint(x: delRect.midX, y: delRect.midY), to: root).y)
            XCTAssertTrue(root.hitTest(delRightEdge, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(delRightEdge, from: root)), "fn.delete")
            let delTap = KeyTap(at: keyboard.convert(delRightEdge, from: root), on: keyboard)
            keyboard.touchesEnded([delTap], with: nil)
            XCTAssertEqual(proxy.text, "a")

            let shiftRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "fn.shift" })
            let shiftLeftEdge = CGPoint(x: 1, y: keyboard.convert(CGPoint(x: shiftRect.midX, y: shiftRect.midY), to: root).y)
            XCTAssertTrue(root.hitTest(shiftLeftEdge, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(shiftLeftEdge, from: root)), "fn.shift")

            let retRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "fn.return" })
            let retBottomRight = CGPoint(x: root.bounds.width - 1, y: root.bounds.height - 1)
            XCTAssertTrue(root.hitTest(retBottomRight, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(retBottomRight, from: root)), "fn.return")
            let retRightEdge = CGPoint(x: root.bounds.width - 1, y: keyboard.convert(CGPoint(x: retRect.midX, y: retRect.midY), to: root).y)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(retRightEdge, from: root)), "fn.return")

            let spaceRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "fn.space" })
            let spaceBottom = CGPoint(x: keyboard.convert(CGPoint(x: spaceRect.midX, y: spaceRect.midY), to: root).x, y: root.bounds.height - 1)
            XCTAssertTrue(root.hitTest(spaceBottom, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(spaceBottom, from: root)), "fn.space")

            // Top bar icons: top-right corner & vertical padding around dismiss button
            let topRightCorner = CGPoint(x: root.bounds.width - 1, y: 1)
            let dismissHit = root.hitTest(topRightCorner, with: nil)
            XCTAssertEqual(dismissHit?.accessibilityLabel, "收起键盘")
        }

        // 2. T9: right-edge delete/return and left-edge 123/emoji in outer margins
        try withKeyboard(.t9) { keyboard, proxy, _ in
            let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
            root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
            root.layoutIfNeeded()

            proxy.text = "你好"
            let delRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "t9.del" })
            let delRightEdge = CGPoint(x: root.bounds.width - 1, y: keyboard.convert(CGPoint(x: delRect.midX, y: delRect.midY), to: root).y)
            XCTAssertTrue(root.hitTest(delRightEdge, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(delRightEdge, from: root)), "t9.del")
            let delTap = KeyTap(at: keyboard.convert(delRightEdge, from: root), on: keyboard)
            keyboard.touchesEnded([delTap], with: nil)
            XCTAssertEqual(proxy.text, "你")

            let numRect = try XCTUnwrap(keyboard.hitRects.first { $0.id == "t9.123" })
            let numLeftEdge = CGPoint(x: 1, y: keyboard.convert(CGPoint(x: numRect.midX, y: numRect.midY), to: root).y)
            XCTAssertTrue(root.hitTest(numLeftEdge, with: nil) === keyboard)
            XCTAssertEqual(keyboard.keyID(at: keyboard.convert(numLeftEdge, from: root)), "t9.123")
        }
    }

    @MainActor
    func testSecondaryDrawersEliminateEdgeAndGapDeadZones() throws {
        try withKeyboard(.pinyin26) { keyboard, _, _ in
            let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
            root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
            root.layoutIfNeeded()

            // 1. Number pad drawer: outer right & bottom margins
            root.topBarDidToggleDrawer(.numbers)
            root.layoutIfNeeded()
            let numPad = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? NumberPadDrawerView }.first)
            let numDel = try XCTUnwrap(numPad.hitRects.first { $0.id == "num.del" })
            let numDelEdge = CGPoint(x: root.bounds.width - 1, y: numPad.convert(CGPoint(x: numDel.midX, y: numDel.midY), to: root).y)
            XCTAssertTrue(root.hitTest(numDelEdge, with: nil) === numPad)
            XCTAssertEqual(numPad.keyID(at: numPad.convert(numDelEdge, from: root)), "num.del")
            let numRetBottom = CGPoint(x: root.bounds.width - 1, y: root.bounds.height - 1)
            XCTAssertTrue(root.hitTest(numRetBottom, with: nil) === numPad)
            XCTAssertEqual(numPad.keyID(at: numPad.convert(numRetBottom, from: root)), "num.ret")

            // 2. Symbol drawer: right rail outer edge, left gap beside right rail, left back button edge, and zero-gap grid
            root.topBarDidToggleDrawer(.symbols)
            root.layoutIfNeeded()
            let symDrawer = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? SymbolDrawerView }.first)
            let symRail = try XCTUnwrap(symDrawer.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            let symGrid = try XCTUnwrap(symDrawer.subviews.compactMap { $0 as? SymbolGridView }.first)
            XCTAssertFalse(symGrid.delaysContentTouches)
            let symDel = try XCTUnwrap(symRail.hitRects.first { $0.id == "sym.del" })
            let symDelRightEdge = CGPoint(x: root.bounds.width - 1, y: symRail.convert(CGPoint(x: symDel.midX, y: symDel.midY), to: root).y)
            XCTAssertTrue(root.hitTest(symDelRightEdge, with: nil) === symRail)
            XCTAssertEqual(symRail.keyID(at: symRail.convert(symDelRightEdge, from: root)), "sym.del")
            let symDelLeftGap = CGPoint(
                x: symRail.convert(CGPoint(x: -1.5, y: symDel.midY), to: root).x,
                y: symRail.convert(CGPoint(x: symDel.midX, y: symDel.midY), to: root).y
            )
            XCTAssertTrue(root.hitTest(symDelLeftGap, with: nil) === symRail)
            XCTAssertEqual(symRail.keyID(at: symRail.convert(symDelLeftGap, from: root)), "sym.del")
            let backBtn = try XCTUnwrap(symDrawer.subviews.compactMap { $0 as? SymbolCategoryKey }.first { $0.accessibilityLabel == "返回" })
            let backLeftEdge = CGPoint(x: 1, y: backBtn.convert(CGPoint(x: backBtn.bounds.midX, y: backBtn.bounds.midY), to: root).y)
            XCTAssertTrue(root.hitTest(backLeftEdge, with: nil) === backBtn)

            // 3. Clipboard / phrases drawer: right rail outer edge & left gap
            root.topBarDidToggleDrawer(.clipboard)
            root.layoutIfNeeded()
            let listDrawer = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? TextListDrawerView }.first)
            let listRail = try XCTUnwrap(listDrawer.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            let listDel = try XCTUnwrap(listRail.hitRects.first { $0.id == "list.del" })
            let listDelRightEdge = CGPoint(x: root.bounds.width - 1, y: listRail.convert(CGPoint(x: listDel.midX, y: listDel.midY), to: root).y)
            XCTAssertTrue(root.hitTest(listDelRightEdge, with: nil) === listRail)
            XCTAssertEqual(listRail.keyID(at: listRail.convert(listDelRightEdge, from: root)), "list.del")
            let listDelLeftGap = CGPoint(
                x: listRail.convert(CGPoint(x: -1.5, y: listDel.midY), to: root).x,
                y: listRail.convert(CGPoint(x: listDel.midX, y: listDel.midY), to: root).y
            )
            XCTAssertTrue(root.hitTest(listDelLeftGap, with: nil) === listRail)
            XCTAssertEqual(listRail.keyID(at: listRail.convert(listDelLeftGap, from: root)), "list.del")

            // 4. Quick settings drawer: done button top-right margin & outer bottom/right edges
            root.topBarDidToggleDrawer(.quickSettings)
            root.layoutIfNeeded()
            let settingsDrawer = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? QuickSettingsDrawerView }.first)
            let doneBtn = try XCTUnwrap(settingsDrawer.subviews.compactMap { $0 as? UIButton }.first { $0.currentTitle == "完成" })
            let doneRightEdge = CGPoint(x: root.bounds.width - 1, y: doneBtn.convert(CGPoint(x: doneBtn.bounds.midX, y: doneBtn.bounds.midY), to: root).y)
            let doneHit = root.hitTest(doneRightEdge, with: nil)
            XCTAssertTrue(doneHit === doneBtn, "At \(doneRightEdge), expected \(doneBtn.frame), got \(String(describing: doneHit))")
            let bottomRightEdge = CGPoint(x: root.bounds.width - 1, y: root.bounds.height - 1)
            XCTAssertNotNil(root.hitTest(bottomRightEdge, with: nil))
            XCTAssertFalse(root.hitTest(bottomRightEdge, with: nil) === root)
        }
    }

    @MainActor
    func testDrawerToggleKeyDoesNotDoubleFireWhenImmediateAndDelayedTouchesBothArrive() throws {
        try withKeyboard(.t9) { keyboard, _, _ in
            let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
            root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
            root.layoutIfNeeded()

            for (keyID, expectedDrawerType) in [
                ("t9.123", NumberPadDrawerView.self as UIView.Type),
                ("t9.sym", SymbolDrawerView.self as UIView.Type),
                ("t9.emoji", SymbolDrawerView.self as UIView.Type)
            ] {
                root.drawerDidClose()
                root.layoutIfNeeded()
                XCTAssertFalse(keyboard.isHidden)

                let rect = try XCTUnwrap(keyboard.hitRects.first { $0.id == keyID })
                let touch = KeyTap(at: CGPoint(x: rect.midX, y: rect.midY), on: keyboard)
                // Simulate delayed UIView.touchesBegan arriving after the keyboard was already hidden.
                keyboard.touchesBegan([touch], with: nil)
                keyboard.touchesEnded([touch], with: nil)
                root.layoutIfNeeded()

                XCTAssertTrue(keyboard.isHidden, "Drawer should remain open for \(keyID)")
                let visibleDrawer = root.subviews.flatMap(\.subviews).first { !$0.isHidden && $0.isKind(of: expectedDrawerType) }
                XCTAssertNotNil(visibleDrawer, "Expected drawer for \(keyID)")
            }
        }
    }
}

extension RapidTypingTests {
    @MainActor
    func testClipboardClearRequiresReleaseInsideAndNeverLeaksAcrossPanels() throws {
        let rail = TextListRightRailView(frame: CGRect(x: 0, y: 0, width: 60, height: 208))
        rail.hapticsEnabled = false
        rail.apply(theme: .light, isClipboard: true, hasItems: true, isComposing: false)
        rail.layoutIfNeeded()
        var clears = 0
        rail.onClear = { clears += 1 }
        let dragged = try KeyTap("list.mid", on: rail)
        XCTAssertEqual(clears, 0)
        dragged.point.x = -30
        rail.touchesMoved([dragged], with: nil)
        dragged.point.x = 30
        rail.touchesEnded([dragged], with: nil)
        let liftedOutside = try KeyTap("list.mid", on: rail)
        liftedOutside.point.y = -30
        rail.touchesEnded([liftedOutside], with: nil)
        let cancelled = try KeyTap("list.mid", on: rail)
        rail.touchesCancelled([cancelled], with: nil)
        let switched = try KeyTap("list.mid", on: rail)
        rail.apply(theme: .light, isClipboard: false, hasItems: true, isComposing: false)
        rail.apply(theme: .light, isClipboard: true, hasItems: true, isComposing: false)
        rail.touchesEnded([switched], with: nil)
        XCTAssertEqual(clears, 0)
        let tap = try KeyTap("list.mid", on: rail)
        XCTAssertEqual(clears, 0)
        rail.touchesEnded([tap], with: nil)
        XCTAssertEqual(clears, 1)
    }

    @MainActor
    func testDrawerDispatchAndLayoutThroughRepeatedSwitches() throws {
        try withKeyboard(.t9) { keyboard, _, _ in
            let root = try XCTUnwrap(keyboard.superview?.superview as? ShuiShuiKeyboardRootView)
            let body = try XCTUnwrap(keyboard.superview)
            var samples: [Double] = []
            for _ in 0..<30 {
                for drawer in [TopBarDrawerKind.numbers, .symbols, .emoji, .phrases, .quickSettings] {
                    let start = CACurrentMediaTime()
                    root.topBarDidToggleDrawer(drawer)
                    root.layoutIfNeeded()
                    samples.append((CACurrentMediaTime() - start) * 1000)
                    XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1)
                    XCTAssertTrue(keyboard.isHidden)
                    root.drawerDidClose()
                    root.layoutIfNeeded()
                    XCTAssertFalse(keyboard.isHidden)
                }
            }
            print("Drawer dispatch + layout (ms) first five=\(samples.prefix(5))")
            samples.removeFirst(5)
            samples.sort()
            print("Drawer dispatch + layout (ms) median=\(samples[samples.count / 2]) p95=\(samples[samples.count * 95 / 100])")
        }
    }

    @MainActor
    func testSameModeReturnsFromDrawerAndFirstKeyWorksBeforeLift() throws {
        try withKeyboard(.english) { keyboard, proxy, _ in
            let body = try XCTUnwrap(keyboard.superview)
            let root = try XCTUnwrap(body.superview as? ShuiShuiKeyboardRootView)
            let open = try KeyTap("fn.sym", on: keyboard)
            let numbers = try XCTUnwrap(body.subviews.compactMap { $0 as? NumberPadDrawerView }.first)
            XCTAssertFalse(numbers.isHidden)
            let one = try KeyTap("num.1", on: numbers)
            XCTAssertEqual(proxy.text, "1")
            root.topBarDidSelectMode(.english)
            XCTAssertTrue(numbers.isHidden)
            XCTAssertFalse(keyboard.isHidden)
            let a = try KeyTap("qwerty.a", on: keyboard)
            numbers.touchesEnded([one], with: nil)
            keyboard.touchesEnded([open, a], with: nil)
            XCTAssertEqual(proxy.text, "1a")
            XCTAssertFalse(keyboard.isHidden)
        }
    }

    @MainActor
    func testQuickSettingsTogglesModesAndVisualStyle() throws {
        let suite = "com.shuishui.test.quicksettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .t9
        prefs.visualStyle = .nativePrecision

        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        root.topBarDidToggleDrawer(.quickSettings)
        root.layoutIfNeeded()
        let drawer = try XCTUnwrap(root.subviews.flatMap(\.subviews).compactMap { $0 as? QuickSettingsDrawerView }.first)

        func tap(_ id: String) throws {
            let control = try XCTUnwrap(drawer.subviews.compactMap { $0 as? UIControl }.first { $0.accessibilityIdentifier == id })
            let recognizer = try XCTUnwrap(control.gestureRecognizers?.compactMap { $0 as? ImmediateControlTapRecognizer }.first)
            recognizer.activate(control, event: nil)
        }

        // Disable wubi86 and t9 (currently active) — top bar and active mode should immediately sync.
        try tap("quickSettings.mode.wubi86")
        XCTAssertEqual(prefs.enabledModes, [.t9, .pinyin26, .english])

        try tap("quickSettings.mode.t9")
        XCTAssertEqual(prefs.enabledModes, [.pinyin26, .english])
        XCTAssertEqual(prefs.currentMode, .pinyin26)

        // Cannot disable the last remaining enabled mode.
        try tap("quickSettings.mode.english")
        XCTAssertEqual(prefs.enabledModes, [.pinyin26])
        try tap("quickSettings.mode.pinyin26")
        XCTAssertEqual(prefs.enabledModes, [.pinyin26])

        // Re-enable t9.
        try tap("quickSettings.mode.t9")
        XCTAssertEqual(prefs.enabledModes, [.t9, .pinyin26])

        // Switch visual style via icon dock button (cycles through all styles).
        for expected in KeyboardVisualStyle.allCases.dropFirst() {
            try tap("quickSettings.style.toggle")
            XCTAssertEqual(prefs.visualStyle, expected)
        }
        try tap("quickSettings.style.toggle")
        XCTAssertEqual(prefs.visualStyle, .nativePrecision)

        // Toggle traditional Chinese, emoji candidates, and mixed English quick tiles.
        let initialTraditional = prefs.traditionalChinese
        try tap("quickSettings.traditional.toggle")
        XCTAssertEqual(prefs.traditionalChinese, !initialTraditional)

        let initialEmoji = prefs.enableEmojiCandidates
        try tap("quickSettings.emoji.toggle")
        XCTAssertEqual(prefs.enableEmojiCandidates, !initialEmoji)

        let initialMixed = prefs.mixedEnglishInput
        try tap("quickSettings.mixedEnglish.toggle")
        XCTAssertEqual(prefs.mixedEnglishInput, !initialMixed)
    }

    @MainActor
    func testSpaceLongPressActivatesTrackpadAndUndoesTemporarySpace() throws {
        try withKeyboard(.pinyin26) { keyboard, proxy, _ in
            proxy.text = "hello"
            let space = try KeyTap("fn.space", on: keyboard)
            // Touch-down still commits immediately for rapid typing.
            XCTAssertEqual(proxy.text, "hello ")

            // Holding steady past 0.22s activates trackpad and removes the temporary space.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.28))
            XCTAssertEqual(proxy.text, "hello")

            space.point.x -= 26
            keyboard.touchesMoved([space], with: nil)
            keyboard.touchesEnded([space], with: nil)
            XCTAssertEqual(proxy.text, "hello")
        }
    }
}
