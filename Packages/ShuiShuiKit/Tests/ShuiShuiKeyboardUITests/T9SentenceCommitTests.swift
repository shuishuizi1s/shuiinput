import XCTest
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

final class T9SentenceCommitTests: XCTestCase {
    @MainActor
    func testOfflineTypingWithBundledDictionary() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        prefs.predictionMode = .off
        let engine = StandaloneChineseEngine(preferences: prefs)
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        for (pinyin, sentence) in [("ni chi fan le ma", "你吃饭了吗"), ("ni zai gan ma ne", "你在干嘛呢"),
                                   ("tai gao xiao le ba", "太搞笑了吧")] {
            proxy.text = ""
            for digit in T9PinyinSession.digits(for: pinyin) {
                root.layoutDidTapCharacter(String(digit), isFlick: false)
            }
            XCTAssertEqual(root.composition.preedit, pinyin)
            XCTAssertEqual(root.composition.candidates.first?.text, sentence)
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, sentence)
            XCTAssertFalse(root.composition.isComposing)
        }

        // Full syllable + trailing initial abbreviations hidden by Rime's kNormal splits.
        for (digits, expected, preedit) in [
            ("64648", "明天", "ming t"),
            ("5468", "今天", "jin t"),
            ("74366", "什么", "shen m"),
            ("966", "我们", "wo m"),
            ("34264", "电话", "dian h"),
        ] {
            proxy.text = ""
            for digit in digits {
                root.layoutDidTapCharacter(String(digit), isFlick: false)
            }
            XCTAssertEqual(root.composition.candidates.first?.text, expected, digits)
            XCTAssertEqual(root.composition.preedit, preedit, digits)
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, expected, digits)
            XCTAssertFalse(root.composition.isComposing)
        }
        // Lightweight T9 typo tolerance: adjacent mistap, extra digit, and missing digit.
        prefs.enableT9TouchCorrection = true
        for (digits, expected, preedit) in [
            ("65426", "你好", "ni hao"),
            ("644426", "你好", "ni hao"),
            ("546846", "今天", "jin tian"),
        ] {
            proxy.text = ""
            for digit in digits {
                root.layoutDidTapCharacter(String(digit), isFlick: false)
            }
            XCTAssertEqual(root.composition.candidates.first?.text, expected, digits)
            XCTAssertEqual(root.composition.preedit, preedit, digits)
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, expected, digits)
            XCTAssertFalse(root.composition.isComposing)
        }
    }

    @MainActor
    func testT9SpaceDismissAndNativeAlternative() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        prefs.predictionMode = .off
        let engine = TestEngine()
        engine.choices = [Candidate(index: 0, text: "你迟到了那", comment: "ni chi dao le na")]
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        for action in ["space", "dismiss", "native"] {
            proxy.text = ""
            for key in "642443265362" {
                root.layoutDidTapCharacter(String(key), isFlick: false)
            }
            switch action {
            case "space": root.layoutDidTapSpace()
            case "dismiss": root.topBarDidTapDismissKeyboard()
            default: root.topBarDidSelectCandidate(at: 0)
            }
            XCTAssertEqual(proxy.text, action == "native" ? "你迟到了那" : "你吃饭了吗", action)
        }
        XCTAssertEqual(engine.selections, 1)
    }

    @MainActor
    func testT9RapidLongMashDoesNotBlockMainThreadAndCommitsCleanly() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        prefs.predictionMode = .off
        prefs.enableHaptics = false
        let engine = StandaloneChineseEngine(preferences: prefs)
        XCTAssertTrue(engine.warmUpSchema(InputMode.t9.rimeSchemaID!))
        T9PinyinSession.prepareSentenceDecoder()

        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()

        // Mash 60 random T9 digits rapidly; main-thread dispatch must stay non-blocking (< 20ms p95)
        // because decoding is offloaded & coalesced off the main thread and capped at maxDigitCount.
        let mash = "739284652938475629384756293847562938475629384756293847562938"
        var durationsMs: [Double] = []
        for ch in mash {
            let t0 = CACurrentMediaTime()
            root.layoutDidTapCharacter(String(ch), isFlick: false)
            durationsMs.append((CACurrentMediaTime() - t0) * 1000)
        }
        durationsMs.sort()
        let p95 = durationsMs[durationsMs.count * 95 / 100]
        let maxMs = durationsMs.last ?? 0
        print(String(format: "T9 rapid 60-key mash main-thread dispatch: median=%.2fms p95=%.2fms max=%.2fms",
                     durationsMs[durationsMs.count / 2], p95, maxMs))
        XCTAssertLessThan(p95, 20.0, "Main-thread T9 keystroke dispatch regressed: p95=\(p95)ms")

        // Space immediately after rapid typing must flush the latest T9 decode and commit cleanly.
        root.layoutDidTapSpace()
        XCTAssertFalse(proxy.text.isEmpty)
        XCTAssertFalse(root.composition.isComposing)

        // Normal sentence typed rapidly in live window + Space immediately must still commit accurately.
        proxy.text = ""
        for ch in T9PinyinSession.digits(for: "ni chi fan le ma") {
            root.layoutDidTapCharacter(String(ch), isFlick: false)
        }
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "你吃饭了吗")
        XCTAssertFalse(root.composition.isComposing)
        withExtendedLifetime(window) {}
    }

    @MainActor
    func testStandaloneT9NeverTouchesRimeEngine() throws {
        final class ForbiddenRimeEngine: InputEngineProtocol {
            var activeSchemaID: String? { nil }
            var isReady: Bool { false }
            var prefersStandaloneT9: Bool { true }
            var callCount = 0

            func startIfNeeded() { callCount += 1; XCTFail("Standalone T9 must not call startIfNeeded") }
            func selectSchema(_ schemaID: String) -> Bool { callCount += 1; XCTFail("Standalone T9 must not call selectSchema"); return false }
            func warmUpSchema(_ schemaID: String) -> Bool { callCount += 1; XCTFail("Standalone T9 must not call warmUpSchema"); return false }
            func setOption(_ option: String, value: Bool) { callCount += 1; XCTFail("Standalone T9 must not call setOption") }
            func processASCII(_ scalar: UInt32) -> CompositionState { callCount += 1; XCTFail("Standalone T9 must not call processASCII"); return .empty }
            func replaceComposition(with asciiString: String) -> CompositionState { callCount += 1; XCTFail("Standalone T9 must not call replaceComposition"); return .empty }
            func processBackspace() -> CompositionState { callCount += 1; XCTFail("Standalone T9 must not call processBackspace"); return .empty }
            func selectCandidate(at index: Int) -> CompositionState { callCount += 1; XCTFail("Standalone T9 must not call selectCandidate"); return .empty }
            func fetchCandidates(offset: Int, limit: Int) -> [Candidate] { callCount += 1; XCTFail("Standalone T9 must not call fetchCandidates"); return [] }
            func commitComposition() -> String? { callCount += 1; XCTFail("Standalone T9 must not call commitComposition"); return nil }
            func clearComposition() { callCount += 1; XCTFail("Standalone T9 must not call clearComposition") }
            func handleMemoryWarning() {}
            func syncUserDictionary() {}
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        prefs.predictionMode = .off
        prefs.enableHaptics = false

        let forbidden = ForbiddenRimeEngine()
        let root = ShuiShuiKeyboardRootView(engine: forbidden, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }

        // Cold-start warmup in T9 mode must NOT warm up Rime at all.
        root.activateEngineIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(forbidden.callCount, 0)

        // Full sentence commit.
        for digit in T9PinyinSession.digits(for: "ni chi fan le ma") {
            root.layoutDidTapCharacter(String(digit), isFlick: false)
        }
        XCTAssertEqual(root.composition.candidates.first?.text, "你吃饭了吗")
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "你吃饭了吗")
        XCTAssertFalse(root.composition.isComposing)

        // Partial prefix commit -> continue decoding remaining digits -> space commit.
        proxy.text = ""
        for digit in T9PinyinSession.digits(for: "ni chi fan le ma") {
            root.layoutDidTapCharacter(String(digit), isFlick: false)
        }
        let prefixNi = try XCTUnwrap(root.composition.candidates.first(where: { $0.text == "你" && $0.isT9SentencePrefix }))
        root.topBarDidSelectCandidate(at: prefixNi.index)
        XCTAssertEqual(proxy.text, "你")
        XCTAssertTrue(root.composition.isComposing)
        XCTAssertEqual(root.composition.candidates.first?.text, "吃饭了吗")
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "你吃饭了吗")
        XCTAssertFalse(root.composition.isComposing)

        // Candidate drawer pagination with zero Rime calls.
        for digit in "64" {
            root.layoutDidTapCharacter(String(digit), isFlick: false)
        }
        let more = root.drawerDidRequestMoreCandidates(currentCount: 20)
        XCTAssertFalse(more.isEmpty)
        root.layoutDidTapSpace()

        XCTAssertEqual(forbidden.callCount, 0, "Standalone T9 must make zero calls into librime")
    }

    @MainActor
    func testCandidateDrawerAutoUpdatesAfterPrefixSelection() throws {
        func findCandidateDrawer(in view: UIView) -> CandidateDrawerView? {
            if let drawer = view as? CandidateDrawerView { return drawer }
            for sub in view.subviews {
                if let found = findCandidateDrawer(in: sub) { return found }
            }
            return nil
        }

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        prefs.predictionMode = .off
        prefs.enableHaptics = false
        prefs.panelTransitionStyle = .none

        let engine = StandaloneChineseEngine(preferences: prefs)
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        root.frame = window.bounds
        window.addSubview(root)
        window.makeKeyAndVisible()

        for digit in T9PinyinSession.digits(for: "ni chi fan le ma") {
            root.layoutDidTapCharacter(String(digit), isFlick: false)
        }
        // Wait for async decode to finish before opening the candidate drawer.
        let deadline = Date(timeIntervalSinceNow: 2.0)
        while root.composition.candidates.first?.text != "你吃饭了吗", Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(root.composition.candidates.first?.text, "你吃饭了吗")

        // Pull down candidate drawer.
        root.topBarDidToggleDrawer(.candidates)
        let drawer = try XCTUnwrap(findCandidateDrawer(in: root))
        XCTAssertFalse(drawer.isHidden)
        XCTAssertEqual(drawer.displayedCandidates.first?.text, "你吃饭了吗")

        // Select a leading prefix word inside the candidate drawer.
        let prefixNi = try XCTUnwrap(drawer.displayedCandidates.first(where: { $0.text == "你" && $0.isT9SentencePrefix }))
        root.drawerDidSelectCandidate(at: prefixNi.index)

        // Drawer must remain open and immediately update to the remaining sentence (without the old full sentence).
        XCTAssertEqual(proxy.text, "你")
        XCTAssertTrue(root.composition.isComposing)
        XCTAssertFalse(drawer.isHidden, "Candidate drawer should stay open while remaining digits exist")
        XCTAssertEqual(drawer.displayedCandidates.first?.text, "吃饭了吗")
        XCTAssertFalse(drawer.displayedCandidates.contains(where: { $0.text == "你吃饭了吗" }))

        // Select the remaining full sentence to finish composition -> drawer must close.
        let remainingFull = try XCTUnwrap(drawer.displayedCandidates.first(where: { $0.text == "吃饭了吗" }))
        root.drawerDidSelectCandidate(at: remainingFull.index)
        XCTAssertEqual(proxy.text, "你吃饭了吗")
        XCTAssertFalse(root.composition.isComposing)
        XCTAssertTrue(drawer.isHidden, "Candidate drawer should close after committing the remaining sentence")

        withExtendedLifetime(window) {}
    }
}
