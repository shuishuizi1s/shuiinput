import XCTest
import UIKit
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

private final class GatedWarmupEngine: InputEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    let warmupGate = DispatchSemaphore(value: 0)
    let warmupStarted = DispatchSemaphore(value: 0)

    private var _activeSchemaID: String?
    private var _isReady = false
    private var buffer = ""

    var activeSchemaID: String? {
        lock.lock()
        defer { lock.unlock() }
        return _activeSchemaID
    }

    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isReady
    }

    var warmUpCallCount = 0

    func startIfNeeded() {}

    func warmUpSchema(_ schemaID: String) -> Bool {
        warmupStarted.signal()
        warmupGate.wait()
        lock.lock()
        defer { lock.unlock() }
        warmUpCallCount += 1
        _activeSchemaID = schemaID
        _isReady = true
        return true
    }

    func selectSchema(_ schemaID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        _activeSchemaID = schemaID
        _isReady = true
        return true
    }

    func processASCII(_ scalar: UInt32) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        if let u = UnicodeScalar(scalar) {
            buffer.append(Character(u))
        }
        return snapshotLocked()
    }

    func replaceComposition(with asciiString: String) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        buffer = asciiString
        return snapshotLocked()
    }

    func processBackspace() -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        if !buffer.isEmpty { buffer.removeLast() }
        return snapshotLocked()
    }

    func selectCandidate(at index: Int) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        let committed = "[\(buffer)]"
        buffer = ""
        return CompositionState(preedit: "", committedText: committed, candidates: [], hasMoreCandidates: false)
    }

    func fetchCandidates(offset: Int, limit: Int) -> [Candidate] { [] }

    func commitComposition() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let out = buffer
        buffer = ""
        return out.isEmpty ? nil : out
    }

    func clearComposition() {
        lock.lock()
        defer { lock.unlock() }
        buffer = ""
    }

    func handleMemoryWarning() {
        lock.lock()
        defer { lock.unlock() }
        _isReady = false
        _activeSchemaID = nil
        buffer = ""
    }

    func syncUserDictionary() {}

    private func snapshotLocked() -> CompositionState {
        guard !buffer.isEmpty else { return .empty }
        return CompositionState(
            preedit: buffer,
            committedText: nil,
            candidates: [Candidate(index: 0, text: "[\(buffer)]")],
            hasMoreCandidates: false
        )
    }
}

private final class RecordingProxy: NSObject, UITextDocumentProxy {
    var text = ""
    var documentContextBeforeInput: String? { text }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var documentIdentifier = UUID()
    var hasText: Bool { !text.isEmpty }
    func insertText(_ t: String) { text.append(t) }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

final class ColdStartPerformanceTests: XCTestCase {
    @MainActor
    func testPinyinKeysDuringWarmupDoNotBlockMainThreadAndReplayInOrder() throws {
        let suite = "com.shuishui.test.coldstart.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.enableHaptics = false
        prefs.enableKeySound = false
        prefs.predictionMode = .off

        let engine = GatedWarmupEngine()
        let proxy = RecordingProxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        root.activateEngineIfNeeded()
        XCTAssertEqual(engine.warmupStarted.wait(timeout: .now() + 2), .success)

        // Tap keys while the engine warmup thread is still blocked.
        // If main thread attempted engineWarmupQueue.sync, this would deadlock!
        let start = CACurrentMediaTime()
        root.layoutDidTapCharacter("n", isFlick: false, touch: nil)
        root.layoutDidTapCharacter("x", isFlick: false, touch: nil)
        root.layoutDidDeleteSingle()
        root.layoutDidTapCharacter("i", isFlick: false, touch: nil)
        let elapsedMs = (CACurrentMediaTime() - start) * 1000
        XCTAssertLessThan(elapsedMs, 50, "Cold-start key taps must not block main thread")
        XCTAssertEqual(root.composition.preedit, "ni")
        XCTAssertTrue(root.isBusyTyping)

        // Tap space before warmup finishes; it should also buffer and commit once ready.
        root.layoutDidTapSpace()

        // Release warmup gate and pump main runloop for replay.
        engine.warmupGate.signal()
        let deadline = Date(timeIntervalSinceNow: 2.0)
        while proxy.text != "[ni]" && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }

        XCTAssertEqual(proxy.text, "[ni]")
        XCTAssertEqual(engine.warmUpCallCount, 1)
        XCTAssertFalse(root.composition.isComposing)
    }

    @MainActor
    func testT9KeysDuringWarmupDoNotBlockAndReplayInOrder() throws {
        let suite = "com.shuishui.test.coldstart.t9.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.enableHaptics = false
        prefs.enableKeySound = false
        prefs.predictionMode = .off

        let engine = GatedWarmupEngine()
        let proxy = RecordingProxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        root.activateEngineIfNeeded()
        XCTAssertEqual(engine.warmupStarted.wait(timeout: .now() + 2), .success)

        root.layoutDidTapCharacter("6", isFlick: false, touch: nil)
        root.layoutDidTapCharacter("4", isFlick: false, touch: nil)
        XCTAssertEqual(root.composition.preedit, "64")

        engine.warmupGate.signal()
        let deadline = Date(timeIntervalSinceNow: 2.0)
        while root.composition.candidates.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }

        XCTAssertEqual(root.composition.candidates.first?.text, "[64]")
    }

    @MainActor
    func testInactiveKeyboardLayoutViewIsLazilyCreatedAndReleasedOnMemoryWarning() throws {
        let suite = "com.shuishui.test.lazyviews.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.enabledModes = InputMode.allCases

        let root = ShuiShuiKeyboardRootView(engine: GatedWarmupEngine(), preferences: prefs)
        root.frame = CGRect(x: 0, y: 0, width: 393, height: 264)
        root.layoutIfNeeded()

        func allSubviews(_ view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap { allSubviews($0) }
        }

        let initial = allSubviews(root)
        XCTAssertTrue(initial.contains { $0 is QwertyKeyboardView })
        XCTAssertFalse(initial.contains { $0 is T9KeyboardView }, "T9 view should be lazily instantiated")

        // Switch to T9 -> T9 view is created.
        root.topBarDidSelectMode(.t9)
        let afterSwitch = allSubviews(root)
        XCTAssertTrue(afterSwitch.contains { $0 is T9KeyboardView })
        XCTAssertTrue(afterSwitch.contains { $0 is QwertyKeyboardView })

        // Memory warning drops inactive QWERTY view while keeping active T9 view.
        root.handleMemoryWarning()
        let afterWarning = allSubviews(root)
        XCTAssertTrue(afterWarning.contains { $0 is T9KeyboardView })
        XCTAssertFalse(afterWarning.contains { $0 is QwertyKeyboardView })
    }

    @MainActor
    func testMemoryWarningPreservesActiveCompositionInT9AndPinyin() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9

        let engine = GatedWarmupEngine()
        _ = engine.selectSchema(InputMode.t9.rimeSchemaID!)
        let proxy = RecordingProxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()

        for digit in ["2", "4", "8", "4"] {
            root.layoutDidTapCharacter(digit, isFlick: false)
        }
        XCTAssertTrue(root.composition.isComposing)

        // Memory pressure mid-word must not wipe T9 digits or composition.
        root.handleMemoryWarning()
        XCTAssertTrue(root.composition.isComposing)
        XCTAssertTrue(engine.isReady)

        root.layoutDidTapCharacter("4", isFlick: false)
        XCTAssertTrue(root.composition.candidates.contains { $0.text == "[24844]" })

        // Commit, then verify memory warning still releases engine session when idle.
        root.layoutDidTapSpace()
        XCTAssertFalse(root.composition.isComposing)
        root.handleMemoryWarning()
        XCTAssertFalse(engine.isReady)

        // 26-key Pinyin mid-word composition must also survive memory warning.
        prefs.currentMode = .pinyin26
        _ = engine.selectSchema(InputMode.pinyin26.rimeSchemaID!)
        root.syncPreferencesAndTheme()
        for ch in ["c", "h", "u", "i"] {
            root.layoutDidTapCharacter(ch, isFlick: false)
        }
        XCTAssertEqual(root.composition.preedit, "chui")

        root.handleMemoryWarning()
        XCTAssertTrue(root.composition.isComposing)
        XCTAssertEqual(root.composition.preedit, "chui")
        XCTAssertTrue(engine.isReady)
    }
}
