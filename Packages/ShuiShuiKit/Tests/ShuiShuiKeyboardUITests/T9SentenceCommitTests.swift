import XCTest
import ShuiShuiLogic
import ShuiShuiRimeEngine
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
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Resources").standardizedFileURL
        let engine = RimeEngineAdapter(bundle: try XCTUnwrap(Bundle(url: resources)), preferences: prefs)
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
}
