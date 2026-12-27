import XCTest
import UIKit
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

final class KeyboardLayoutTests: XCTestCase {
    @MainActor
    func testT9SmileyOpensEmojiAndReturnsToKeyboard() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let smiley = try XCTUnwrap(LayoutDefinitions.t9Cells.first { $0.row == 3 && $0.col == 0 })
        XCTAssertEqual(smiley.sfSymbolName, "face.smiling")
        nine.executePrimaryAction(for: smiley.id)
        root.layoutIfNeeded()

        XCTAssertTrue(nine.isHidden)
        XCTAssertFalse(root.descendants.contains { $0 is TextListDrawerView && !$0.isHidden })
        let drawer = try XCTUnwrap(root.descendants.compactMap { $0 as? SymbolDrawerView }.first)
        XCTAssertFalse(drawer.isHidden)
        let grid = try XCTUnwrap(drawer.subviews.compactMap { $0 as? UICollectionView }.first)
        let buttons = drawer.subviews.compactMap { $0 as? UIButton }
        let first = IndexPath(item: 0, section: 0)
        drawer.collectionView(grid, didSelectItemAt: first)
        XCTAssertEqual(proxy.text, "😀")
        try XCTUnwrap(buttons.first { $0.currentTitle == "爱心" }).sendActions(for: .touchUpInside)
        drawer.collectionView(grid, didSelectItemAt: first)
        XCTAssertEqual(proxy.text, "😀❤️")
        try XCTUnwrap(buttons.first { $0.currentTitle == "返回" }).sendActions(for: .touchUpInside)
        XCTAssertFalse(nine.isHidden)
        XCTAssertTrue(drawer.isHidden)

        nine.executePrimaryAction(for: "t9.sym")
        XCTAssertTrue(drawer.isHidden)
        let symbols = try XCTUnwrap(root.descendants.compactMap { $0 as? SymbolDrawerView }.first { !$0.isHidden })
        XCTAssertTrue(symbols.subviews.contains { ($0 as? UIButton)?.currentTitle == "常用" })
    }

    @MainActor
    func testKeyboardSwitchAnimatesOnlyIncomingKeysAndKeepsThemInteractive() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        let body = try XCTUnwrap(letters.superview)

        func checkSwitch(to type: UIView.Type) throws {
            root.layoutIfNeeded()
            let visible = body.subviews.filter { !$0.isHidden }
            XCTAssertEqual(visible.count, 1)
            let keys = try XCTUnwrap(visible.first)
            XCTAssertTrue(keys.isKind(of: type))
            XCTAssertEqual((body.layer.animation(forKey: kCATransition) as? CATransition)?.type, .fade)
            XCTAssertEqual(keys.layer.animation(forKey: "keyboardLift") != nil, !UIAccessibility.isReduceMotionEnabled)
            XCTAssertEqual(keys.frame, body.bounds)
            XCTAssertNotNil(keys.hitTest(CGPoint(x: 50, y: 30), with: nil))
            body.layer.removeAllAnimations()
            keys.layer.removeAllAnimations()
        }

        root.topBarDidSelectMode(.pinyin26)
        try checkSwitch(to: QwertyKeyboardView.self)
        root.layoutDidRequestMode(.english)
        try checkSwitch(to: QwertyKeyboardView.self)
        root.topBarDidSelectMode(.english)
        root.layoutDidToggleShift()
        XCTAssertNil(body.layer.animation(forKey: kCATransition))
        XCTAssertNil(letters.layer.animation(forKey: "keyboardLift"))
        root.layoutDidTapOpenDrawer(.numbers)
        try checkSwitch(to: NumberPadDrawerView.self)
        root.layoutDidTapOpenDrawer(.symbols)
        try checkSwitch(to: SymbolDrawerView.self)
        root.drawerDidClose()
        try checkSwitch(to: QwertyKeyboardView.self)
    }

    @MainActor
    func testModeSelectionAndAlignment() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.cloudPinyinEnabled = true
        prefs.predictionMode = .online
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let bar = try XCTUnwrap(root.subviews.compactMap { $0 as? TopBarView }.first)
        let brand = try XCTUnwrap(bar.descendants.compactMap { $0 as? UILabel }.first { $0.text == "睡" })
        let group = try XCTUnwrap(brand.superview)
        let buttons = group.subviews.compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.map(\.currentTitle), ["九", "全", "英", "五"])
        XCTAssertFalse(brand.isUserInteractionEnabled)
        XCTAssertFalse(group is UIControl)
        for width in [320, 375, 393, 430, 768] {
            root.frame = CGRect(x: 0, y: 0, width: width, height: 264)
            root.layoutIfNeeded()
            XCTAssertEqual(group.convert(group.bounds, to: bar).minX, 0)
            XCTAssertEqual(brand.bounds.width, brand.bounds.height)
            XCTAssertEqual(brand.layer.cornerRadius, brand.bounds.width / 2)
            XCTAssertGreaterThanOrEqual(brand.bounds.width, 22)
            XCTAssertTrue(brand.clipsToBounds)
            var edge = group.bounds.width / CGFloat(buttons.count + 1)
            XCTAssertEqual(brand.center.x, edge / 2, accuracy: 0.3)
            XCTAssertLessThan(brand.frame.maxX, edge)
            edge = KeyboardThemeResolver.pixelAlign(edge, scale: group.traitCollection.displayScale)
            for button in buttons {
                XCTAssertEqual(button.frame.minX, edge, accuracy: 0.01)
                XCTAssertEqual(button.center.y, brand.center.y)
                XCTAssertGreaterThanOrEqual(button.bounds.width, 26)
                edge = button.frame.maxX
            }
            XCTAssertEqual(edge, group.bounds.width, accuracy: 0.01)
            let icons = bar.descendants.compactMap { $0 as? UIControl }
            let clipboard = try XCTUnwrap(icons.first { $0.accessibilityLabel == "剪贴板" })
            let dismiss = try XCTUnwrap(icons.first { $0.accessibilityLabel == "收起键盘" })
            XCTAssertGreaterThanOrEqual(clipboard.frame.minX, group.frame.maxX)
            XCTAssertEqual(dismiss.frame.maxX, bar.bounds.width, accuracy: 0.01)
            XCTAssertEqual(dismiss.center.y, brand.center.y)
            let brandCenter = group.convert(brand.center, to: bar)
            XCTAssertFalse(bar.hitTest(brandCenter, with: nil) is UIControl)
        }
        for (mode, button) in zip(InputMode.allCases, buttons) {
            button.sendActions(for: .touchUpInside)
            XCTAssertEqual(prefs.currentMode, mode)
            XCTAssertEqual(buttons.filter(\.isSelected), [button])
        }
        XCTAssertFalse(bar.descendants.compactMap { ($0 as? UILabel)?.text }.contains("本地"))
        for enabled: [InputMode] in [[.t9, .pinyin26, .english], [.english], InputMode.allCases, [.t9, .english]] {
            prefs.enabledModes = enabled
            root.syncPreferencesAndTheme()
            root.layoutIfNeeded()
            let visible = buttons.filter { !$0.isHidden }
            XCTAssertEqual(visible.map(\.currentTitle), enabled.map(\.shortTitle))
            XCTAssertEqual(visible.filter(\.isSelected).count, 1)
            XCTAssertEqual(group.bounds.width, CGFloat(enabled.count + 1) * 36)
            for (index, button) in visible.enumerated() {
                XCTAssertEqual(button.frame.minX, CGFloat(index + 1) * 36)
            }
        }
        root.topBarDidSelectMode(.t9)
        root.topBarDidSelectMode(.wubi86)
        root.layoutDidRequestMode(.wubi86)
        XCTAssertEqual(prefs.currentMode, .t9)
    }

    @MainActor
    func testCandidateRowAndExpandedWords() throws {
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 308, height: 42))
        let words = [Candidate(index: 0, text: "今天"), Candidate(index: -100, text: "天气"), Candidate(index: 1, text: "津贴")]
        bar.update(mode: .pinyin26, composition: CompositionState(preedit: "jin tian", candidates: words),
                   items: words, predicting: false, activeDrawer: nil, theme: .light)
        bar.layoutIfNeeded()
        let row = try XCTUnwrap(bar.descendants.compactMap { $0 as? UICollectionView }.first)
        XCTAssertFalse(row.delaysContentTouches)
        XCTAssertTrue(row.canCancelContentTouches)
        XCTAssertEqual(row.bounds.height, 42)
        XCTAssertGreaterThan(row.bounds.width, 200)
        for (i, word) in words.enumerated() {
            let cell = try XCTUnwrap(row.cellForItem(at: IndexPath(item: i, section: 0)))
            let label = try XCTUnwrap(cell.descendants.compactMap { $0 as? UILabel }.first)
            XCTAssertEqual(label.text, word.text)
            XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
            XCTAssertEqual(cell.bounds.height, 40)
            XCTAssertEqual(label.font, UIFont.systemFont(ofSize: 22, weight: i == 0 ? .bold : .semibold))
        }
        // The next composition can have the same number of candidates but entirely new text and widths.
        let next = [Candidate(index: 0, text: "输入法"), Candidate(index: 1, text: "书"), Candidate(index: 2, text: "输")]
        bar.update(mode: .pinyin26, composition: CompositionState(preedit: "shu", candidates: next),
                   items: next, predicting: false, activeDrawer: nil, theme: .light)
        bar.layoutIfNeeded()
        for (i, word) in next.enumerated() {
            let cell = try XCTUnwrap(row.cellForItem(at: IndexPath(item: i, section: 0)))
            let label = try XCTUnwrap(cell.descendants.compactMap { $0 as? UILabel }.first)
            XCTAssertEqual(label.text, word.text)
            XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
        }
        let drawer = CandidateDrawerView(frame: CGRect(x: 0, y: 0, width: 308, height: 174))
        drawer.update(candidates: [Candidate(index: -100, text: "今天天气")], theme: .dark)
        drawer.layoutIfNeeded()
        let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
        let size = drawer.collectionView(grid, layout: grid.collectionViewLayout, sizeForItemAt: IndexPath(item: 0, section: 0))
        XCTAssertGreaterThanOrEqual(size.width, 4 * 20 + 6)
        XCTAssertEqual(size.height, 44)
    }

    @MainActor
    func testGridEdgesAndSpaceBar() throws {
        let nine = T9KeyboardView()
        let numbers = NumberPadDrawerView()
        let letters = QwertyKeyboardView()
        for size in [CGSize(width: 308, height: 174), CGSize(width: 381, height: 210),
                     CGSize(width: 418, height: 270)] {
            for view in [nine, numbers, letters] {
                view.frame = CGRect(origin: .zero, size: size)
                view.layoutIfNeeded()
            }
            func frame(_ view: UIView, _ id: String) throws -> CGRect {
                try XCTUnwrap(view.subviews.compactMap { $0 as? KeyCapView }.first { $0.keyID == id }).frame
            }
            for (t9, number) in [("123", "back"), ("2", "2"), ("del", "del"), ("ret", "ret")] {
                XCTAssertEqual(try frame(nine, "t9." + t9), try frame(numbers, "num." + number))
            }
            let space = try frame(letters, "fn.space")
            XCTAssertEqual(space.midX, letters.bounds.midX, accuracy: 0.3)
            XCTAssertEqual(space.minX, try frame(letters, "qwerty.r").minX, accuracy: 0.01)
            XCTAssertEqual(space.maxX, try frame(letters, "qwerty.u").maxX, accuracy: 0.01)
            XCTAssertEqual(space.maxY, size.height, accuracy: 0.01)

            let keyA = try frame(letters, "qwerty.a")
            let keyS = try frame(letters, "qwerty.s")
            let keyL = try frame(letters, "qwerty.l")
            XCTAssertEqual(keyA.minX, 0, accuracy: 0.01)
            XCTAssertEqual(keyL.maxX, size.width, accuracy: 0.01)
            XCTAssertGreaterThan(keyA.width, keyS.width)
            XCTAssertEqual(keyA.width, keyL.width, accuracy: 0.5)
        }
    }

    @MainActor
    func testT9DirectionalLongPressDisabledForInstantTouchDown() throws {
        let nine = T9KeyboardView(frame: CGRect(x: 0, y: 0, width: 381, height: 210))
        nine.layoutIfNeeded()

        // Directional long-press is disabled so T9 letter and punctuation keys commit on touch-down.
        for composing in [false, true] {
            nine.updateState(activePunctuation: nil, isComposing: composing, pinyinCandidates: [], theme: .light)
            XCTAssertFalse(nine.allowsDirectionalLongPress(for: "t9.2"))
            XCTAssertEqual(nine.gestureKind(for: "t9.2"), .character(primary: "ABC", flickUp: nil))
            XCTAssertEqual(nine.gestureKind(for: "t9.punc"), .character(primary: "，", flickUp: nil))
            XCTAssertTrue(nine.commitsOnPress(for: "t9.2", kind: nine.gestureKind(for: "t9.2")))
            XCTAssertTrue(nine.commitsOnPress(for: "t9.punc", kind: nine.gestureKind(for: "t9.punc")))
            XCTAssertTrue(nine.commitsOnPress(for: "t9.space", kind: nine.gestureKind(for: "t9.space")))
        }
    }

    @MainActor
    func testT9PinyinSidebarAllowsScrollingOverButtons() throws {
        let sidebar = T9PinyinSidebarView(frame: CGRect(x: 0, y: 0, width: 68, height: 210))
        let candidates = ["gan", "han", "gao", "hao", "ga", "ha", "g", "h", "i"].map {
            T9SyllableCandidate(pinyin: $0, digits: "426")
        }
        var selected: T9SyllableCandidate?
        sidebar.onSelectSyllable = { selected = $0 }
        sidebar.update(candidates: candidates, theme: .light)
        sidebar.layoutIfNeeded()

        let scrollView = try XCTUnwrap(sidebar.descendants.compactMap { $0 as? UIScrollView }.first)
        scrollView.layoutIfNeeded()
        let buttons = scrollView.descendants.compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.count, candidates.count)
        XCTAssertGreaterThan(scrollView.contentSize.height, scrollView.bounds.height)
        XCTAssertTrue(scrollView.canCancelContentTouches)
        XCTAssertFalse(scrollView.delaysContentTouches)
        for button in buttons {
            XCTAssertTrue(scrollView.touchesShouldCancel(in: button))
        }

        let actionName = try XCTUnwrap(buttons[3].actions(forTarget: sidebar, forControlEvent: .touchUpInside)?.first)
        sidebar.perform(Selector(actionName), with: buttons[3])
        XCTAssertEqual(selected?.pinyin, "hao")
    }

    @MainActor
    func testTopBarKeepsRawPinyinPreeditDuringCorrection() throws {
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 42))
        let candidates = [
            Candidate(index: 0, text: "你好", comment: "ni hao"),
            Candidate(index: 1, text: "你叫", comment: "ni jiao")
        ]
        let state = CompositionState(preedit: "ni jao", candidates: candidates, hasMoreCandidates: true)
        XCTAssertEqual(state.correctionReading, "ni hao")

        bar.update(
            mode: .pinyin26,
            composition: state,
            items: state.candidates,
            predicting: false,
            activeDrawer: nil,
            theme: .light
        )
        bar.layoutIfNeeded()

        let preeditLabel = try XCTUnwrap(bar.descendants.compactMap { $0 as? UILabel }.first { $0.text == "ni jao" })
        XCTAssertFalse(preeditLabel.isHidden)
        XCTAssertFalse(bar.descendants.compactMap { ($0 as? UILabel)?.text }.contains { $0.contains("→") })
    }
}

private extension UIView {
    var descendants: [UIView] {
        subviews + subviews.flatMap(\.descendants)
    }
}
