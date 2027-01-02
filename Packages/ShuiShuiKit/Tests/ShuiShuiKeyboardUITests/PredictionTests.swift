import XCTest
import UIKit
import ShuiShuiLogic
import ShuiShuiCloudSuggestions
@testable import ShuiShuiKeyboardUI

@MainActor
final class Proxy: NSObject, UITextDocumentProxy {
    var text = ""
    var documentIdentifier = UUID()
    private(set) var contextReadCount = 0
    var documentContextBeforeInput: String? {
        contextReadCount += 1
        return text
    }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !text.isEmpty }
    var isSecureTextEntry = false
    func insertText(_ text: String) { self.text += text }
    func deleteBackward() { if hasText { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

final class TestEngine: InputEngineProtocol {
    var activeSchemaID: String?
    let isReady = true
    var selections = 0
    var typedASCII = ""
    var choices = [Candidate(index: 7, text: "今天")]
    func startIfNeeded() {}
    func selectSchema(_ schemaID: String) -> Bool { activeSchemaID = schemaID; return true }
    func processASCII(_ scalar: UInt32) -> CompositionState {
        if let ch = UnicodeScalar(scalar) { typedASCII.append(Character(ch)) }
        return CompositionState(preedit: "jin tian", candidates: choices)
    }
    func replaceComposition(with asciiString: String) -> CompositionState { processASCII(0) }
    func processBackspace() -> CompositionState { .empty }
    func selectCandidate(at index: Int) -> CompositionState {
        XCTAssertTrue(choices.contains { $0.index == index })
        selections += 1
        return CompositionState(preedit: "", committedText: choices.first { $0.index == index }?.text)
    }
    func fetchCandidates(offset: Int, limit: Int) -> [Candidate] { [] }
    func commitComposition() -> String? { nil }
    func clearComposition() { typedASCII = "" }
    func handleMemoryWarning() {}
    func syncUserDictionary() {}
}

final class PredictionTests: XCTestCase {
    @MainActor
    func testSelectionAndChainingWithoutFullAccess() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        let engine = TestEngine()
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        for mode in [InputMode.pinyin26, .t9, .wubi86] {
            prefs.currentMode = mode
            prefs.cloudPinyinEnabled = true
            prefs.predictionMode = mode == .t9 ? .online : .local
            root.syncPreferencesAndTheme()
            proxy.text = ""
            root.layoutDidTapCharacter(mode == .t9 ? "6" : "j", isFlick: false)
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, "今天")
            root.documentDidChange()
            root.topBarDidSelectCandidate(at: -200)
            root.topBarDidSelectCandidate(at: -200)
            XCTAssertEqual(proxy.text, "今天天气真好")
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, "今天天气真好 ")
        }
        XCTAssertEqual(engine.selections, 3)
    }

    @MainActor
    func testFullPinyinSpaceShowsPredictionsImmediatelyAndDismissesOnTypingOrCaretMove() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.predictionMode = .local
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()

        // Space commit shows predictions synchronously without flashing back to toolbar.
        root.layoutDidTapCharacter("j", isFlick: false)
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "今天")
        XCTAssertEqual(root.topBarCandidatesForTesting.first?.text, "天气")

        // Typing next character immediately replaces predictions with new composition.
        root.layoutDidTapCharacter("j", isFlick: false)
        root.documentDidChange()
        XCTAssertTrue(root.composition.isComposing)
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "今天今天")
        XCTAssertEqual(root.topBarCandidatesForTesting.first?.text, "天气")

        // Moving caret to different text dismisses predictions immediately.
        proxy.text = "今"
        root.documentDidChange()
        root.topBarDidSelectCandidate(at: -200)
        XCTAssertEqual(proxy.text, "今")
    }

    @MainActor
    func testNoStaleSelectionOnDismissDeleteDisableOrFieldChange() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()
        for action in ["close", "delete", "off", "field", "cursor", "secure", "hide"] {
            proxy.text = ""
            proxy.isSecureTextEntry = action == "secure"
            prefs.predictionMode = action == "off" ? .off : .local
            root.layoutDidTapCharacter("j", isFlick: false)
            root.topBarDidSelectCandidate(at: 7)
            switch action {
            case "close": root.topBarDidDismissPredictions()
            case "delete": root.layoutDidDeleteSingle()
            case "field": proxy.documentIdentifier = UUID(); root.documentDidChange()
            case "cursor": proxy.text = "今"; root.documentDidChange()
            case "hide": root.endSuggestionSession()
            default: break
            }
            root.topBarDidSelectCandidate(at: -200)
            XCTAssertEqual(proxy.text, action == "delete" || action == "cursor" ? "今" : "今天", action)
        }
    }

    @MainActor
    func testNilDocumentIdentifierDoesNotCrashOrClearComposition() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26

        let validProxy = Proxy()
        let nilProxy = NilDocumentIDProxy()
        var currentProxy: UITextDocumentProxy = validProxy

        let root = ShuiShuiKeyboardRootView(engine: TestEngine(), preferences: prefs)
        root.textProxyProvider = { currentProxy }
        root.syncPreferencesAndTheme()
        root.layoutDidTapCharacter("j", isFlick: false)
        XCTAssertTrue(root.composition.isComposing)

        // Simulate UIKit returning nil from -[UITextDocumentProxy documentIdentifier] on screenshot.
        currentProxy = nilProxy
        XCTAssertNil(nilProxy.safeDocumentIdentifier)
        root.documentDidChange()
        XCTAssertTrue(root.composition.isComposing)

        // English typing & backspace must also handle a nil documentIdentifier without trapping.
        let english = EnglishTyping()
        english.insert("a", into: nilProxy, strength: .standard, touch: nil)
        english.insert(" ", into: nilProxy, strength: .standard, touch: nil)
        english.backspace(in: nilProxy)
        XCTAssertEqual(nilProxy.text, "a")
    }

    @MainActor
    func testOnlineSuggestionsDoNotDisplaceVisibleDefaultCandidatesOrPredictions() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        prefs.candidateMode = .online
        prefs.predictionMode = .online

        let engine = TestEngine()
        engine.choices = [
            Candidate(index: 0, text: "今天"),
            Candidate(index: 1, text: "进天"),
            Candidate(index: 2, text: "金天"),
            Candidate(index: 3, text: "紧贴"),
            Candidate(index: 4, text: "津贴"),
            Candidate(index: 5, text: "锦添"),
            Candidate(index: 6, text: "尽添"),
        ]

        // Force slow-window arrival (delay 25ms > fastWindow 5ms) so default visible items must not shift.
        var queriedPredictions: [String] = []
        let cloud = CloudSuggestionSession(delay: .milliseconds(25), fastWindow: .milliseconds(5)) { isPrediction, query in
            if isPrediction { queriedPredictions.append(query) }
            return isPrediction ? ["云联想一", "云联想二"] : ["云候选一", "云候选二"]
        }

        let proxy = Proxy()
        let personal = PersonalPredictionStore(defaults: defaults)
        let root = ShuiShuiKeyboardRootView(
            engine: engine,
            preferences: prefs,
            personalPredictions: personal,
            cloud: cloud
        )
        root.hasFullAccessProvider = { true }
        root.textProxyProvider = { proxy }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        root.syncPreferencesAndTheme()

        // 1. Slow online composing candidates must not push out visible default candidates (#1, #2, ...).
        root.layoutDidTapCharacter("j", isFlick: false)
        root.layoutIfNeeded()
        let beforeComposing = root.topBarCandidatesForTesting
        XCTAssertEqual(beforeComposing.prefix(2).map(\.text), ["今天", "进天"])

        try await Task.sleep(for: .milliseconds(80))
        let afterComposing = root.topBarCandidatesForTesting
        XCTAssertTrue(afterComposing.contains { $0.text == "云候选一" })
        XCTAssertEqual(afterComposing[0].text, "今天")
        XCTAssertEqual(afterComposing[1].text, "进天")
        let cloudIdx = try XCTUnwrap(afterComposing.firstIndex { $0.text == "云候选一" })
        XCTAssertGreaterThanOrEqual(cloudIdx, 2)

        // Tapping the 2nd displayed candidate still commits the original 2nd default candidate.
        root.topBarDidSelectCandidate(at: afterComposing[1].index)
        XCTAssertEqual(proxy.text, "进天")

        // Retyping the same pinyin hits the LRU cache synchronously in 0ms (fast window -> blends into slot 2 on first frame).
        root.layoutDidTapCharacter("j", isFlick: false)
        root.layoutIfNeeded()
        let cachedComposing = root.topBarCandidatesForTesting
        XCTAssertEqual(cachedComposing[0].text, "今天")
        XCTAssertEqual(cachedComposing[1].text, "云候选一")
        root.topBarDidDismissPredictions()

        // 2. Online post-selection predictions carry recent Chinese context and do not displace visible items when slow.
        proxy.text = "北京"
        root.layoutDidTapCharacter("j", isFlick: false)
        root.topBarDidSelectCandidate(at: 0) // commits "今天", proxy ends with "北京今天"
        root.layoutIfNeeded()
        let beforePred = root.topBarCandidatesForTesting
        XCTAssertGreaterThanOrEqual(beforePred.count, 2)
        let originalFirstPred = beforePred[0].text
        let originalSecondPred = beforePred[1].text

        try await Task.sleep(for: .milliseconds(80))
        let afterPred = root.topBarCandidatesForTesting
        XCTAssertEqual(queriedPredictions.last, "北京今天")
        XCTAssertTrue(afterPred.contains { $0.text == "云联想一" })
        XCTAssertEqual(afterPred[0].text, originalFirstPred)
        XCTAssertEqual(afterPred[1].text, originalSecondPred)

        // Tapping the cloud prediction still works by its negative index.
        let cloudPred = try XCTUnwrap(afterPred.first { $0.text == "云联想一" })
        root.topBarDidSelectCandidate(at: cloudPred.index)
        XCTAssertEqual(proxy.text, "北京今天云联想一")

        // 3. Personal bigram learning surfaces user's repeated transitions at slot 0 synchronously (0ms).
        prefs.predictionMode = .local
        personal.recordTransition(from: "今天", to: "露营")
        personal.recordTransition(from: "今天", to: "露营")
        personal.recordTransition(from: "今天", to: "露营")
        proxy.text = ""
        root.layoutDidTapCharacter("j", isFlick: false)
        root.topBarDidSelectCandidate(at: 0) // commits "今天"
        root.layoutIfNeeded()
        XCTAssertEqual(root.topBarCandidatesForTesting.first?.text, "露营")
        withExtendedLifetime(window) {}
    }

    func testOnDeviceShuiNextModelLoadsAndGeneratesPredictions() async {
        let model = DeviceLanguageModel(memoryAvailable: { true })
        await model.warmUp()
        let loaded = await model.isLoaded
        XCTAssertTrue(loaded, "Expected bundled ShuiNext.mlmodelc to load on iOS")

        let base = [Candidate(index: -200, text: "的"), Candidate(index: -201, text: "了")]
        let ranked = await model.rank(base, context: "我们今天去", for: .prediction)
        XCTAssertFalse(ranked.isEmpty)
        await model.unload()
        let unloaded = await model.isLoaded
        XCTAssertFalse(unloaded)
    }
}

@MainActor
private final class NilDocumentIDProxy: NSObject, UITextDocumentProxy {
    private static let installNilGetter: Void = {
        let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
        let block: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
        let imp = imp_implementationWithBlock(block)
        class_replaceMethod(NilDocumentIDProxy.self, selector, imp, "@@:")
    }()

    override init() {
        _ = Self.installNilGetter
        super.init()
    }

    var text = ""
    var documentIdentifier: UUID { UUID() }
    var documentContextBeforeInput: String? { text }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !text.isEmpty }
    var isSecureTextEntry = false
    func insertText(_ text: String) { self.text += text }
    func deleteBackward() { if hasText { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}
