import XCTest
import UIKit
import ShuiShuiLogic
@testable import ShuiShuiKeyboardUI

@MainActor
final class Proxy: NSObject, UITextDocumentProxy {
    var text = ""
    var documentIdentifier = UUID()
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
            await root.pendingPrediction?.value
            root.topBarDidSelectCandidate(at: -200)
            root.topBarDidSelectCandidate(at: -200)
            XCTAssertEqual(proxy.text, "今天天气真好")
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, "今天天气真好 ")
        }
        XCTAssertEqual(engine.selections, 3)
    }

    @MainActor
    func testFullPinyinSpaceSkipsPredictionsWhileTypingOrMovingCaret() async throws {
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
        root.layoutDidTapCharacter("j", isFlick: false)
        root.layoutDidTapSpace()
        let pending = try XCTUnwrap(root.pendingPrediction)
        root.topBarDidSelectCandidate(at: -200)
        XCTAssertEqual(proxy.text, "今天")
        root.layoutDidTapCharacter("j", isFlick: false)
        root.documentDidChange()
        await pending.value
        XCTAssertTrue(pending.isCancelled)
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "今天今天")
        let second = try XCTUnwrap(root.pendingPrediction)
        proxy.text = "今"
        root.documentDidChange()
        await second.value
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
