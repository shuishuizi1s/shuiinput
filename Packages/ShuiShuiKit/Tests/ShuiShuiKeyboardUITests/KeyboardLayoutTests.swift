import XCTest
import UIKit
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

@MainActor
private final class ControlTouchEvent: UIEvent {
    override var type: UIEvent.EventType { .touches }
}

@MainActor
private final class ControlTouch: UITouch {
    private weak var control: UIView?
    var sampleTime: TimeInterval = 1
    var point: CGPoint = .zero
    override var timestamp: TimeInterval { sampleTime }
    override var view: UIView? { control }
    override func location(in view: UIView?) -> CGPoint { point }
    init(_ control: UIView) {
        self.control = control
        super.init()
    }
}

@MainActor
private func press(_ control: UIControl, whileDown: () throws -> Void = {}) throws {
    let recognizer = try XCTUnwrap(control.gestureRecognizers?.compactMap { $0 as? ImmediateControlTapRecognizer }.first)
    let touch = ControlTouch(control)
    let event = ControlTouchEvent()
    recognizer.touchesBegan([touch], with: event)
    try whileDown()
    recognizer.touchesEnded([touch], with: event)
    // Standalone SwiftPM tests have no UIApplication to dispatch target/action.
    // Call the very same release selector UIKit would send after recognition.
    recognizer.activate(control, event: event)
}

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
        let grid = try XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolGridView }.first)
        let key = try XCTUnwrap(grid.subviews.compactMap { $0 as? SymbolKey }.first)
        XCTAssertTrue(key.accessibilityActivate())
        XCTAssertEqual(proxy.text, "😀")
        try press(XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolCategoryKey }.first { $0.accessibilityLabel == "爱心" }))
        XCTAssertTrue(key.accessibilityActivate())
        XCTAssertEqual(proxy.text, "😀❤️")
        try press(XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolCategoryKey }.first { $0.accessibilityLabel == "返回" }))
        XCTAssertFalse(nine.isHidden)
        XCTAssertTrue(drawer.isHidden)

        nine.executePrimaryAction(for: "t9.sym")
        XCTAssertTrue(drawer.isHidden)
        let symbols = try XCTUnwrap(root.descendants.compactMap { $0 as? SymbolDrawerView }.first { !$0.isHidden })
        XCTAssertTrue(symbols.subviews.contains { $0.accessibilityLabel == "常用" })
    }

    @MainActor
    func testRapidSwitchShowsCurrentKeyboardWithoutStaleFrames() throws {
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
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)

        func checkSwitch(to type: UIView.Type) throws {
            root.layoutIfNeeded()
            let visible = body.subviews.filter { !$0.isHidden }
            XCTAssertEqual(visible.count, 1)
            let keys = try XCTUnwrap(visible.first)
            XCTAssertTrue(keys.isKind(of: type))
            XCTAssertFalse(keys.descendants.contains { $0 is UIVisualEffectView })
            XCTAssertNil(body.layer.animation(forKey: kCATransition))
            XCTAssertNil(keys.layer.animation(forKey: "keyboardLift"))
            XCTAssertEqual(keys.frame, body.bounds)
            XCTAssertNotNil(keys.hitTest(CGPoint(x: 50, y: 30), with: nil))
        }

        root.topBarDidSelectMode(.pinyin26)
        let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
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
        let group = try XCTUnwrap(bar.descendants.compactMap { $0 as? ModeSwitcherView }.first)
        let buttons = group.subviews.compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.map(\.currentTitle), ["九", "全", "英", "五"])
        let icons = bar.descendants.compactMap { $0 as? UIControl }.filter {
            ["剪贴板", "常用短语", "快捷设置", "收起键盘"].contains($0.accessibilityLabel)
        }
        XCTAssertEqual(icons.count, 4)
        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            root.syncPreferencesAndTheme()
            for width in [320, 375, 393, 430, 768] {
                root.frame = CGRect(x: 0, y: 0, width: width, height: 264)
                root.layoutIfNeeded()
                XCTAssertEqual(group.convert(group.bounds, to: bar).minX, 0)
                XCTAssertGreaterThanOrEqual(icons[0].frame.minX, group.frame.maxX)
                for control in buttons + icons {
                    XCTAssertGreaterThanOrEqual(control.bounds.width, 26)
                    let rect = control.convert(control.bounds, to: bar)
                    for x in [rect.minX + 0.5, rect.midX, rect.maxX - 0.5] {
                        for y in [CGFloat(0.5), bar.bounds.midY, bar.bounds.maxY - 0.5] {
                            XCTAssertTrue(bar.hitTest(CGPoint(x: x, y: y), with: nil) === control)
                        }
                    }
                }
                for x in stride(from: CGFloat(0), to: group.bounds.width, by: 0.25) {
                    XCTAssertTrue(group.hitTest(CGPoint(x: x, y: 1), with: nil) is UIButton)
                }
                XCTAssertEqual(bar.hitTest(CGPoint(x: bar.bounds.maxX - 1, y: 1), with: nil)?.accessibilityLabel, "收起键盘")
            }
        }
        for (mode, button) in zip(InputMode.allCases, buttons) {
            try press(button) { XCTAssertEqual(prefs.currentMode, mode) }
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
            XCTAssertEqual(group.bounds.width, CGFloat(enabled.count) * 48 + 4)
            for (index, button) in visible.enumerated() {
                XCTAssertEqual(button.frame.minX, CGFloat(index) * 48 + 4)
            }
            let visibleDividers = (group.layer.sublayers ?? []).filter {
                $0.delegate == nil && !$0.isHidden && $0.bounds.height == 15
            }
            XCTAssertEqual(visibleDividers.count, max(0, enabled.count - 1))
        }
        root.topBarDidSelectMode(.t9)
        root.topBarDidSelectMode(.wubi86)
        root.layoutDidRequestMode(.wubi86)
        XCTAssertEqual(prefs.currentMode, .t9)
    }

    @MainActor
    func testToolbarPressIsImmediateAndEachTouchTogglesOnlyOnce() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        func button(_ label: String) throws -> UIControl {
            try XCTUnwrap(root.descendants.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == label })
        }
        for label in ["剪贴板", "常用短语", "快捷设置"] {
            let control = try button(label)
            try press(control) { XCTAssertTrue(nine.isHidden) }
            XCTAssertTrue(nine.isHidden)
            try press(control) { XCTAssertFalse(nine.isHidden) }
            XCTAssertFalse(nine.isHidden)
            try press(control)
            try press(button(InputMode.t9.displayName)) { XCTAssertFalse(nine.isHidden) }
            XCTAssertFalse(nine.isHidden)
        }
        var dismissals = 0
        root.onDismissKeyboard = { dismissals += 1 }
        let dismiss = try button("收起键盘")
        try press(dismiss) { XCTAssertEqual(dismissals, 1) }
        XCTAssertEqual(dismissals, 1)
        let recognizer = try XCTUnwrap(dismiss.gestureRecognizers?.compactMap { $0 as? ImmediateControlTapRecognizer }.first)
        recognizer.activate(dismiss, event: nil)
        XCTAssertEqual(dismissals, 2)
        dismiss.isEnabled = false
        try press(dismiss)
        XCTAssertEqual(dismissals, 2)
    }

    @MainActor
    func testOverlappingPressesOnSameControlAreIndependent() throws {
        let button = UIControl(frame: CGRect(x: 0, y: 0, width: 60, height: 45))
        var count = 0
        button.installKeyboardPress { count += 1 }
        let recognizer = try XCTUnwrap(button.gestureRecognizers?.compactMap { $0 as? ImmediateControlTapRecognizer }.first)
        let event = ControlTouchEvent()
        XCTAssertTrue(button.isMultipleTouchEnabled)
        let first = ControlTouch(button)
        let second = ControlTouch(button)
        recognizer.touchesBegan([first], with: event)
        recognizer.touchesBegan([second], with: event)
        XCTAssertEqual(count, 2)
        recognizer.touchesEnded([first], with: event)
        XCTAssertTrue(button.isHighlighted)
        recognizer.touchesCancelled([second], with: event)
        XCTAssertFalse(button.isHighlighted)
        recognizer.activate(button, event: event)
        XCTAssertEqual(count, 2)
        let pair: Set<UITouch> = [ControlTouch(button), ControlTouch(button)]
        recognizer.touchesBegan(pair, with: event)
        XCTAssertEqual(count, 4)
        recognizer.touchesEnded(pair, with: event)
        XCTAssertFalse(button.isHighlighted)
    }

    @MainActor
    func testAlternatingToolbarAndModePressesBeforePreviousRelease() throws {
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
        let keyboard = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let button = try XCTUnwrap(root.descendants.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "常用短语" })
        let mode = try XCTUnwrap(root.descendants.compactMap { $0 as? UIButton }.first { $0.currentTitle == "九" })
        let recognizer = try XCTUnwrap(button.gestureRecognizers?.compactMap { $0 as? ImmediateControlTapRecognizer }.first)
        let event = ControlTouchEvent()
        let original = button.convert(button.bounds, to: root)
        let edge = CGPoint(x: original.minX + 0.25, y: original.midY)
        var previous: ControlTouch?
        for index in 0..<100 {
            let touch = ControlTouch(button)
            touch.sampleTime += Double(index) * 0.05
            recognizer.touchesBegan([touch], with: event)
            guard keyboard.isHidden else { return XCTFail("Missed open at press \(index)") }
            XCTAssertEqual(button.convert(button.bounds, to: root), original)
            XCTAssertTrue(root.hitTest(edge, with: nil) === button)
            if let previous { recognizer.touchesEnded([previous], with: event) }
            try press(mode)
            guard !keyboard.isHidden else { return XCTFail("Missed return at press \(index)") }
            previous = touch
        }
        if let previous { recognizer.touchesEnded([previous], with: event) }
        XCTAssertFalse(keyboard.isHidden)
    }

    @MainActor
    func testSymbolCategoriesUpdateBeforeTheNextTouch() throws {
        for style in KeyboardVisualStyle.allCases {
            try checkRapidSymbolSwitches(style: style)
        }
    }

    @MainActor
    private func checkRapidSymbolSwitches(style: KeyboardVisualStyle) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.visualStyle = style
        prefs.enableHaptics = false
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        root.layoutDidTapOpenDrawer(.symbols)
        let symbols = try XCTUnwrap(root.descendants.compactMap { $0 as? SymbolDrawerView }.first { !$0.isHidden })
        let grid = try XCTUnwrap(symbols.subviews.compactMap { $0 as? SymbolGridView }.first)
        let keys = grid.subviews.compactMap { $0 as? SymbolKey }
        XCTAssertEqual(keys.count, 20)
        let categories = LayoutDefinitions.symbolCategories
        let buttons = try categories.map { category in
            try XCTUnwrap(symbols.subviews.compactMap { $0 as? SymbolCategoryKey }.first { $0.accessibilityLabel == category.name })
        }
        let event = ControlTouchEvent()
        let firstKey = try XCTUnwrap(keys.first)
        let center = CGPoint(x: firstKey.bounds.midX, y: firstKey.bounds.midY)
        var expected = ""
        for iteration in 1...120 {
            let index = iteration % categories.count
            let button = buttons[index]
            let target = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
            XCTAssertTrue(root.hitTest(button.convert(target, to: root), with: nil) === button)
            let held = ControlTouch(firstKey)
            held.point = center
            firstKey.touchesBegan([held], with: event)
            try press(button) {
                XCTAssertEqual(buttons.filter(\.isSelected), [button])
                XCTAssertEqual(grid.contentOffset, .zero)
                let items = categories[index].symbols
                XCTAssertEqual(keys.prefix(16).compactMap(\.text), Array(items.prefix(16)))
                XCTAssertEqual(grid.contentSize.height, CGFloat((items.count + 3) / 4) * grid.bounds.height / 4)
                XCTAssertTrue(root.hitTest(firstKey.convert(center, to: root), with: nil) === firstKey)
                firstKey.touchesEnded([held], with: event)
                XCTAssertEqual(proxy.text, expected)
                let fresh = ControlTouch(firstKey)
                fresh.point = center
                firstKey.touchesBegan([fresh], with: event)
                firstKey.touchesEnded([fresh], with: event)
                expected += items[0]
                XCTAssertEqual(proxy.text, expected)
            }
        }
        XCTAssertEqual(symbols.subviews.compactMap { $0 as? UIScrollView }.count, 1)
        XCTAssertEqual(grid.subviews.compactMap { $0 as? SymbolKey }, keys)
        grid.contentOffset.y = 80
        grid.layoutIfNeeded()
        try press(buttons[0])
        XCTAssertEqual(grid.contentOffset, .zero)
        XCTAssertEqual(firstKey.text, "，")
    }

    @MainActor
    func testSymbolGridFollowsScrollThemeAndResize() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 210))
        let drawer = SymbolDrawerView(frame: window.bounds)
        window.addSubview(drawer)
        drawer.apply(theme: .light)
        drawer.layoutIfNeeded()
        let buttons = drawer.subviews.compactMap { $0 as? SymbolCategoryKey }
        let grid = try XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolGridView }.first)
        func select(_ name: String) throws {
            try press(XCTUnwrap(buttons.first { $0.accessibilityLabel == name }))
        }
        for category in LayoutDefinitions.symbolCategories {
            try select(category.name)
            for row in 0...((category.symbols.count + 3) / 4 - 4) {
                grid.contentOffset.y = CGFloat(row) * grid.bounds.height / 4
                grid.layoutIfNeeded()
                for item in 0..<16 {
                    let point = CGPoint(x: (CGFloat(item % 4) + 0.5) * grid.bounds.width / 4,
                                        y: (CGFloat(item / 4) + 0.5) * grid.bounds.height / 4 + grid.contentOffset.y)
                    let key = try XCTUnwrap(grid.hitTest(point, with: nil) as? SymbolKey)
                    XCTAssertEqual(key.text, category.symbols[row * 4 + item])
                }
            }
        }
        XCTAssertGreaterThan(grid.contentOffset.y, 0)
        // A partially scrolled viewport spans five rows, including a recycled row.
        grid.contentOffset.y = grid.bounds.height * 1.125
        grid.layoutIfNeeded()
        let bottom = CGPoint(x: grid.bounds.midX * 0.25, y: grid.bounds.maxY - 3)
        let last = try XCTUnwrap(grid.hitTest(bottom, with: nil) as? SymbolKey)
        XCTAssertEqual(last.text, LayoutDefinitions.symbolCategories[3].symbols[32])
        try select("英文")
        XCTAssertEqual(grid.contentOffset, .zero)
        drawer.frame.size = CGSize(width: 520, height: 192)
        drawer.apply(theme: .seamlessGridDark)
        drawer.layoutIfNeeded()
        try select("数学")
        let key = try XCTUnwrap(grid.hitTest(CGPoint(x: 2, y: 2), with: nil) as? SymbolKey)
        XCTAssertEqual(key.text, "+")
        XCTAssertEqual(key.textColor, UIColor(KeyboardThemeTokens.seamlessGridDark.primaryText))
        XCTAssertEqual(key.bounds.height, 48, accuracy: 0.5)
        XCTAssertEqual(key.bounds.width * 4, grid.bounds.width, accuracy: 1)
    }

    @MainActor
    func testRapidNumberAndSymbolRoundTripsWithFingersStillDown() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.enableHaptics = false
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let event = ControlTouchEvent()
        var release: (() -> Void)?
        func begin(_ key: String, on layout: BaseTouchKeyboardView) throws {
            let rect = try XCTUnwrap(layout.hitRects.first { $0.id == key })
            let touch = ControlTouch(layout)
            touch.point = CGPoint(x: rect.midX, y: rect.midY)
            XCTAssertTrue(root.hitTest(layout.convert(touch.point, to: root), with: nil) === layout)
            let recognizer = try XCTUnwrap(layout.gestureRecognizers?.first)
            recognizer.touchesBegan([touch], with: event)
            release?()
            release = {
                recognizer.touchesEnded([touch], with: event)
                layout.touchesBegan([touch], with: event)
                layout.touchesEnded([touch], with: event)
            }
        }
        for index in 1...50 {
            try begin("t9.123", on: nine)
            let numbers = try XCTUnwrap(root.descendants.compactMap { $0 as? NumberPadDrawerView }.first)
            XCTAssertFalse(numbers.isHidden)
            try begin("num.1", on: numbers)
            XCTAssertEqual(proxy.text, String(repeating: "1", count: index))
            if index.isMultiple(of: 2) {
                try begin("num.back", on: numbers)
                try begin("t9.sym", on: nine)
            } else {
                try begin("num.sym", on: numbers)
            }
            let symbols = try XCTUnwrap(root.descendants.compactMap { $0 as? SymbolDrawerView }.first)
            XCTAssertFalse(symbols.isHidden)
            let back = try XCTUnwrap(symbols.subviews.compactMap { $0 as? SymbolCategoryKey }.first { $0.accessibilityLabel == "返回" })
            try press(back) { XCTAssertFalse(nine.isHidden) }
        }
        release?()
        XCTAssertFalse(nine.isHidden)
        XCTAssertEqual(proxy.text.count, 50)
    }

    @MainActor
    func testEditTargetsCoverKeycapsAndMarginsWithoutStealingNeighbors() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 844, height: 264))
        window.addSubview(root)
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)
        var samples = 0

        func check() throws {
            root.layoutIfNeeded()
            let content = try XCTUnwrap(body.subviews.first { !$0.isHidden })
            let layout = try XCTUnwrap((content as? BaseTouchKeyboardView)
                ?? content.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            let deleteIDs = Set(["t9.del", "fn.delete", "num.del", "sym.del", "list.del"])
            let returnIDs = Set(["t9.ret", "fn.return", "num.ret", "sym.ret", "list.ret"])
            let edits = layout.keyViews.values.filter { deleteIDs.contains($0.keyID) || returnIDs.contains($0.keyID) }
            XCTAssertEqual(edits.count, 2)
            for key in edits {
                XCTAssertFalse(key.isUserInteractionEnabled, key.keyID)
                let rect = try XCTUnwrap(layout.hitRects.first { $0.id == key.keyID })
                let frame = layout.convert(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), to: root)
                XCTAssertFalse(frame.isEmpty)
                key.isPressed = true
                func verify(_ x: CGFloat, _ y: CGFloat, exactKey: Bool = true) throws {
                    let point = CGPoint(x: x, y: y)
                    samples += 1
                    let hit = root.hitTest(point, with: nil)
                    _ = try XCTUnwrap(hit === layout ? hit : nil, "Missed layout for \(key.keyID) at \(point) in \(frame)")
                    let resolved = layout.keyID(at: layout.convert(point, from: root))
                    if exactKey {
                        XCTAssertEqual(resolved, key.keyID, "Wrong key at \(point)")
                    } else {
                        XCTAssertNotNil(resolved, "Nil key at \(point)")
                    }
                }
                let isGuarded = layout.guardedHitKeyIDs().contains(key.keyID)
                for x in stride(from: frame.minX + 0.25, to: frame.maxX, by: 1) {
                    try verify(x, frame.minY + 0.25)
                    try verify(x, frame.maxY - 0.25)
                }
                for y in stride(from: frame.minY + 0.25, to: frame.maxY, by: 1) {
                    try verify(frame.minX + 0.25, y)
                    try verify(frame.midX, y)
                    try verify(frame.maxX - 0.25, y)
                    try verify(root.bounds.maxX - 0.25, y, exactKey: !isGuarded)
                }
                if prefs.visualStyle != .seamlessGrid {
                    try verify(frame.minX - 1, frame.midY, exactKey: !isGuarded)
                    try verify(frame.midX, frame.minY - 1, exactKey: !isGuarded)
                    try verify(frame.midX, frame.maxY + 1, exactKey: !isGuarded)
                }
                key.isPressed = false
            }
            for rect in layout.hitRects {
                let point = layout.convert(CGPoint(x: rect.maxX - 0.25, y: rect.midY), to: root)
                XCTAssertTrue(root.hitTest(point, with: nil) === layout, rect.id)
            }
        }
        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            root.syncPreferencesAndTheme()
            for width in [320, 393, 844] {
                root.frame.size = CGSize(width: width, height: width > 500 ? 196 : 264)
                for mode in InputMode.allCases {
                    root.topBarDidSelectMode(mode)
                    try check()
                }
                for panel in [TopBarDrawerKind.numbers, .symbols, .emoji, .phrases, .clipboard] {
                    root.layoutDidTapOpenDrawer(panel)
                    try check()
                }
                root.drawerDidClose()
            }
        }
        print("Edit target samples: \(samples)")
    }

    @MainActor
    func testBothThemesUseUIKitTargetsBeforeResolvingKeyGaps() throws {
        let keyboard = T9KeyboardView(frame: CGRect(x: 0, y: 0, width: 393, height: 204))
        let overlay = UIControl()
        keyboard.addSubview(overlay)
        for theme in [KeyboardThemeTokens.nativePrecisionLight, .seamlessGridLight] {
            keyboard.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: theme)
            keyboard.layoutIfNeeded()
            let enter = try XCTUnwrap(keyboard.keyViews["t9.ret"])
            let digit = try XCTUnwrap(keyboard.keyViews["t9.9"])
            for cap in [digit, enter] {
                // A frontmost control must win even above an existing key.
                overlay.frame = cap.frame
                overlay.isHidden = false
                XCTAssertTrue(keyboard.hitTest(cap.center, with: nil) === overlay)
                overlay.isHidden = true
                XCTAssertTrue(keyboard.hitTest(cap.center, with: nil) === keyboard)
            }
            let boundary = (digit.frame.maxX + enter.frame.minX) * 0.5
            for offset in [-0.25, 0.25] {
                let point = CGPoint(x: boundary + offset, y: digit.center.y)
                XCTAssertTrue(keyboard.hitTest(point, with: nil) === keyboard)
                XCTAssertEqual(keyboard.keyID(at: point), offset < 0 ? digit.keyID : enter.keyID)
            }
        }
    }

    @MainActor
    func testSeamlessSharedEdgesMatchKeyFrames() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.visualStyle = .seamlessGrid
        prefs.enabledModes = InputMode.allCases
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 844, height: 264))
        window.addSubview(root)
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)
        var count = 0

        func check() throws {
            root.layoutIfNeeded()
            let content = try XCTUnwrap(body.subviews.first { !$0.isHidden })
            let layout = try XCTUnwrap((content as? BaseTouchKeyboardView)
                ?? content.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            XCTAssertTrue(layout.currentTheme.isSeamlessGrid)
            let pixel = 1 / layout.resolvedScale
            if let drawer = content as? SymbolDrawerView {
                let grid = try XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolGridView }.first)
                let keys = grid.subviews.compactMap { $0 as? SymbolKey }.filter { !$0.isHidden }
                let categories = drawer.subviews.compactMap { $0 as? SymbolCategoryKey }
                for key in (keys as [UIView]) + categories {
                    for x in [CGFloat.zero, key.bounds.midX, key.bounds.maxX - pixel] {
                        for y in [CGFloat.zero, key.bounds.midY, key.bounds.maxY - pixel] {
                            let point = key.convert(CGPoint(x: x, y: y), to: root)
                            count += 1
                            guard root.hitTest(point, with: nil) === key else {
                                XCTFail("Missed symbol cell at \(point) in \(key.convert(key.bounds, to: root))")
                                return
                            }
                        }
                    }
                }
            }
            for rect in layout.hitRects {
                let cap = try XCTUnwrap(layout.keyViews[rect.id])
                let frame = cap.frame
                // Include the exact shared edges, corners and the last painted pixel.
                for x in [frame.minX, frame.minX + pixel, frame.midX, frame.maxX - pixel] {
                    for y in [frame.minY, frame.minY + pixel, frame.midY, frame.maxY - pixel] {
                        let point = CGPoint(x: x, y: y)
                        let actual = layout.keyID(at: point)
                        let hit = root.hitTest(layout.convert(point, to: root), with: nil)
                        count += 1
                        guard actual == rect.id, hit === layout else {
                            XCTFail("Expected \(rect.id) at \(point), got \(actual ?? "nil"), target \(String(describing: hit))")
                            return
                        }
                    }
                }
            }
        }
        for width in [320, 393, 844] {
            root.frame.size = CGSize(width: width, height: width > 500 ? 196 : 264)
            for mode in InputMode.allCases {
                root.topBarDidSelectMode(mode)
                try check()
            }
            for panel in [TopBarDrawerKind.numbers, .symbols, .emoji, .phrases, .clipboard] {
                root.layoutDidTapOpenDrawer(panel)
                try check()
            }
            root.drawerDidClose()
        }
        print("Seamless shared edge samples: \(count)")
    }

    @MainActor
    func testSeamlessGlassCoversInputKeysAndSymbolCandidates() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.visualStyle = .seamlessGrid
        prefs.currentMode = .t9
        XCTAssertTrue(prefs.seamlessGlass)
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let enter = try XCTUnwrap(nine.keyViews["t9.ret"])
        let point = enter.convert(CGPoint(x: 2, y: 2), to: root)
        var backdrops: [LetterGlassBackdrop] { root.subviews.compactMap { $0 as? LetterGlassBackdrop } }
        guard #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled else {
            XCTAssertTrue(backdrops.isEmpty)
            XCTAssertFalse(nine.currentTheme.usesSeamlessGlass)
            return
        }
        let backdrop = try XCTUnwrap(backdrops.first)
        XCTAssertTrue(root.subviews.first === backdrop)
        XCTAssertFalse(backdrop.isUserInteractionEnabled)
        XCTAssertEqual(backdrop.alpha, 1)
        let digits = Set((0...9).map { "num.\($0)" } + ["num.dot"])
        func checkCoverage(_ layout: BaseTouchKeyboardView, extraSurface: Bool = false) throws {
            XCTAssertFalse(backdrop.isHidden)
            let clips = backdrop.subviews.filter { !$0.isHidden }
            let hasLetterKeys = layout.keyViews.values.contains { $0.usesLetterFace }
            let keyGroups = layout is QwertyKeyboardView ? 3 : ((layout is NumberPadDrawerView || layout is T9KeyboardView) ? 2 : (hasLetterKeys ? 1 : 0))
            let expectedCount = keyGroups + (extraSurface ? 1 : 0)
            XCTAssertEqual(clips.count, expectedCount)
            XCTAssertTrue(backdrop.subviews.allSatisfy { $0.clipsToBounds })
            for key in layout.keyViews.values {
                let center = layout.convert(key.center, to: backdrop)
                let covered = clips.contains { $0.frame.contains(center) }
                let expected = key.isLetterKey || key.keyID == "t9.punc" || digits.contains(key.keyID)
                    || key.keyID == "t9.space" || key.keyID == "fn.space"
                XCTAssertEqual(covered, expected, key.keyID)
            }
            XCTAssertEqual(backdrop.frame.minY, layout.convert(CGPoint.zero, to: root).y, accuracy: 0.5)
        }
        try checkCoverage(nine)
        for clip in backdrop.subviews {
            let pane = try XCTUnwrap(clip.subviews.first as? UIVisualEffectView)
            let effect = try XCTUnwrap(pane.effect as? UIGlassEffect)
            XCTAssertFalse(effect.isInteractive)
        }
        XCTAssertTrue(nine.currentTheme.usesSeamlessGlass)
        XCTAssertLessThan(nine.currentTheme.gridFaceOpacity, 1)
        XCTAssertTrue(root.hitTest(point, with: nil) === nine)
        XCTAssertEqual(nine.keyID(at: nine.convert(point, from: root)), "t9.ret")
        for drawer in [TopBarDrawerKind.symbols, .emoji, .numbers, .phrases, .clipboard, .quickSettings] {
            root.layoutDidTapOpenDrawer(drawer)
            if drawer == .quickSettings {
                XCTAssertTrue(backdrop.isHidden)
            } else {
                let content = try XCTUnwrap(nine.superview?.subviews.first { !$0.isHidden })
                let layout = try XCTUnwrap((content as? BaseTouchKeyboardView)
                    ?? content.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
                let hasExtra = drawer == .symbols || drawer == .emoji || drawer == .phrases || drawer == .clipboard
                try checkCoverage(layout, extraSurface: hasExtra)
                if drawer == .symbols || drawer == .emoji {
                    let grid = try XCTUnwrap(content.subviews.compactMap { $0 as? SymbolGridView }.first)
                    let viewport = grid.convert(grid.bounds, to: backdrop)
                    let clip = try XCTUnwrap(backdrop.subviews.first { !$0.isHidden && $0.frame == viewport })
                    grid.contentOffset.y = grid.bounds.height / 3
                    grid.layoutIfNeeded()
                    let categoryTitle = drawer == .symbols ? "数学" : "手势"
                    let category = try XCTUnwrap(content.subviews.compactMap { $0 as? SymbolCategoryKey }
                        .first { $0.accessibilityLabel == categoryTitle })
                    try press(category)
                    XCTAssertEqual(clip.frame, viewport)
                    XCTAssertEqual(grid.backgroundColor, nine.currentTheme.gridFace)
                    XCTAssertFalse(clip.isHidden)
                } else if let list = content as? TextListDrawerView {
                    let viewport = list.contentSurface.convert(list.contentSurface.bounds, to: backdrop)
                    let clip = try XCTUnwrap(backdrop.subviews.first { !$0.isHidden && $0.frame == viewport })
                    XCTAssertEqual(list.contentSurface.layer.backgroundColor, nine.currentTheme.gridFace.cgColor)
                    XCTAssertFalse(clip.isHidden)
                }
            }
            root.drawerDidClose()
            XCTAssertFalse(backdrop.isHidden)
            XCTAssertEqual(backdrops.count, 1)
            XCTAssertTrue(backdrops.first === backdrop)
            XCTAssertTrue(root.hitTest(point, with: nil) === nine)
            XCTAssertEqual(nine.keyID(at: nine.convert(point, from: root)), "t9.ret")
        }
        // Switching directly between phrases and clipboard reuses TextListDrawerView
        // while changing whether the right-rail middle key uses letter face.
        root.topBarDidToggleDrawer(.phrases)
        let list = try XCTUnwrap(nine.superview?.subviews.compactMap { $0 as? TextListDrawerView }.first)
        try checkCoverage(list.keyLayout, extraSurface: true)
        root.topBarDidToggleDrawer(.clipboard)
        try checkCoverage(list.keyLayout, extraSurface: true)
        root.topBarDidToggleDrawer(.phrases)
        try checkCoverage(list.keyLayout, extraSurface: true)
        root.drawerDidClose()
        root.frame.size.width = 844
        root.layoutIfNeeded()
        try checkCoverage(nine)
        root.topBarDidSelectMode(.english)
        let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        try checkCoverage(letters)
        XCTAssertEqual(backdrop.frame.width, root.bounds.width, accuracy: 0.5)
        root.topBarDidSelectMode(.t9)
        try checkCoverage(nine)
        prefs.seamlessGlass = false
        XCTAssertFalse(PreferencesStore(defaults: defaults).seamlessGlass)
        root.syncPreferencesAndTheme()
        XCTAssertTrue(backdrops.isEmpty)
        XCTAssertEqual(nine.currentTheme.gridFaceOpacity, 1)
        XCTAssertEqual(nine.currentTheme.functionKeyBackground, RGBAColor(hex: 0x808080, alpha: 0.01))
        prefs.seamlessGlass = true
        root.syncPreferencesAndTheme()
        XCTAssertEqual(backdrops.count, 1)
        prefs.visualStyle = .nativePrecision
        root.syncPreferencesAndTheme()
        XCTAssertTrue(backdrops.isEmpty)
        XCTAssertFalse(nine.currentTheme.usesSeamlessGlass)
    }

    private var seamlessThemes: [KeyboardThemeTokens] {
        [false, true].flatMap { isDark in
            [false, true].map { glass in
                KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: isDark, seamlessGlass: glass)
            }
        }
    }

    @MainActor
    func testSeamlessKeyPaddingHasRenderedPixels() throws {
        // A successful UIView hit test doesn't tell us if the keyboard extension
        // actually paints the padding around a glyph. Sample the composited layers.
        func alpha(_ view: UIView, x: CGFloat, y: CGFloat) throws -> UInt8 {
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.translateBy(x: -x, y: -y)
            view.layer.render(in: context)
            return try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)[3]
        }

        let frame = CGRect(x: 0, y: 0, width: 393, height: 204)
        let nine = T9KeyboardView(frame: frame)
        let symbols = SymbolDrawerView(frame: frame)
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 58))
        for theme in seamlessThemes {
            nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: theme)
            symbols.apply(theme: theme)
            bar.apply(theme: theme)
            for view in [nine as UIView, symbols, bar] { view.layoutIfNeeded() }
            let category = try XCTUnwrap(symbols.subviews.compactMap { $0 as? SymbolCategoryKey }.first { !$0.isSelected })
            let mode = try XCTUnwrap(bar.descendants.compactMap { $0 as? ModeSwitcherView }.first)
            let button = try XCTUnwrap(mode.subviews.compactMap { $0 as? UIButton }.first { !$0.isHidden })
            let icon = try XCTUnwrap(bar.descendants.first { $0.accessibilityLabel == "剪贴板" })
            let edits = ["t9.del", "t9.ret"].compactMap { nine.keyViews[$0] }
            XCTAssertEqual(edits.count, 2)
            for key in edits { key.isPressed = true; key.isPressed = false }
            for control in (edits as [UIView]) + [category, button, icon] {
                let name = control.accessibilityLabel ?? String(describing: type(of: control))
                for x in [CGFloat(4), control.bounds.maxX - 5] {
                    let opacity = try alpha(control, x: x, y: 4)
                    XCTAssertTrue((1...5).contains(opacity), "\(name) padding alpha = \(opacity)/255")
                }
            }
        }
    }

    @MainActor
    func testQwertyAndT9InterKeyGapsHaveRenderedPixelsAndHitTargets() throws {
        func alpha(_ view: UIView, x: CGFloat, y: CGFloat) throws -> UInt8 {
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.translateBy(x: -x, y: -y)
            view.layer.render(in: context)
            return try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)[3]
        }

        let frame = CGRect(x: 0, y: 0, width: 393, height: 204)
        let qwerty = QwertyKeyboardView(frame: frame)
        let nine = T9KeyboardView(frame: frame)
        let gapThemes = KeyboardVisualStyle.allCases
            .filter { $0 != .seamlessGrid }
            .flatMap { style in
                [false, true].map { KeyboardThemeTokens.tokens(style: style, isDark: $0) }
            }

        for theme in gapThemes {
            qwerty.updateState(mode: .pinyin26, shiftState: .off, isComposing: false, theme: theme)
            nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: theme)
            qwerty.layoutIfNeeded()
            nine.layoutIfNeeded()

            let q = try XCTUnwrap(qwerty.keyViews["qwerty.q"])
            let w = try XCTUnwrap(qwerty.keyViews["qwerty.w"])
            let a = try XCTUnwrap(qwerty.keyViews["qwerty.a"])
            let s = try XCTUnwrap(qwerty.keyViews["qwerty.s"])

            let qwertyGapPoints = [
                CGPoint(x: (q.frame.maxX + w.frame.minX) * 0.5, y: q.frame.midY),
                CGPoint(x: q.frame.midX, y: (q.frame.maxY + a.frame.minY) * 0.5),
                CGPoint(x: (a.frame.maxX + s.frame.minX) * 0.5, y: (q.frame.maxY + a.frame.minY) * 0.5),
            ]
            for point in qwertyGapPoints {
                let opacity = try alpha(qwerty, x: point.x, y: point.y)
                XCTAssertTrue((1...5).contains(opacity), "QWERTY gap alpha = \(opacity)/255 for \(theme.style) dark=\(theme.isDark)")
                XCTAssertNotNil(qwerty.keyID(at: point), "QWERTY gap missed hit target at \(point)")
                XCTAssertTrue(qwerty.hitTest(point, with: nil) === qwerty)
            }

            let d2 = try XCTUnwrap(nine.keyViews["t9.2"])
            let d3 = try XCTUnwrap(nine.keyViews["t9.3"])
            let d5 = try XCTUnwrap(nine.keyViews["t9.5"])
            let t9GapPoints = [
                CGPoint(x: (d2.frame.maxX + d3.frame.minX) * 0.5, y: d2.frame.midY),
                CGPoint(x: d2.frame.midX, y: (d2.frame.maxY + d5.frame.minY) * 0.5),
            ]
            for point in t9GapPoints {
                let opacity = try alpha(nine, x: point.x, y: point.y)
                XCTAssertTrue((1...5).contains(opacity), "T9 gap alpha = \(opacity)/255 for \(theme.style) dark=\(theme.isDark)")
                XCTAssertNotNil(nine.keyID(at: point), "T9 gap missed hit target at \(point)")
            }
        }

        // Switching back to seamless grid clears the container underlay.
        qwerty.updateState(mode: .pinyin26, shiftState: .off, isComposing: false, theme: .seamlessGridLight)
        nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: .seamlessGridDark)
        XCTAssertEqual(qwerty.backgroundColor, .clear)
        XCTAssertEqual(nine.backgroundColor, .clear)
    }

    @MainActor
    func testOnlyLetterKeysSkipSeamlessUnderlay() throws {
        let frame = CGRect(x: 0, y: 0, width: 393, height: 204)
        let nine = T9KeyboardView(frame: frame)
        let letters = QwertyKeyboardView(frame: frame)
        let numbers = NumberPadDrawerView(frame: frame)
        let symbols = SymbolDrawerView(frame: frame)
        let emoji = SymbolDrawerView(frame: frame, emoji: true)
        let list = TextListDrawerView(frame: frame)
        let letterIDs = Set((2...9).map { "t9.\($0)" } + "abcdefghijklmnopqrstuvwxyz".map { "qwerty.\($0)" })
        let matchingKeys = Set(["t9.space", "fn.space", "num.dot", "t9.punc"]
            + (0...9).map { "num.\($0)" })
        let neutral = UIColor(RGBAColor(hex: 0x808080, alpha: 0.01))
        for theme in seamlessThemes + [.nativePrecisionLight] {
            nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: theme)
            letters.updateState(mode: .english, shiftState: .off, isComposing: false, theme: theme)
            numbers.apply(theme: theme)
            symbols.apply(theme: theme)
            emoji.apply(theme: theme)
            list.update(items: ["短语"], emptyMessage: "", isClipboard: false, theme: theme)
            let views: [UIView] = [nine, letters, numbers, symbols, emoji, list]
            for view in views { view.layoutIfNeeded() }
            let keys = views.flatMap(\.descendants).compactMap { $0 as? KeyCapView }
            XCTAssertTrue(letterIDs.union(matchingKeys).isSubset(of: Set(keys.map(\.keyID))))
            for key in keys {
                let face = try XCTUnwrap(key.subviews.compactMap { $0 as? GlassSurfaceView }.first)
                let isLetter = letterIDs.contains(key.keyID)
                let functionFace = !isLetter && !matchingKeys.contains(key.keyID) && !key.isAccentStyle
                let needsFill = theme.isSeamlessGrid && !isLetter && !functionFace
                XCTAssertEqual(key.backgroundColor, needsFill ? neutral : .clear, key.keyID)
                if theme.isSeamlessGrid {
                    key.isPressed = true
                    key.isPressed = false
                    let normal = key.isAccentStyle ? UIColor(theme.accentBackground) : theme.gridFace
                    XCTAssertEqual(face.layer.backgroundColor, functionFace ? neutral.cgColor : normal.cgColor, key.keyID)
                    if isLetter { XCTAssertFalse(functionFace, key.keyID) }
                }
            }
            for drawer in [symbols, emoji] {
                let grid = try XCTUnwrap(drawer.subviews.compactMap { $0 as? SymbolGridView }.first)
                let expectedGrid = theme.isSeamlessGrid ? theme.gridFace : .clear
                XCTAssertEqual(grid.backgroundColor, expectedGrid)
                let cells = drawer.descendants.compactMap { $0 as? SymbolKey }.filter { !$0.isHidden }
                XCTAssertFalse(cells.isEmpty)
                for cell in cells {
                    let expected = theme.isSeamlessGrid ? neutral : UIColor(theme.keyBackground)
                    XCTAssertEqual(cell.layer.backgroundColor, expected.cgColor, cell.text ?? "")
                }
            }
            let table = try XCTUnwrap(list.descendants.compactMap { $0 as? UITableView }.first)
            let row = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)))
            XCTAssertEqual(row.backgroundColor, theme.isSeamlessGrid ? neutral : .clear)
            if theme.isSeamlessGrid {
                XCTAssertEqual(list.contentSurface.layer.backgroundColor, theme.gridFace.cgColor)
            } else {
                XCTAssertNil(list.contentSurface.layer.backgroundColor)
            }
            list.update(items: [], emptyMessage: "空", isClipboard: true, theme: theme)
            if theme.isSeamlessGrid {
                XCTAssertEqual(list.contentSurface.layer.backgroundColor, theme.gridFace.cgColor)
            }
            let rail = try XCTUnwrap(list.keyLayout as? TextListRightRailView)
            let clear = try XCTUnwrap(rail.keyViews["list.mid"])
            XCTAssertFalse(clear.usesLetterFace)
        }
    }

    @MainActor
    func testSeamlessPanelButtonsAndCandidatesResetOnThemeChange() throws {
        let frame = CGRect(x: 0, y: 0, width: 393, height: 204)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let settings = QuickSettingsDrawerView(preferences: PreferencesStore(defaults: defaults))
        settings.frame = frame
        let sidebar = T9PinyinSidebarView(frame: CGRect(x: 0, y: 0, width: 68, height: 204))
        let drawer = CandidateDrawerView(frame: frame)
        for theme in seamlessThemes + [.nativePrecisionDark] {
            settings.apply(theme: theme)
            sidebar.update(candidates: [T9SyllableCandidate(pinyin: "hao", digits: "426")], theme: theme)
            drawer.update(candidates: [Candidate(index: 0, text: "好")], theme: theme)
            for view in [settings as UIView, sidebar, drawer] { view.layoutIfNeeded() }
            let buttons = settings.descendants.compactMap { $0 as? UIControl }.filter {
                $0.gestureRecognizers?.contains { $0 is ImmediateControlTapRecognizer } == true
            }
            // Mode tabs, 5 immediate-press quick action tiles (style/transition/traditional/emoji/mixedEnglish) and Done.
            // appSettings uses standard touchUpInside, and four capsule sliders own their own touch surfaces.
            XCTAssertEqual(buttons.count, InputMode.allCases.count + 6)
            for id in ["quickSettings.sound", "quickSettings.haptic", "quickSettings.fontSize", "quickSettings.height"] {
                let slider = try XCTUnwrap(settings.descendants.first { $0.accessibilityIdentifier == id })
                XCTAssertEqual(slider.backgroundColor, theme.controlUnderlay, id)
                XCTAssertTrue(slider.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer } == true)
                XCTAssertTrue(slider.gestureRecognizers?.contains { $0 is UITapGestureRecognizer } == true)
            }
            let syllables = sidebar.descendants.compactMap { $0 as? UIButton }
            XCTAssertEqual(syllables.count, 1)
            for button in buttons + syllables {
                button.isHighlighted = true
                button.isHighlighted = false
                XCTAssertEqual(button.backgroundColor, theme.controlUnderlay, button.accessibilityIdentifier ?? "")
            }
            let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
            XCTAssertEqual(grid.backgroundColor, .clear)
            let cell = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: 0, section: 0)))
            let face = try XCTUnwrap(cell.descendants.compactMap { $0 as? GlassSurfaceView }.first)
            XCTAssertEqual(face.isFlat, theme.isSeamlessGrid)
            if theme.isSeamlessGrid {
                XCTAssertEqual(face.layer.backgroundColor, theme.controlUnderlay.cgColor)
            }
        }
    }

    @MainActor
    func testSeamlessFeedbackKeepsGridAndRestoresCurrentColors() throws {
        let key = KeyCapView(id: "delete")
        key.frame = CGRect(x: 0, y: 0, width: 70, height: 54)
        key.seamlessGridEdges = [.bottom, .right]
        for theme in seamlessThemes {
            key.configure(title: nil, sfSymbolName: "delete.left", pressedSfSymbolName: "delete.left.fill",
                          isFunction: true, theme: theme)
            key.layoutIfNeeded()
            let surface = try XCTUnwrap(key.subviews.compactMap { $0 as? GlassSurfaceView }.first)
            let icons = key.subviews.compactMap { $0 as? UIImageView }
            XCTAssertEqual(icons.count, 2)
            let lines = (surface.layer.sublayers ?? []).filter { !$0.isHidden }
            XCTAssertEqual(lines.count, 2)
            let frames = lines.map(\.frame)
            for down in [true, false, true, false] {
                key.isPressed = down
                let color = down ? theme.keyPressedBackground : theme.functionKeyBackground
                XCTAssertEqual(surface.layer.backgroundColor, UIColor(color).cgColor)
                XCTAssertEqual(icons.filter { !$0.isHidden }.count, 1)
                XCTAssertEqual(icons.first?.isHidden, down)
                XCTAssertEqual(lines.map(\.frame), frames)
                XCTAssertTrue(key.transform.isIdentity)
            }
            key.isPressed = true
            key.configure(title: nil, sfSymbolName: "return", isAccent: true, theme: theme)
            XCTAssertEqual(surface.layer.backgroundColor, UIColor(theme.accentPressedBackground).cgColor)
            key.isPressed = false
            XCTAssertEqual(surface.layer.backgroundColor, UIColor(theme.accentBackground).cgColor)
            key.apply(theme: .nativePrecisionLight)
            XCTAssertFalse(surface.isFlat)
            XCTAssertNil(surface.layer.backgroundColor)
            XCTAssertTrue(lines.allSatisfy(\.isHidden))
        }
    }

    @MainActor
    func testNativePrecisionNonLiveGlassUsesOpaqueKeyColors() throws {
        let key = KeyCapView(id: "a")
        key.frame = CGRect(x: 0, y: 0, width: 40, height: 48)
        let surface = try XCTUnwrap(key.subviews.compactMap { $0 as? GlassSurfaceView }.first)
        let fillView = try XCTUnwrap(surface.subviews.first)

        for theme in [KeyboardThemeTokens.nativePrecisionLight, .nativePrecisionDark] {
            key.configure(title: "a", theme: theme)
            XCTAssertEqual(fillView.backgroundColor, UIColor(theme.keyBackground))

            key.configure(title: "123", isFunction: true, theme: theme)
            XCTAssertEqual(fillView.backgroundColor, UIColor(theme.functionKeyBackground))

            key.configure(title: "发送", isAccent: true, theme: theme)
            XCTAssertEqual(fillView.backgroundColor, UIColor(theme.accentBackground))

            key.isPressed = true
            XCTAssertEqual(fillView.backgroundColor, UIColor(theme.accentPressedBackground))
            key.isPressed = false
        }
    }

    @MainActor
    func testRapidEditsAcrossKeyboardsAndInterruptedTouches() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableHaptics = false
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        let event = ControlTouchEvent()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)

        func exercise(_ deleteID: String, _ returnID: String) throws {
            let content = try XCTUnwrap(body.subviews.first { !$0.isHidden })
            let layout = try XCTUnwrap((content as? BaseTouchKeyboardView)
                ?? content.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            let observer = try XCTUnwrap(layout.gestureRecognizers?.first)
            let deleteRect = try XCTUnwrap(layout.hitRects.first { $0.id == deleteID })
            let returnRect = try XCTUnwrap(layout.hitRects.first { $0.id == returnID })
            let deletes = [ControlTouch(layout), ControlTouch(layout)]
            let returns = [ControlTouch(layout), ControlTouch(layout)]
            var expected = String(repeating: "字", count: 60)
            proxy.text = expected
            var held: ControlTouch?
            for index in 0..<90 {
                let deleting = index < 30 || (index >= 60 && index.isMultiple(of: 2))
                let id = deleting ? deleteID : returnID
                let rect = deleting ? deleteRect : returnRect
                let touch = (deleting ? deletes : returns)[index % 2]
                let point = layout.convert(CGPoint(x: rect.midX, y: rect.midY), to: root)
                let target = CGPoint(x: index.isMultiple(of: 3) ? root.bounds.maxX - 2 : point.x, y: point.y)
                XCTAssertTrue(root.hitTest(target, with: nil) === layout)
                touch.point = layout.convert(target, from: root)
                XCTAssertEqual(layout.keyID(at: touch.point), id)
                touch.sampleTime = ProcessInfo.processInfo.systemUptime + Double(index) * 0.035
                observer.touchesBegan([touch], with: event)
                if deleting { expected.removeLast() } else { expected.append("\n") }
                guard proxy.text == expected else { return XCTFail("Missed \(id) at \(index)") }
                if let held {
                    observer.touchesEnded([held], with: event)
                    layout.touchesBegan([held], with: event)
                    layout.touchesEnded([held], with: event)
                }
                XCTAssertEqual(proxy.text, expected)
                held = touch
            }
            let last = try XCTUnwrap(held)
            // Interrupt without an end callback, then start another contact on the same slot.
            observer.reset()
            XCTAssertFalse(layout.keyViews[returnID]?.isPressed == true)
            last.point = CGPoint(x: returnRect.midX, y: returnRect.midY)
            last.sampleTime += 0.05
            observer.touchesBegan([last], with: event)
            XCTAssertEqual(proxy.text.count, expected.count + 1, returnID)
            observer.touchesEnded([last], with: event)
            let beforeDeletes = proxy.text.count
            let delete = deletes[0]
            delete.point = CGPoint(x: deleteRect.midX, y: deleteRect.midY)
            delete.sampleTime += 0.1
            observer.touchesBegan([delete], with: event)
            observer.reset()
            XCTAssertFalse(layout.keyViews[deleteID]?.isPressed == true)
            delete.sampleTime += 0.05
            observer.touchesBegan([delete], with: event)
            observer.touchesCancelled([delete], with: event)
            XCTAssertEqual(proxy.text.count, beforeDeletes - 2, deleteID)
            // If the view sees lift first, stop the repeat without a second edit.
            delete.sampleTime += 0.05
            observer.touchesBegan([delete], with: event)
            layout.touchesEnded([delete], with: event)
            XCTAssertFalse(layout.keyViews[deleteID]?.isPressed == true)
            observer.touchesEnded([delete], with: event)
            XCTAssertEqual(proxy.text.count, beforeDeletes - 3, deleteID)
        }

        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            prefs.currentMode = .t9
            root.syncPreferencesAndTheme()
            root.layoutIfNeeded()
            try exercise("t9.del", "t9.ret")
            for mode in [InputMode.english, .pinyin26, .wubi86] {
                root.topBarDidSelectMode(mode)
                try exercise("fn.delete", "fn.return")
            }
            for (panel, prefix) in [(TopBarDrawerKind.numbers, "qsym"), (.symbols, "qsym"), (.emoji, "sym"),
                                    (.phrases, "list"), (.clipboard, "list")] {
                root.layoutDidTapOpenDrawer(panel)
                try exercise(prefix + ".del", prefix + ".ret")
            }
            root.topBarDidSelectMode(.t9)
            for (panel, prefix) in [(TopBarDrawerKind.numbers, "num"), (.symbols, "sym")] {
                root.layoutDidTapOpenDrawer(panel)
                try exercise(prefix + ".del", prefix + ".ret")
            }
            root.drawerDidClose()
        }
    }

    @MainActor
    func testReturnHandlesBatchedPressesAndDirectViewDeliveryExactlyOnce() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.enableHaptics = false
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let enter = try XCTUnwrap(nine.keyViews["t9.ret"])
        let returnRect = try XCTUnwrap(nine.hitRects.first { $0.id == "t9.ret" })
        let observer = try XCTUnwrap(nine.gestureRecognizers?.first)
        let event = ControlTouchEvent()
        let a = ControlTouch(nine)
        let b = ControlTouch(nine)
        a.point = CGPoint(x: returnRect.midX, y: returnRect.midY)
        b.point = CGPoint(x: returnRect.midX, y: returnRect.midY)
        b.sampleTime += 0.001
        observer.touchesBegan([a, b], with: event)
        XCTAssertEqual(proxy.text, "\n\n")
        observer.touchesCancelled([a], with: event)
        XCTAssertTrue(enter.isPressed)
        observer.touchesEnded([b], with: event)
        XCTAssertFalse(enter.isPressed)
        // Delayed UIKit echo of the same contacts must not insert more lines.
        nine.touchesBegan([a, b], with: event)
        nine.touchesEnded([a, b], with: event)
        XCTAssertEqual(proxy.text, "\n\n")
        // A new contact arriving solely through UIView must still work.
        a.sampleTime += 0.05
        nine.touchesBegan([a], with: event)
        XCTAssertEqual(proxy.text, "\n\n\n")
        nine.touchesEnded([a], with: event)
        XCTAssertFalse(enter.isPressed)
        withExtendedLifetime(root) {}
    }

    @MainActor
    func testDeleteRepeatStopsOnRecognizerResetAndReturnStillWorks() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableHaptics = false
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let proxy = Proxy()
        proxy.text = String(repeating: "甲", count: 40)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let event = ControlTouchEvent()
        let delRect = try XCTUnwrap(nine.hitRects.first { $0.id == "t9.del" })
        let retRect = try XCTUnwrap(nine.hitRects.first { $0.id == "t9.ret" })
        let recognizer = try XCTUnwrap(nine.gestureRecognizers?.first)
        let held = ControlTouch(nine)
        held.point = CGPoint(x: delRect.midX, y: delRect.midY)
        held.sampleTime = ProcessInfo.processInfo.systemUptime
        recognizer.touchesBegan([held], with: event)
        XCTAssertEqual(proxy.text.count, 39)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertLessThan(proxy.text.count, 39)
        recognizer.reset()
        let remainder = proxy.text
        let touch = ControlTouch(nine)
        touch.point = CGPoint(x: retRect.midX, y: retRect.midY)
        recognizer.touchesBegan([touch], with: event)
        recognizer.touchesEnded([touch], with: event)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertEqual(proxy.text, remainder + "\n")
        withExtendedLifetime((held, root)) {}
    }

    @MainActor
    func testDeleteSwipeLeftClearsCompositionAndStopsRepeat() async throws {
        final class BackspaceEngine: InputEngineProtocol {
            var activeSchemaID: String?
            let isReady = true
            var buffer = ""
            func startIfNeeded() {}
            func selectSchema(_ schemaID: String) -> Bool { activeSchemaID = schemaID; return true }
            func processASCII(_ scalar: UInt32) -> CompositionState {
                if let ch = UnicodeScalar(scalar) { buffer.append(Character(ch)) }
                return CompositionState(preedit: buffer, candidates: [])
            }
            func replaceComposition(with asciiString: String) -> CompositionState {
                buffer = asciiString
                return buffer.isEmpty ? .empty : CompositionState(preedit: buffer, candidates: [])
            }
            func processBackspace() -> CompositionState {
                if !buffer.isEmpty { buffer.removeLast() }
                return buffer.isEmpty ? .empty : CompositionState(preedit: buffer, candidates: [])
            }
            func selectCandidate(at index: Int) -> CompositionState { .empty }
            func fetchCandidates(offset: Int, limit: Int) -> [Candidate] { [] }
            func commitComposition() -> String? { nil }
            func clearComposition() { buffer = "" }
            func handleMemoryWarning() {}
            func syncUserDictionary() {}
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableHaptics = false
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .pinyin26
        let engine = BackspaceEngine()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        proxy.text = "已有文本测试"
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        let qwerty = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        let delRect = try XCTUnwrap(qwerty.hitRects.first { $0.id == "fn.delete" })
        let retRect = try XCTUnwrap(qwerty.hitRects.first { $0.id == "fn.return" })
        let observer = try XCTUnwrap(qwerty.gestureRecognizers?.first)
        let event = ControlTouchEvent()

        // 1. Multi-char composition: press deletes 1 char, swipe left clears the rest without touching host text.
        root.layoutDidTapCharacter("n", isFlick: false)
        root.layoutDidTapCharacter("i", isFlick: false)
        root.layoutDidTapCharacter("h", isFlick: false)
        XCTAssertEqual(engine.buffer, "nih")

        let swipe = ControlTouch(qwerty)
        let startX = delRect.midX
        let startY = delRect.midY
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        XCTAssertEqual(engine.buffer, "ni")
        // Small drift below threshold does not clear.
        swipe.point = CGPoint(x: startX - 20, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(engine.buffer, "ni")
        // Swipe past 28pt threshold clears remaining composition once.
        swipe.point = CGPoint(x: startX - 32, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(engine.buffer, "")
        XCTAssertEqual(proxy.text, "已有文本测试")
        // Further leftward drag or delayed repeat timer must not delete committed host text.
        swipe.point = CGPoint(x: startX - 90, y: startY)
        observer.touchesMoved([swipe], with: event)
        try await Task.sleep(nanoseconds: 380_000_000)
        XCTAssertEqual(proxy.text, "已有文本测试")
        observer.touchesEnded([swipe], with: event)

        // 2. Single-char composition: press clears composition, subsequent swipe left must not eat committed text.
        root.layoutDidTapCharacter("a", isFlick: false)
        XCTAssertEqual(engine.buffer, "a")
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        XCTAssertEqual(engine.buffer, "")
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(proxy.text, "已有文本测试")
        observer.touchesEnded([swipe], with: event)

        // 3. No composition: press deletes 1 + swipe left clears all remaining input before cursor, and stops repeat.
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        XCTAssertEqual(proxy.text, "已有文本测")
        swipe.point = CGPoint(x: startX - 35, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(proxy.text, "")
        try await Task.sleep(nanoseconds: 380_000_000)
        XCTAssertEqual(proxy.text, "")
        observer.touchesEnded([swipe], with: event)

        // 4. Return key swipe left must never trigger delete clear.
        let returnSwipe = ControlTouch(qwerty)
        returnSwipe.point = CGPoint(x: retRect.midX, y: retRect.midY)
        returnSwipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([returnSwipe], with: event)
        returnSwipe.point = CGPoint(x: retRect.midX - 60, y: retRect.midY)
        observer.touchesMoved([returnSwipe], with: event)
        observer.touchesEnded([returnSwipe], with: event)
        XCTAssertEqual(proxy.text, "\n")

        withExtendedLifetime((swipe, returnSwipe, root)) {}
    }

    @MainActor
    func testDeleteSwipeUndoByGestureAndTopBar() throws {
        final class BackspaceEngine: InputEngineProtocol {
            var activeSchemaID: String?
            let isReady = true
            var buffer = ""
            func startIfNeeded() {}
            func selectSchema(_ schemaID: String) -> Bool { activeSchemaID = schemaID; return true }
            func processASCII(_ scalar: UInt32) -> CompositionState {
                if let ch = UnicodeScalar(scalar) { buffer.append(Character(ch)) }
                return CompositionState(preedit: buffer, candidates: [])
            }
            func replaceComposition(with asciiString: String) -> CompositionState {
                buffer = asciiString
                return buffer.isEmpty ? .empty : CompositionState(preedit: buffer, candidates: [])
            }
            func processBackspace() -> CompositionState {
                if !buffer.isEmpty { buffer.removeLast() }
                return buffer.isEmpty ? .empty : CompositionState(preedit: buffer, candidates: [])
            }
            func selectCandidate(at index: Int) -> CompositionState { .empty }
            func fetchCandidates(offset: Int, limit: Int) -> [Candidate] { [] }
            func commitComposition() -> String? { nil }
            func clearComposition() { buffer = "" }
            func handleMemoryWarning() {}
            func syncUserDictionary() {}
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableHaptics = false
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .pinyin26
        let engine = BackspaceEngine()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        proxy.text = "今天晚上一起吃饭吧"
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        let qwerty = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        let delRect = try XCTUnwrap(qwerty.hitRects.first { $0.id == "fn.delete" })
        let observer = try XCTUnwrap(qwerty.gestureRecognizers?.first)
        let undoButton = try XCTUnwrap(root.descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "撤回清空" })
        let undoBar = try XCTUnwrap(undoButton.superview)
        let event = ControlTouchEvent()

        // 1. Swipe left clears committed text, sliding right without lifting restores ALL text including the initial pressed char.
        let swipe = ControlTouch(qwerty)
        let startX = delRect.midX
        let startY = delRect.midY
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        XCTAssertEqual(proxy.text, "今天晚上一起吃饭")
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(proxy.text, "")
        XCTAssertFalse(undoBar.isHidden)
        // Slide further left then back right >= 28pt to undo.
        swipe.point = CGPoint(x: startX - 90, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(proxy.text, "")
        swipe.point = CGPoint(x: startX - 58, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(proxy.text, "今天晚上一起吃饭吧")
        XCTAssertTrue(undoBar.isHidden)
        observer.touchesEnded([swipe], with: event)

        // 2. Swipe left and release leaves top bar undo visible; tapping it restores ALL text without dropping the last char.
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        observer.touchesEnded([swipe], with: event)
        XCTAssertEqual(proxy.text, "")
        XCTAssertFalse(undoBar.isHidden)
        try press(undoButton)
        XCTAssertEqual(proxy.text, "今天晚上一起吃饭吧")
        XCTAssertTrue(undoBar.isHidden)

        // 3. Swipe left during composition, then slide right without lifting restores FULL composition including the initial deleted char.
        root.layoutDidTapCharacter("n", isFlick: false)
        root.layoutDidTapCharacter("i", isFlick: false)
        root.layoutDidTapCharacter("h", isFlick: false)
        XCTAssertEqual(engine.buffer, "nih")
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        XCTAssertEqual(engine.buffer, "ni")
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(engine.buffer, "")
        XCTAssertFalse(undoBar.isHidden)
        swipe.point = CGPoint(x: startX - 8, y: startY)
        observer.touchesMoved([swipe], with: event)
        XCTAssertEqual(engine.buffer, "nih")
        XCTAssertTrue(undoBar.isHidden)
        observer.touchesEnded([swipe], with: event)

        // 4. Typing a new character dismisses the temporary undo bar (also verifies English typing + swipe clear restores all chars).
        root.topBarDidSelectMode(.english)
        proxy.text = ""
        for ch in "hello" {
            root.layoutDidTapCharacter(String(ch), isFlick: false)
        }
        XCTAssertEqual(proxy.text, "hello")
        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        observer.touchesEnded([swipe], with: event)
        XCTAssertEqual(proxy.text, "")
        XCTAssertFalse(undoBar.isHidden)
        try press(undoButton)
        XCTAssertEqual(proxy.text, "hello")
        XCTAssertTrue(undoBar.isHidden)

        swipe.point = CGPoint(x: startX, y: startY)
        swipe.sampleTime = ProcessInfo.processInfo.systemUptime
        observer.touchesBegan([swipe], with: event)
        swipe.point = CGPoint(x: startX - 40, y: startY)
        observer.touchesMoved([swipe], with: event)
        observer.touchesEnded([swipe], with: event)
        XCTAssertFalse(undoBar.isHidden)
        root.layoutDidTapCharacter("a", isFlick: false)
        XCTAssertTrue(undoBar.isHidden)

        withExtendedLifetime((swipe, root)) {}
    }

    @MainActor
    func testLateViewCallbackCannotReopenNumbersAfterReturningToT9() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let key = try XCTUnwrap(nine.hitRects.first { $0.id == "t9.123" })
        let recognizer = try XCTUnwrap(nine.gestureRecognizers?.first)
        let touch = ControlTouch(nine)
        touch.point = CGPoint(x: key.midX, y: key.midY)
        let event = ControlTouchEvent()
        recognizer.touchesBegan([touch], with: event)
        XCTAssertTrue(nine.isHidden)
        root.topBarDidSelectMode(.t9)
        XCTAssertFalse(nine.isHidden)
        touch.sampleTime += 0.5
        recognizer.touchesEnded([touch], with: event)
        nine.touchesBegan([touch], with: event)
        nine.touchesEnded([touch], with: event)
        XCTAssertFalse(nine.isHidden)
    }

    @MainActor
    func testPressOnEveryLayoutAndPanelUsesVisibleKeyMap() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)
        func checkKeys() throws {
            let content = try XCTUnwrap(body.subviews.first { !$0.isHidden })
            let layout = try XCTUnwrap((content as? BaseTouchKeyboardView)
                ?? content.subviews.compactMap { $0 as? BaseTouchKeyboardView }.first)
            XCTAssertFalse(layout.hitRects.isEmpty)
            for key in layout.hitRects {
                for point in [CGPoint(x: key.midX, y: key.midY),
                              CGPoint(x: key.minX + 1, y: key.minY + 1),
                              CGPoint(x: key.maxX - 1, y: key.maxY - 1)] {
                    let hit = root.hitTest(layout.convert(point, to: root), with: nil)
                    XCTAssertTrue(hit === layout, key.id)
                    XCTAssertEqual(layout.keyID(at: point), key.id)
                }
            }
        }
        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            root.syncPreferencesAndTheme()
            root.layoutIfNeeded()
            for mode in InputMode.allCases {
                root.topBarDidSelectMode(mode)
                try checkKeys()
                root.topBarDidToggleDrawer(.numbers)
                try checkKeys()
                root.topBarDidSelectMode(mode)
                XCTAssertEqual(nine.isHidden, mode != .t9)
                try checkKeys()
            }
            for drawer in [TopBarDrawerKind.symbols, .emoji, .clipboard, .phrases] {
                root.topBarDidToggleDrawer(drawer)
                try checkKeys()
            }
            root.drawerDidClose()
        }
    }

    @MainActor
    func testExpandAndCollapseOnPressPreservesComposition() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutDidTapCharacter("j", isFlick: false)
        root.layoutIfNeeded()
        let button = try XCTUnwrap(root.descendants.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "展开候选" })
        let keyboard = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        try press(button) { XCTAssertTrue(keyboard.isHidden) }
        XCTAssertEqual(button.accessibilityLabel, "收起候选")
        try press(button) { XCTAssertFalse(keyboard.isHidden) }
        XCTAssertEqual(button.accessibilityLabel, "展开候选")
        XCTAssertTrue(root.composition.isComposing)
    }

    @MainActor
    func testSeamlessToolbarSelectionMatchesModeUnderline() throws {
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let switcher = try XCTUnwrap(bar.descendants.compactMap { $0 as? ModeSwitcherView }.first)
        let modeLine = try XCTUnwrap(switcher.subviews.compactMap { $0 as? TopBarSelectionView }.first)
        let buttons = bar.descendants.compactMap { $0 as? UIControl }.filter {
            $0.subviews.contains { $0 is TopBarSelectionView }
        }
        XCTAssertEqual(buttons.count, 4)
        let states: [(TopBarDrawerKind?, String?)] = [
            (.clipboard, "剪贴板"), (.phrases, "常用短语"), (.quickSettings, "快捷设置"), (nil, nil)
        ]
        for theme in [KeyboardThemeTokens.seamlessGridLight, .seamlessGridDark] {
            for (drawer, label) in states {
                bar.update(mode: .t9, composition: .empty, items: [], predicting: false,
                           activeDrawer: drawer, theme: theme)
                bar.layoutIfNeeded()
                for button in buttons {
                    let line = try XCTUnwrap(button.subviews.compactMap { $0 as? TopBarSelectionView }.first)
                    XCTAssertEqual(line.isHidden, button.accessibilityLabel != label)
                    guard !line.isHidden else { continue }
                    XCTAssertEqual(line.frame.midX, button.bounds.midX, accuracy: 0.01)
                    XCTAssertEqual(line.frame.minX, 7, accuracy: 0.01)
                    XCTAssertEqual(line.frame.height, 2)
                    XCTAssertEqual(line.convert(line.bounds, to: bar).maxY, modeLine.convert(modeLine.bounds, to: bar).maxY)
                    XCTAssertEqual(line.backgroundColor, modeLine.backgroundColor)
                    XCTAssertEqual(line.layer.maskedCorners, modeLine.layer.maskedCorners)
                    button.isHighlighted = true
                    button.isHighlighted = false
                    XCTAssertFalse(line.isHidden)
                    XCTAssertEqual(button.backgroundColor, UIColor(theme.functionKeyBackground))
                }
            }
        }
    }

    @MainActor
    func testCandidateRowAndExpandedWords() throws {
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 308, height: 58))
        let words = [Candidate(index: 0, text: "今天"), Candidate(index: -100, text: "天气"), Candidate(index: 1, text: "津贴")]
        bar.update(mode: .pinyin26, composition: CompositionState(preedit: "jin tian", candidates: words),
                   items: words, predicting: false, activeDrawer: nil, theme: .light)
        bar.layoutIfNeeded()
        let row = try XCTUnwrap(bar.descendants.compactMap { $0 as? UICollectionView }.first)
        let preeditLabel = try XCTUnwrap(bar.descendants.compactMap { $0 as? UILabel }.first { $0.text == "jin tian" })
        let rowFrame = row.convert(row.bounds, to: bar)
        let preeditFrame = preeditLabel.convert(preeditLabel.bounds, to: bar)
        XCTAssertFalse(row.delaysContentTouches)
        XCTAssertTrue(row.canCancelContentTouches)
        XCTAssertEqual(preeditFrame.height, 19, accuracy: 0.5)
        XCTAssertLessThanOrEqual(preeditFrame.maxY, rowFrame.minY + 0.5)
        XCTAssertEqual(rowFrame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(row.bounds.height, 39, accuracy: 0.5)
        XCTAssertGreaterThan(row.bounds.width, 250)
        for theme in [KeyboardThemeTokens.nativePrecisionLight, .seamlessGridLight] {
            bar.update(mode: .pinyin26, composition: CompositionState(preedit: "jin tian", candidates: words),
                       items: words, predicting: false, activeDrawer: nil, theme: theme)
            bar.layoutIfNeeded()
            for (i, word) in words.enumerated() {
                let cell = try XCTUnwrap(row.cellForItem(at: IndexPath(item: i, section: 0)))
                let label = try XCTUnwrap(cell.descendants.compactMap { $0 as? UILabel }.first)
                XCTAssertEqual(label.text, word.text)
                XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
                XCTAssertEqual(cell.bounds.height, theme.isSeamlessGrid ? 39 : 35, accuracy: 0.5)
                XCTAssertEqual(label.font, UIFont.systemFont(ofSize: 20, weight: i == 0 ? .semibold : .regular))
            }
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
    func testT9LangKeyAlignsWithQwertyAndRoundTripsMode() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)

        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            root.syncPreferencesAndTheme()
            for width: CGFloat in [320, 393, 430] {
                root.frame = CGRect(x: 0, y: 0, width: width, height: 264)
                root.topBarDidSelectMode(.t9)
                root.layoutIfNeeded()
                let t9Space = try XCTUnwrap(nine.keyViews["t9.space"]).frame
                let t9Lang = try XCTUnwrap(nine.keyViews["t9.lang"]).frame
                let t9Ret = try XCTUnwrap(nine.keyViews["t9.ret"]).frame

                root.topBarDidSelectMode(.english)
                root.layoutIfNeeded()
                let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
                let qwLang = try XCTUnwrap(letters.keyViews["fn.lang"]).frame

                XCTAssertLessThanOrEqual(t9Space.maxX, t9Lang.minX + 0.01)
                XCTAssertLessThanOrEqual(t9Lang.maxX, t9Ret.minX + 0.01)
                XCTAssertGreaterThanOrEqual(t9Lang.width, 38.5)
                if width >= 393 {
                    XCTAssertEqual(t9Lang.minX, qwLang.minX, accuracy: 0.5)
                }
            }
        }

        // T9 -> 中/英 -> English -> 中/英 -> T9
        root.topBarDidSelectMode(.t9)
        nine.executePrimaryAction(for: "t9.lang")
        XCTAssertEqual(prefs.currentMode, .english)
        let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        letters.executePrimaryAction(for: "fn.lang")
        XCTAssertEqual(prefs.currentMode, .t9)

        // Pinyin26 -> 中/英 -> English -> 中/英 -> Pinyin26
        root.topBarDidSelectMode(.pinyin26)
        letters.executePrimaryAction(for: "fn.lang")
        XCTAssertEqual(prefs.currentMode, .english)
        letters.executePrimaryAction(for: "fn.lang")
        XCTAssertEqual(prefs.currentMode, .pinyin26)

        // Wubi86 -> 中/英 -> English -> 中/英 -> Wubi86
        root.topBarDidSelectMode(.wubi86)
        letters.executePrimaryAction(for: "fn.lang")
        XCTAssertEqual(prefs.currentMode, .english)
        letters.executePrimaryAction(for: "fn.lang")
        XCTAssertEqual(prefs.currentMode, .wubi86)
    }

    @MainActor
    func testT9DirectionalLongPressGatingAndPopupBounds() throws {
        let nine = T9KeyboardView(frame: CGRect(x: 0, y: 0, width: 381, height: 210))
        nine.layoutIfNeeded()

        // When idle (not composing), T9 letter & punctuation keys enable directional long-press
        nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], theme: .light)
        XCTAssertTrue(nine.allowsDirectionalLongPress(for: "t9.2"))
        let idleDigitKind = nine.gestureKind(for: "t9.2")
        XCTAssertEqual(
            idleDigitKind,
            .directionalCharacter(primary: "ABC", options: DirectionalLongPressOptions(left: "a", up: "b", right: "c"))
        )
        XCTAssertFalse(nine.commitsOnPress(for: "t9.2", kind: idleDigitKind))
        let idlePuncKind = nine.gestureKind(for: "t9.punc")
        XCTAssertEqual(
            idlePuncKind,
            .directionalCharacter(primary: "，", options: DirectionalLongPressOptions(left: "，", up: "。", right: "？", down: "！"))
        )
        XCTAssertFalse(nine.commitsOnPress(for: "t9.punc", kind: idlePuncKind))
        XCTAssertTrue(nine.commitsOnPress(for: "t9.space", kind: nine.gestureKind(for: "t9.space")))

        // While composing Chinese, directional long-press is disabled so taps commit on touch-down
        nine.updateState(activePunctuation: nil, isComposing: true, pinyinCandidates: [], theme: .light)
        XCTAssertFalse(nine.allowsDirectionalLongPress(for: "t9.2"))
        XCTAssertEqual(nine.gestureKind(for: "t9.2"), .character(primary: "ABC", flickUp: nil))
        XCTAssertEqual(nine.gestureKind(for: "t9.punc"), .character(primary: "，", flickUp: nil))
        XCTAssertTrue(nine.commitsOnPress(for: "t9.2", kind: nine.gestureKind(for: "t9.2")))
        XCTAssertTrue(nine.commitsOnPress(for: "t9.punc", kind: nine.gestureKind(for: "t9.punc")))
        XCTAssertTrue(nine.commitsOnPress(for: "t9.space", kind: nine.gestureKind(for: "t9.space")))

        // Verify iOS-style connected T/cross overlay fits inside container bounds and anchors on keyFrame
        let hostBounds = CGRect(x: 0, y: 0, width: 393, height: 264)
        let bubble = KeyPopupBubbleView()
        let puncKeyFrame = CGRect(x: 78, y: 50, width: 74, height: 47)
        let puncOptions = DirectionalLongPressOptions(left: "，", up: "。", right: "？", down: "！")
        bubble.showDirectional(options: puncOptions, selected: .down, centerTitle: ",。?!", above: puncKeyFrame, in: hostBounds, theme: .light)
        XCTAssertFalse(bubble.isHidden)
        XCTAssertTrue(hostBounds.contains(bubble.frame))
        XCTAssertTrue(bubble.frame.contains(puncKeyFrame))

        let jklKeyFrame = CGRect(x: 159, y: 104, width: 74, height: 47)
        let jklOptions = DirectionalLongPressOptions(left: "j", up: "k", right: "l")
        bubble.showDirectional(options: jklOptions, selected: .left, centerTitle: "JKL", above: jklKeyFrame, in: hostBounds, theme: .light)
        XCTAssertTrue(hostBounds.contains(bubble.frame))
        XCTAssertTrue(bubble.frame.contains(jklKeyFrame))
        XCTAssertEqual(bubble.frame.maxY, jklKeyFrame.maxY, accuracy: 0.5)

        let pqrsKeyFrame = CGRect(x: 78, y: 158, width: 74, height: 47)
        let pqrsOptions = DirectionalLongPressOptions(left: "p", up: "q", right: "r", down: "s")
        bubble.showDirectional(options: pqrsOptions, selected: .up, centerTitle: "PQRS", above: pqrsKeyFrame, in: hostBounds, theme: .dark)
        XCTAssertTrue(hostBounds.contains(bubble.frame))
        XCTAssertTrue(bubble.frame.contains(pqrsKeyFrame))
        XCTAssertGreaterThan(bubble.frame.maxY, pqrsKeyFrame.maxY)
    }

    @MainActor
    func testKeyPopupBubbleThemeCoherenceAndDirectionalFocusDimming() {
        let hostBounds = CGRect(x: 0, y: 0, width: 393, height: 264)
        let keyFrame = CGRect(x: 160, y: 110, width: 34, height: 44)
        let bubble = KeyPopupBubbleView()

        // Glass theme keeps shadow and GlassSurfaceView visible
        bubble.show(text: "G", above: keyFrame, in: hostBounds, isAccent: false, theme: .nativePrecisionLight)
        XCTAssertGreaterThan(bubble.layer.shadowOpacity, 0)
        XCTAssertFalse(bubble.descendants.compactMap { $0 as? GlassSurfaceView }.first?.isHidden ?? true)

        // Pure-flat themes drop shadow and hide GlassSurfaceView across normal, flick, and status pill modes
        for flatTheme in [KeyboardThemeTokens.nativeFlatLight, .graphiteBraunDark, .titaniumMatteDark] {
            bubble.show(text: "G", above: keyFrame, in: hostBounds, isAccent: false, theme: flatTheme)
            XCTAssertEqual(bubble.layer.shadowOpacity, 0, "Expected zero shadow for \(flatTheme.style)")
            XCTAssertTrue(bubble.descendants.compactMap { $0 as? GlassSurfaceView }.first?.isHidden ?? false)

            bubble.show(text: "5", above: keyFrame, in: hostBounds, isAccent: true, theme: flatTheme)
            XCTAssertEqual(bubble.layer.shadowOpacity, 0)

            bubble.showStatusPill(
                symbolName: "trash.fill",
                text: "已清空",
                tintColor: .systemRed,
                above: keyFrame,
                in: hostBounds,
                theme: flatTheme
            )
            XCTAssertEqual(bubble.layer.shadowOpacity, 0)
            XCTAssertTrue(bubble.descendants.compactMap { $0 as? GlassSurfaceView }.first?.isHidden ?? false)
        }

        // Directional focus dimming: selected stays 1.0, unselected directions dim below 0.6
        let options = DirectionalLongPressOptions(left: "，", up: "。", right: "？", down: "！")
        bubble.showDirectional(options: options, selected: .up, centerTitle: ",。?!", above: keyFrame, in: hostBounds, theme: .light)
        let dirLabels = bubble.descendants.compactMap { $0 as? UILabel }.filter { ["，", "。", "？", "！"].contains($0.text) }
        XCTAssertEqual(dirLabels.count, 4)
        let selectedLabel = dirLabels.first { $0.text == "。" }
        let unselectedLabels = dirLabels.filter { $0.text != "。" }
        XCTAssertEqual(selectedLabel?.alpha ?? 0, 1.0, accuracy: 0.01)
        for label in unselectedLabels {
            XCTAssertLessThan(label.alpha, 0.6)
        }

        // Clearing selection restores all directional labels to full alpha
        bubble.showDirectional(options: options, selected: nil, centerTitle: ",。?!", above: keyFrame, in: hostBounds, theme: .light)
        for label in dirLabels {
            XCTAssertEqual(label.alpha, 1.0, accuracy: 0.01)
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
    func testT9CandidateDrawerSingleCharFilterButtonAndBackfill() throws {
        final class MockDrawerDelegate: KeyboardDrawerDelegate {
            var selectedIndex: Int?
            var fetchedOffsets: [Int] = []
            func drawerDidInsertText(_ text: String) {}
            func drawerDidDeleteSingle() {}
            func drawerDidTapSpace() {}
            func drawerDidTapReturn() {}
            func drawerDidSelectCandidate(at index: Int) { selectedIndex = index }
            func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {}
            func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate] {
                fetchedOffsets.append(currentCount)
                guard currentCount == 4 else { return [] }
                return [
                    Candidate(index: 4, text: "窝"),
                    Candidate(index: 5, text: "我们一起"),
                    Candidate(index: 6, text: "卧")
                ]
            }
            func drawerDidClearClipboard() {}
            func drawerDidClose() {}
            func drawerDidUpdatePreferences() {}
            func drawerDidRequestOpenAppSettings() {}
        }

        let delegate = MockDrawerDelegate()
        let drawer = CandidateDrawerView(frame: CGRect(x: 0, y: 0, width: 375, height: 216))
        drawer.delegate = delegate
        let syllables = [T9SyllableCandidate(pinyin: "wo", digits: "96", isSelected: true)]
        let initialCandidates = [
            Candidate(index: 0, text: "我们"),
            Candidate(index: 1, text: "我"),
            Candidate(index: 2, text: "😊"),
            Candidate(index: 3, text: "握")
        ]
        drawer.update(candidates: initialCandidates, pinyinCandidates: syllables, theme: .light)
        drawer.layoutIfNeeded()

        let sidebar = try XCTUnwrap(drawer.descendants.compactMap { $0 as? T9PinyinSidebarView }.first)
        XCTAssertTrue(sidebar.showsSingleCharFilter)
        XCTAssertFalse(sidebar.isSingleCharFilterActive)
        XCTAssertEqual(drawer.displayedCandidates.map(\.text), ["我们", "我", "😊", "握"])

        let filterButton = try XCTUnwrap(sidebar.descendants.compactMap { $0 as? UIButton }.first { $0.title(for: .normal) == "单字" })
        XCTAssertFalse(filterButton.isHidden)
        XCTAssertGreaterThan(filterButton.frame.height, 28)

        let actionName = try XCTUnwrap(filterButton.actions(forTarget: sidebar, forControlEvent: .touchUpInside)?.first)
        sidebar.perform(Selector(actionName))
        XCTAssertTrue(drawer.singleCharFilterActive)
        XCTAssertTrue(sidebar.isSingleCharFilterActive)
        XCTAssertEqual(delegate.fetchedOffsets, [4, 7])
        XCTAssertEqual(drawer.displayedCandidates.map(\.text), ["我", "握", "窝", "卧"])
        XCTAssertEqual(drawer.displayedCandidates.map(\.index), [1, 3, 4, 6])

        let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
        drawer.collectionView(grid, didSelectItemAt: IndexPath(item: 2, section: 0))
        XCTAssertEqual(delegate.selectedIndex, 4)

        drawer.resetSingleCharFilter()
        XCTAssertFalse(drawer.singleCharFilterActive)
        XCTAssertFalse(sidebar.isSingleCharFilterActive)
        XCTAssertEqual(drawer.displayedCandidates.map(\.text), ["我们", "我", "😊", "握", "窝", "我们一起", "卧"])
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

    @MainActor
    func testCustomCandidateFontSizeUpdatesTopBarAndDrawer() throws {
        let bar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 58))
        let words = [Candidate(index: 0, text: "火锅"), Candidate(index: 1, text: "活过")]
        let state = CompositionState(preedit: "huo guo", candidates: words)
        bar.update(mode: .pinyin26, composition: state, items: words, predicting: false,
                   activeDrawer: nil, theme: .light, candidateFontSize: 24)
        bar.layoutIfNeeded()

        let row = try XCTUnwrap(bar.descendants.compactMap { $0 as? UICollectionView }.first)
        let firstCell = try XCTUnwrap(row.cellForItem(at: IndexPath(item: 0, section: 0)))
        let firstLabel = try XCTUnwrap(firstCell.descendants.compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(firstLabel.font, UIFont.systemFont(ofSize: 24, weight: .semibold))

        let drawer = CandidateDrawerView(frame: CGRect(x: 0, y: 0, width: 308, height: 174))
        drawer.update(candidates: [Candidate(index: 0, text: "今天天气")], theme: .light, candidateFontSize: 24)
        drawer.layoutIfNeeded()
        let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
        let size = drawer.collectionView(grid, layout: grid.collectionViewLayout, sizeForItemAt: IndexPath(item: 0, section: 0))
        XCTAssertGreaterThan(size.height, 44)
    }

    @MainActor
    func testPanelTransitionStylePersistenceAndVectors() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)

        XCTAssertEqual(prefs.panelTransitionStyle, .tactileSpring)
        var seen: [PanelTransitionStyle] = [prefs.panelTransitionStyle]
        for _ in 0..<(PanelTransitionStyle.allCases.count - 1) {
            prefs.panelTransitionStyle = prefs.panelTransitionStyle.nextStyle
            seen.append(prefs.panelTransitionStyle)
        }
        XCTAssertEqual(seen, PanelTransitionStyle.allCases)
        XCTAssertEqual(prefs.panelTransitionStyle.nextStyle, .tactileSpring)

        let modes: [InputMode] = [.t9, .pinyin26, .english]
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .keyboard(.t9), to: .keyboard(.pinyin26), enabledModes: modes),
            .horizontal(direction: 1)
        )
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .keyboard(.english), to: .keyboard(.t9), enabledModes: modes),
            .horizontal(direction: -1)
        )
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .keyboard(.t9), to: .drawer(.clipboard), enabledModes: modes),
            .fromTop
        )
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .drawer(.quickSettings), to: .keyboard(.t9), enabledModes: modes),
            .toTop
        )
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .keyboard(.pinyin26), to: .drawer(.numbers), enabledModes: modes),
            .fromBottom
        )
        XCTAssertEqual(
            PanelTransitionVector.resolve(from: .drawer(.symbols), to: .keyboard(.pinyin26), enabledModes: modes),
            .toBottom
        )
    }

    @MainActor
    func testAllFourPanelTransitionStylesPreserveSingleVisiblePanelAndHitTest() throws {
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

        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let body = try XCTUnwrap(nine.superview)

        for style in PanelTransitionStyle.allCases {
            prefs.panelTransitionStyle = style
            root.topBarDidSelectMode(.pinyin26)
            root.layoutIfNeeded()
            let letters = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")
            XCTAssertEqual(letters.frame, body.bounds, "style=\(style)")

            // Same-surface switches (全拼 -> 英文 -> 五笔) stay on the live QWERTY surface without full-panel transition animation.
            root.topBarDidSelectMode(.english)
            XCTAssertNil(letters.layer.animation(forKey: "com.shuishui.panelTransition"), "style=\(style)")
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")
            root.topBarDidSelectMode(.wubi86)
            XCTAssertNil(letters.layer.animation(forKey: "com.shuishui.panelTransition"), "style=\(style)")
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")

            root.topBarDidToggleDrawer(.quickSettings)
            root.layoutIfNeeded()
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")

            root.layoutDidTapOpenDrawer(.numbers)
            root.layoutIfNeeded()
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")

            root.drawerDidClose()
            root.layoutIfNeeded()
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")
            XCTAssertFalse(letters.isHidden, "style=\(style)")
            XCTAssertNotNil(letters.hitTest(CGPoint(x: 50, y: 30), with: nil), "style=\(style)")

            root.topBarDidSelectMode(.t9)
            root.layoutIfNeeded()
            XCTAssertEqual(body.subviews.filter { !$0.isHidden }.count, 1, "style=\(style)")
        }
    }

    @MainActor
    func testModeSwitcherHasNoTransparentDeadZonesAcrossAllThemes() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        let bar = try XCTUnwrap(root.subviews.compactMap { $0 as? TopBarView }.first)
        let switcher = try XCTUnwrap(bar.descendants.compactMap { $0 as? ModeSwitcherView }.first)
        let buttons = switcher.subviews.compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.count, InputMode.allCases.count)

        for style in KeyboardVisualStyle.allCases {
            prefs.visualStyle = style
            root.syncPreferencesAndTheme()
            root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
            root.layoutIfNeeded()

            var rootAlpha: CGFloat = 0
            XCTAssertTrue(root.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &rootAlpha) == true, "style=\(style)")
            XCTAssertGreaterThanOrEqual(rootAlpha, 0.01, "Keyboard root view must carry >=1% underlay to prevent dead zones, style=\(style)")

            for button in buttons {
                var alpha: CGFloat = 0
                XCTAssertTrue(button.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha) == true, "style=\(style)")
                XCTAssertGreaterThanOrEqual(alpha, 0.01, "Mode button must carry >=1% fill to avoid iOS remote hit-test dead zones, style=\(style)")
            }

            // Sweep the entire toolbar width including left/right outer padding and the gap between 五 and 剪贴板.
            for y in [CGFloat(0.5), bar.frame.minY + 1, bar.frame.midY, bar.frame.maxY - 0.5] {
                for x in stride(from: CGFloat(0.5), to: root.bounds.width - 0.5, by: 4.0) {
                    let hit = root.hitTest(CGPoint(x: x, y: y), with: nil)
                    XCTAssertTrue(hit is UIControl, "Dead zone at (\(x), \(y)) in style=\(style), hit=\(String(describing: hit))")
                }
            }
        }
    }

    @MainActor
    func testCandidateDrawerMixedWidthRowsHaveContinuousGridBorders() throws {
        let drawer = CandidateDrawerView(frame: CGRect(x: 0, y: 0, width: 393, height: 220))
        let words = [
            "问蓝军", "问兰军", "文兰军",
            "文蓝军", "温岚", "问",
            "文", "温", "闻", "稳",
            "吻", "纹", "雯", "蚊"
        ]
        let candidates = words.enumerated().map { Candidate(index: $0.offset, text: $0.element) }
        let syllables = [
            T9SyllableCandidate(pinyin: "kun", digits: "586"),
            T9SyllableCandidate(pinyin: "lun", digits: "586"),
            T9SyllableCandidate(pinyin: "jun", digits: "586")
        ]

        drawer.update(
            candidates: candidates,
            pinyinCandidates: syllables,
            theme: .light,
            candidateFontSize: 22
        )
        drawer.layoutIfNeeded()

        let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
        grid.layoutIfNeeded()
        XCTAssertGreaterThan(grid.bounds.width, 200)

        let frames: [CGRect] = try (0..<candidates.count).map { index in
            let attrs = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
            return attrs.frame
        }

        let groupedRows = Dictionary(grouping: frames) { Int(($0.minY * 10).rounded()) }
        let sortedRowKeys = groupedRows.keys.sorted()
        XCTAssertGreaterThanOrEqual(sortedRowKeys.count, 3)

        var previousRowMaxY: CGFloat?
        for (rowIndex, key) in sortedRowKeys.enumerated() {
            let rowFrames = try XCTUnwrap(groupedRows[key]).sorted { $0.minX < $1.minX }
            XCTAssertEqual(rowFrames[0].minX, 0, accuracy: 0.001, "row \(rowIndex) should start at left edge")

            for i in 1..<rowFrames.count {
                XCTAssertEqual(
                    rowFrames[i].minX,
                    rowFrames[i - 1].maxX,
                    accuracy: 0.001,
                    "row \(rowIndex) item \(i) should touch previous cell without a gap"
                )
            }

            let backspaceCap = try XCTUnwrap(drawer.descendants.compactMap { $0 as? KeyCapView }.first { $0.keyID == "cand.del" })
            let backspaceRectInGrid = grid.convert(backspaceCap.bounds, from: backspaceCap)

            // Row 0 leaves KeyboardGrid.gap (7pt = 4pt layout inset + 3pt cell inset) before the floating backspace key;
            // wrapped rows below span full grid width.
            if rowIndex == 0 {
                XCTAssertEqual(
                    rowFrames[rowFrames.count - 1].maxX,
                    backspaceRectInGrid.minX - (KeyboardGrid.gap - 3),
                    accuracy: 0.5,
                    "row 0 should align with the top-right backspace key gap"
                )
            } else if rowIndex < sortedRowKeys.count - 1 || rowFrames.count == 4 {
                XCTAssertEqual(
                    rowFrames[rowFrames.count - 1].maxX,
                    grid.bounds.width,
                    accuracy: 0.001,
                    "row \(rowIndex) should reach the right edge seamlessly"
                )
            }

            if let prevY = previousRowMaxY {
                XCTAssertEqual(rowFrames[0].minY, prevY, accuracy: 0.001, "row \(rowIndex) should touch previous row")
            }
            previousRowMaxY = rowFrames[0].maxY
        }

        // Also verify a short partial trailing row keeps adjacent cells flush without gaps.
        drawer.update(
            candidates: [Candidate(index: 0, text: "好"), Candidate(index: 1, text: "号")],
            pinyinCandidates: syllables,
            theme: .light
        )
        drawer.layoutIfNeeded()
        grid.layoutIfNeeded()
        let first = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame
        let second = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: 1, section: 0))).frame
        XCTAssertEqual(first.minX, 0, accuracy: 0.001)
        XCTAssertEqual(second.minX, first.maxX, accuracy: 0.001)
    }

    @MainActor
    func testCandidateDrawerTopRightBackspaceMatchesT9AndAvoidsRow0() throws {
        let words = ["中国人", "中国", "中", "种", "重", "终", "钟", "忠", "众", "衷", "仲", "肿"]
        let candidates = words.enumerated().map { Candidate(index: $0.offset, text: $0.element) }
        let syllables = [T9SyllableCandidate(pinyin: "zhong", digits: "94664", isSelected: true)]

        for theme in [KeyboardThemeTokens.light, .nativePrecisionDark] {
            for size in [CGSize(width: 375, height: 216), CGSize(width: 393, height: 224)] {
                let nine = T9KeyboardView(frame: CGRect(origin: .zero, size: size))
                nine.updateState(activePunctuation: nil, isComposing: true, pinyinCandidates: syllables, theme: theme)
                nine.layoutIfNeeded()
                let t9Del = try XCTUnwrap(nine.subviews.compactMap { $0 as? KeyCapView }.first { $0.keyID == "t9.del" })
                let t9DelFrame = nine.convert(t9Del.bounds, from: t9Del)

                for withSidebar in [true, false] {
                    let drawer = CandidateDrawerView(frame: CGRect(origin: .zero, size: size))
                    drawer.update(
                        candidates: candidates,
                        pinyinCandidates: withSidebar ? syllables : [],
                        theme: theme
                    )
                    drawer.layoutIfNeeded()
                    let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
                    grid.layoutIfNeeded()

                    let candDel = try XCTUnwrap(drawer.descendants.compactMap { $0 as? KeyCapView }.first { $0.keyID == "cand.del" })
                    let candDelFrame = drawer.convert(candDel.bounds, from: candDel)
                    XCTAssertEqual(candDelFrame.minX, t9DelFrame.minX, accuracy: 0.01)
                    XCTAssertEqual(candDelFrame.minY, t9DelFrame.minY, accuracy: 0.01)
                    XCTAssertEqual(candDelFrame.width, t9DelFrame.width, accuracy: 0.01)
                    XCTAssertEqual(candDelFrame.height, t9DelFrame.height, accuracy: 0.01)

                    // No candidate cell may overlap the top-right backspace key.
                    for i in 0..<candidates.count {
                        let attrs = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: i, section: 0)))
                        let cellInDrawer = drawer.convert(attrs.frame, from: grid)
                        if cellInDrawer.minY < candDelFrame.maxY - 0.5 {
                            XCTAssertLessThanOrEqual(cellInDrawer.maxX, candDelFrame.minX + 0.5)
                        } else {
                            XCTAssertGreaterThanOrEqual(cellInDrawer.minY, candDelFrame.maxY - 0.5)
                        }
                    }

                    // Empty state keeps the backspace key aligned.
                    drawer.update(candidates: [], pinyinCandidates: withSidebar ? syllables : [], theme: theme)
                    drawer.layoutIfNeeded()
                    let emptyDelFrame = drawer.convert(candDel.bounds, from: candDel)
                    XCTAssertEqual(emptyDelFrame, t9DelFrame)
                }
            }
        }
    }

    @MainActor
    func testSwipeClearAllFromCandidateDrawerClosesDrawerAndRestoresKeyboard() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enabledModes = InputMode.allCases
        prefs.currentMode = .t9
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 268)
        root.layoutIfNeeded()

        root.layoutDidTapCharacter("4", isFlick: false)
        root.layoutDidTapCharacter("2", isFlick: false)
        root.layoutDidTapCharacter("6", isFlick: false)
        root.topBarDidToggleDrawer(.candidates)
        root.layoutIfNeeded()

        let candidateDrawer = try XCTUnwrap(root.descendants.compactMap { $0 as? CandidateDrawerView }.first)
        let t9View = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        XCTAssertFalse(candidateDrawer.isHidden)
        XCTAssertTrue(t9View.isHidden)

        root.layoutDidDeleteClearAll()
        root.layoutIfNeeded()

        XCTAssertTrue(candidateDrawer.isHidden, "swipe-left clear all must close the candidate drawer")
        XCTAssertFalse(t9View.isHidden, "main T9 keyboard must be restored after clearing composition")
    }

    @MainActor
    func testMultiTapPunctuationKeyDoesNotUseAccentStyle() throws {
        let frame = CGRect(x: 0, y: 0, width: 393, height: 204)
        let nine = T9KeyboardView(frame: frame)
        nine.updateState(activePunctuation: "？", isComposing: false, pinyinCandidates: [], theme: .light)
        let t9Punc = try XCTUnwrap(nine.keyViews["t9.punc"])
        XCTAssertFalse(t9Punc.isAccentStyle)

        let qwerty = QwertyKeyboardView(frame: frame)
        qwerty.updateState(mode: .pinyin26, shiftState: .off, isComposing: false, activePunctuation: "？", theme: .light)
        let qwertyPunc = try XCTUnwrap(qwerty.keyViews["fn.punc"])
        XCTAssertFalse(qwertyPunc.isAccentStyle)
    }

    @MainActor
    func testTopBarDeselectsCandidateSoSameSlotCanBeSelectedConsecutively() throws {
        final class SpyDelegate: TopBarViewDelegate {
            var selectedIndices: [Int] = []
            func topBarDidDismissPredictions() {}
            func topBarDidSelectMode(_ mode: InputMode) {}
            func topBarDidToggleDrawer(_ drawer: TopBarDrawerKind) {}
            func topBarDidTapDismissKeyboard() {}
            func topBarDidSelectCandidate(at index: Int) { selectedIndices.append(index) }
        }

        let topBar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 48))
        let spy = SpyDelegate()
        topBar.delegate = spy

        let firstBatch = [
            Candidate(index: 0, text: "你好"),
            Candidate(index: 1, text: "拟好"),
            Candidate(index: 2, text: "尼豪"),
        ]
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "nihao", candidates: firstBatch),
            items: firstBatch,
            predicting: false,
            activeDrawer: nil,
            theme: .light
        )
        topBar.layoutIfNeeded()

        let collectionView = try XCTUnwrap(topBar.descendants.compactMap { $0 as? UICollectionView }.first)
        collectionView.layoutIfNeeded()

        let slot1 = IndexPath(item: 1, section: 0)
        collectionView.selectItem(at: slot1, animated: false, scrollPosition: [])
        topBar.collectionView(collectionView, didSelectItemAt: slot1)
        XCTAssertEqual(spy.selectedIndices, [1])
        XCTAssertTrue(
            collectionView.indexPathsForSelectedItems?.isEmpty ?? true,
            "TopBarView must deselect tapped candidate so UIKit does not swallow the next tap on the same slot"
        )

        // Simulate next word with the same candidate count (so updateCandidateStrip skips reloadData).
        let secondBatch = [
            Candidate(index: 0, text: "世界"),
            Candidate(index: 1, text: "事界"),
            Candidate(index: 2, text: "市界"),
        ]
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "shijie", candidates: secondBatch),
            items: secondBatch,
            predicting: false,
            activeDrawer: nil,
            theme: .light
        )
        XCTAssertTrue(collectionView.indexPathsForSelectedItems?.isEmpty ?? true)

        collectionView.selectItem(at: slot1, animated: false, scrollPosition: [])
        topBar.collectionView(collectionView, didSelectItemAt: slot1)
        XCTAssertEqual(spy.selectedIndices, [1, 1])
    }

    @MainActor
    func testSeamlessFirstCandidateUnderlineTracksLengthAndAnimates() {
        let topBar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 54))
        let shortItems = [
            Candidate(index: 0, text: "你"),
            Candidate(index: 1, text: "泥"),
        ]
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "ni", candidates: shortItems),
            items: shortItems,
            predicting: false,
            activeDrawer: nil,
            theme: .seamlessGridLight
        )
        topBar.layoutIfNeeded()

        XCTAssertFalse(topBar.firstCandidateUnderline.isHidden)
        let shortWidth = topBar.firstCandidateUnderline.frame.width
        XCTAssertGreaterThan(shortWidth, 12)

        let longItems = [
            Candidate(index: 0, text: "无界一体输入法"),
            Candidate(index: 1, text: "无界"),
        ]
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "wujieyitishurufa", candidates: longItems),
            items: longItems,
            predicting: false,
            activeDrawer: nil,
            theme: .seamlessGridLight
        )
        let longWidth = topBar.firstCandidateUnderline.frame.width
        XCTAssertGreaterThan(longWidth, shortWidth + 80)

        // Hidden in predicting state
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "", candidates: []),
            items: longItems,
            predicting: true,
            activeDrawer: nil,
            theme: .seamlessGridLight
        )
        XCTAssertTrue(topBar.firstCandidateUnderline.isHidden)

        // Hidden in non-seamless themes
        topBar.update(
            mode: .pinyin26,
            composition: CompositionState(preedit: "ni", candidates: shortItems),
            items: shortItems,
            predicting: false,
            activeDrawer: nil,
            theme: .light
        )
        XCTAssertTrue(topBar.firstCandidateUnderline.isHidden)
    }

    @MainActor
    func testNonSeamlessFirstCandidatePillTracksLengthAcrossAllOtherThemes() {
        let nonSeamlessStyles = KeyboardVisualStyle.allCases.filter { $0 != .seamlessGrid }
        XCTAssertEqual(nonSeamlessStyles.count, 5)

        let shortItems = [
            Candidate(index: 0, text: "你"),
            Candidate(index: 1, text: "泥"),
        ]
        let longItems = [
            Candidate(index: 0, text: "水水输入法"),
            Candidate(index: 1, text: "水水"),
        ]

        for style in nonSeamlessStyles {
            let theme = KeyboardThemeTokens.tokens(style: style, isDark: false)
            let topBar = TopBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 54))
            topBar.update(
                mode: .pinyin26,
                composition: CompositionState(preedit: "ni", candidates: shortItems),
                items: shortItems,
                predicting: false,
                activeDrawer: nil,
                theme: theme
            )
            topBar.layoutIfNeeded()

            XCTAssertFalse(topBar.firstCandidatePill.isHidden, "Pill should be visible for \(style)")
            XCTAssertTrue(topBar.firstCandidateUnderline.isHidden, "Underline should be hidden for \(style)")
            XCTAssertLessThan(topBar.firstCandidatePill.layer.zPosition, 0, "Pill must stay behind candidate labels")
            let shortWidth = topBar.firstCandidatePill.frame.width
            XCTAssertGreaterThan(shortWidth, 24)

            topBar.update(
                mode: .pinyin26,
                composition: CompositionState(preedit: "shuishuishurufa", candidates: longItems),
                items: longItems,
                predicting: false,
                activeDrawer: nil,
                theme: theme
            )
            let longWidth = topBar.firstCandidatePill.frame.width
            XCTAssertGreaterThan(longWidth, shortWidth + 50, "Pill should expand for longer primary candidate in \(style)")

            // Hidden in predicting state
            topBar.update(
                mode: .pinyin26,
                composition: CompositionState(preedit: "", candidates: []),
                items: longItems,
                predicting: true,
                activeDrawer: nil,
                theme: theme
            )
            XCTAssertTrue(topBar.firstCandidatePill.isHidden)

            // Hidden when switching to seamlessGrid
            topBar.update(
                mode: .pinyin26,
                composition: CompositionState(preedit: "ni", candidates: shortItems),
                items: shortItems,
                predicting: false,
                activeDrawer: nil,
                theme: .seamlessGridLight
            )
            XCTAssertTrue(topBar.firstCandidatePill.isHidden)
            XCTAssertFalse(topBar.firstCandidateUnderline.isHidden)
        }
    }

    @MainActor
    func testCandidateDrawerDeselectsItemImmediatelyOnTap() throws {
        final class SpyDrawerDelegate: KeyboardDrawerDelegate {
            var selectedIndices: [Int] = []
            func drawerDidInsertText(_ text: String) {}
            func drawerDidDeleteSingle() {}
            func drawerDidTapSpace() {}
            func drawerDidTapReturn() {}
            func drawerDidSelectCandidate(at index: Int) { selectedIndices.append(index) }
            func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {}
            func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate] { [] }
            func drawerDidClearClipboard() {}
            func drawerDidClose() {}
            func drawerDidUpdatePreferences() {}
            func drawerDidRequestOpenAppSettings() {}
        }

        let drawer = CandidateDrawerView(frame: CGRect(x: 0, y: 0, width: 393, height: 224))
        let spy = SpyDrawerDelegate()
        drawer.delegate = spy
        drawer.update(
            candidates: [Candidate(index: 0, text: "好"), Candidate(index: 1, text: "号")],
            theme: .light
        )
        drawer.layoutIfNeeded()

        let grid = try XCTUnwrap(drawer.descendants.compactMap { $0 as? UICollectionView }.first)
        grid.layoutIfNeeded()
        let slot0 = IndexPath(item: 0, section: 0)
        grid.selectItem(at: slot0, animated: false, scrollPosition: [])
        drawer.collectionView(grid, didSelectItemAt: slot0)
        XCTAssertEqual(spy.selectedIndices, [0])
        XCTAssertTrue(grid.indexPathsForSelectedItems?.isEmpty ?? true)
    }

    @MainActor
    func testReturnKeyAppearanceResolvesHostReturnKeyTypes() {
        let cases: [(UIReturnKeyType, Bool, String, Bool)] = [
            (.default, false, "换行", false),
            (.default, true, "return", false),
            (.send, false, "发送", true),
            (.send, true, "send", true),
            (.search, false, "搜索", true),
            (.search, true, "search", true),
            (.google, false, "搜索", true),
            (.yahoo, false, "搜索", true),
            (.go, false, "前往", true),
            (.go, true, "go", true),
            (.done, false, "完成", true),
            (.done, true, "done", true),
            (.join, false, "加入", true),
            (.route, false, "路线", true),
            (.continue, false, "继续", true),
            (.next, false, "下一项", false),
            (.next, true, "next", false),
            (.emergencyCall, false, "紧急", false),
            (.emergencyCall, true, "SOS", false),
        ]
        for (type, isEnglish, expectedTitle, expectedAccent) in cases {
            let resolved = ReturnKeyAppearance.resolve(
                returnKeyType: type,
                isComposing: false,
                isEnglish: isEnglish
            )
            XCTAssertEqual(resolved.title, expectedTitle, "\(type) en=\(isEnglish)")
            XCTAssertNil(resolved.sfSymbolName)
            XCTAssertEqual(resolved.isAccent, expectedAccent, "\(type) en=\(isEnglish)")
        }

        let composing = ReturnKeyAppearance.resolve(
            returnKeyType: .send,
            isComposing: true,
            isEnglish: false
        )
        XCTAssertNil(composing.title)
        XCTAssertEqual(composing.sfSymbolName, "return")
        XCTAssertTrue(composing.isAccent)
    }

    @MainActor
    func testT9SegmentKeyAlwaysShowsSegmentAndIgnoresIdleTaps() throws {
        final class SpyActionDelegate: KeyboardLayoutActionDelegate {
            var segmentTaps = 0
            func layoutDidTapCharacter(_ text: String, isFlick: Bool) {}
            func layoutDidTapCharacter(_ text: String, isFlick: Bool, touch: LetterTouch?) {}
            func layoutDidTapMultiTapPunctuation() {}
            func layoutDidTapSegment() { segmentTaps += 1 }
            func layoutDidTapSpace() {}
            func layoutCanActivateSpaceTrackpad() -> Bool { false }
            func layoutDidActivateSpaceTrackpad() {}
            func layoutDidMoveCursor(delta: Int) {}
            func layoutDidDeleteSingle() {}
            func layoutDidDeleteClearAll() {}
            func layoutDidUndoDeleteClear() {}
            func layoutDidTapReturn() {}
            func layoutDidTapOpenDrawer(_ drawer: TopBarDrawerKind) {}
            func layoutDidRequestMode(_ mode: InputMode) {}
            func layoutDidToggleLanguage() {}
            func layoutDidToggleShift() {}
            func layoutDidSelectT9Syllable(_ candidate: T9SyllableCandidate) {}
            func layoutPopupHostView() -> UIView { UIView() }
        }

        let nine = T9KeyboardView(frame: CGRect(x: 0, y: 0, width: 393, height: 204))
        let spy = SpyActionDelegate()
        nine.actionDelegate = spy
        nine.updateState(activePunctuation: nil, isComposing: false, pinyinCandidates: [], returnKeyType: .send, theme: .light)
        nine.layoutIfNeeded()

        let segCap = try XCTUnwrap(nine.keyViews["t9.seg"])
        let segLabel = try XCTUnwrap(segCap.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden })
        XCTAssertEqual(segLabel.text, "分词")
        XCTAssertFalse(nine.isKeyEnabled("t9.seg"))

        let retCap = try XCTUnwrap(nine.keyViews["t9.ret"])
        let retLabel = try XCTUnwrap(retCap.subviews.compactMap { $0 as? UILabel }.first { !$0.isHidden })
        XCTAssertEqual(retLabel.text, "发送")
        XCTAssertTrue(retCap.isAccentStyle)

        nine.updateState(activePunctuation: nil, isComposing: true, pinyinCandidates: [], returnKeyType: .send, theme: .light)
        XCTAssertEqual(segLabel.text, "分词")
        XCTAssertTrue(nine.isKeyEnabled("t9.seg"))
        XCTAssertTrue(retCap.isAccentStyle)
        XCTAssertTrue(retLabel.isHidden, "Composing return key should switch to return icon")
        XCTAssertEqual(spy.segmentTaps, 0)
    }

    @MainActor
    func testRootViewPropagatesReturnKeyTypeAndIdleSegmentIsNoOp() throws {
        final class ReturnKeyMockProxy: NSObject, UITextDocumentProxy {
            var documentContextBeforeInput: String?
            var documentContextAfterInput: String?
            var selectedText: String?
            var documentInputMode: UITextInputMode?
            var documentIdentifier = UUID()
            var hasText: Bool { !text.isEmpty }
            var returnKeyType: UIReturnKeyType = .send
            var text = ""
            func adjustTextPosition(byCharacterOffset offset: Int) {}
            func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
            func unmarkText() {}
            func insertText(_ text: String) { self.text += text }
            func deleteBackward() { if !text.isEmpty { text.removeLast() } }
        }

        let suiteName = "shuishui.test.returnkey.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        let proxy = ReturnKeyMockProxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()
        root.documentDidChange()

        // Idle segment tap must not insert a newline.
        root.layoutDidTapSegment()
        XCTAssertEqual(proxy.text, "")

        // T9 return key reflects .send.
        let nine = try XCTUnwrap(root.descendants.compactMap { $0 as? T9KeyboardView }.first)
        let t9Ret = try XCTUnwrap(nine.keyViews["t9.ret"])
        XCTAssertEqual(t9Ret.accessibilityLabel, "发送")
        XCTAssertTrue(t9Ret.isAccentStyle)

        // Switching returnKeyType updates the return key even within the same document.
        proxy.returnKeyType = .search
        root.documentDidChange()
        XCTAssertEqual(t9Ret.accessibilityLabel, "搜索")
        XCTAssertTrue(t9Ret.isAccentStyle)

        proxy.returnKeyType = .default
        root.documentDidChange()
        XCTAssertEqual(t9Ret.accessibilityLabel, "换行")
        XCTAssertFalse(t9Ret.isAccentStyle)

        // English mode adapts label to English.
        proxy.returnKeyType = .go
        root.documentDidChange()
        root.layoutDidRequestMode(.english)
        let qwerty = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        let enRet = try XCTUnwrap(qwerty.keyViews["fn.return"])
        XCTAssertEqual(enRet.accessibilityLabel, "go")
        XCTAssertTrue(enRet.isAccentStyle)
    }

    @MainActor
    func testQwertySymbolDrawerDualPagesAndAutoReturnOnSentenceBreak() throws {
        final class SymbolMockProxy: NSObject, UITextDocumentProxy {
            var documentContextBeforeInput: String?
            var documentContextAfterInput: String?
            var selectedText: String?
            var documentInputMode: UITextInputMode?
            var documentIdentifier = UUID()
            var hasText: Bool { !text.isEmpty }
            var text = ""
            func adjustTextPosition(byCharacterOffset offset: Int) {}
            func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
            func unmarkText() {}
            func insertText(_ text: String) { self.text += text }
            func deleteBackward() { if !text.isEmpty { text.removeLast() } }
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.enableHaptics = false
        let proxy = SymbolMockProxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        let qwerty = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertyKeyboardView }.first)
        XCTAssertFalse(qwerty.isHidden)

        // Open 123 panel from QWERTY -> QwertySymbolDrawerView on .numbers page
        qwerty.executePrimaryAction(for: "fn.sym")
        let symDrawer = try XCTUnwrap(root.descendants.compactMap { $0 as? QwertySymbolDrawerView }.first)
        XCTAssertFalse(symDrawer.isHidden)
        XCTAssertTrue(qwerty.isHidden)
        XCTAssertEqual(symDrawer.page, .numbers)

        // Typing non-sentence-break digits/symbols stays on the symbol panel
        symDrawer.executePrimaryAction(for: "qsym.r0.0") // "1"
        symDrawer.executePrimaryAction(for: "qsym.r1.0") // "-"
        symDrawer.executePrimaryAction(for: "qsym.r2.2") // "、"
        XCTAssertEqual(proxy.text, "1-、")
        XCTAssertFalse(symDrawer.isHidden)
        XCTAssertTrue(qwerty.isHidden)

        // Toggle to #+= page and type non-sentence-break symbols -> stays on panel
        symDrawer.executePrimaryAction(for: "qsym.toggle")
        XCTAssertEqual(symDrawer.page, .more)
        symDrawer.executePrimaryAction(for: "qsym.r0.0") // "【"
        symDrawer.executePrimaryAction(for: "qsym.r2.2") // "^_^"
        XCTAssertEqual(proxy.text, "1-、【^_^")
        XCTAssertFalse(symDrawer.isHidden)
        XCTAssertTrue(qwerty.isHidden)

        // Typing sentence-breaking punctuation ("，") inserts and automatically returns to QWERTY
        symDrawer.executePrimaryAction(for: "qsym.r2.1") // "，"
        XCTAssertEqual(proxy.text, "1-、【^_^，")
        XCTAssertTrue(symDrawer.isHidden)
        XCTAssertFalse(qwerty.isHidden)

        // Opening .symbols in QWERTY opens #+= page directly; back button returns to QWERTY
        root.layoutDidTapOpenDrawer(.symbols)
        XCTAssertFalse(symDrawer.isHidden)
        XCTAssertEqual(symDrawer.page, .more)
        symDrawer.executePrimaryAction(for: "qsym.back")
        XCTAssertTrue(symDrawer.isHidden)
        XCTAssertFalse(qwerty.isHidden)

        // English mode uses ASCII punctuation and auto-returns on "."
        root.topBarDidSelectMode(.english)
        root.layoutDidTapOpenDrawer(.numbers)
        XCTAssertFalse(symDrawer.isHidden)
        symDrawer.executePrimaryAction(for: "qsym.r0.1") // "2"
        XCTAssertFalse(symDrawer.isHidden)
        symDrawer.executePrimaryAction(for: "qsym.r2.0") // "."
        XCTAssertEqual(proxy.text, "1-、【^_^，2.")
        XCTAssertTrue(symDrawer.isHidden)
        XCTAssertFalse(qwerty.isHidden)

        // T9 mode still uses 9-key NumberPadDrawerView
        root.topBarDidSelectMode(.t9)
        root.layoutDidTapOpenDrawer(.numbers)
        let numPad = try XCTUnwrap(root.descendants.compactMap { $0 as? NumberPadDrawerView }.first)
        XCTAssertFalse(numPad.isHidden)
        XCTAssertTrue(symDrawer.isHidden)
    }
}

private extension UIView {
    var descendants: [UIView] {
        subviews + subviews.flatMap(\.descendants)
    }
}
