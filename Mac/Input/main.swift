import AppKit
import InputMethodKit
import ShuiShuiLogic

if CommandLine.arguments.contains("--test-engine") {
  guard ProcessInfo.processInfo.environment["SS_TEST_ROOT"] != nil else { exit(2) }
  guard NSClassFromString("ShuiInputController") != nil,
    !WordPrediction.local(after: "今天").isEmpty,
    Bundle.main.url(forResource: "ShuiNext", withExtension: "mlmodelc") != nil
  else {
    print("Missing input controller or language assets")
    exit(3)
  }

  let fm = FileManager.default
  let resURL = Bundle.main.resourceURL
  let mandarinURL = [
    resURL?.appendingPathComponent("Mandarin_full.t9"),
    resURL?.appendingPathComponent("RimeData/Mandarin_full.t9"),
  ].compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
  let gramURL = [
    resURL?.appendingPathComponent("wanxiang-lts-zh-hans.gram"),
    resURL?.appendingPathComponent("RimeData/wanxiang-lts-zh-hans.gram"),
  ].compactMap { $0 }.first { fm.fileExists(atPath: $0.path) }
  if mandarinURL != nil || gramURL != nil {
    StandaloneChineseEngine.configureDesktopLexicon(mandarinURL: mandarinURL, grammarURL: gramURL)
  }

  let testDefaults = UserDefaults(suiteName: "com.shuishui.mac.test.\(UUID().uuidString)")!
  let prefs = PreferencesStore(defaults: testDefaults)
  prefs.enableEmojiCandidates = false
  prefs.traditionalChinese = false
  let engine = StandaloneChineseEngine(preferences: prefs)

  let checks: [(schema: String, code: String, expected: String, expectedComment: String?)] = [
    ("shuishui_pinyin_smart", "nihao", "你好", nil),
    ("shuishui_double_flypy", "nihc", "你好", nil),
    ("shuishui_double_zrm", "nihk", "你好", nil),
    ("shuishui_double_mspy", "t;", "听", nil),
    ("shuishui_double_sogou", "t;", "听", nil),
    ("wubi86", "wq", "你", nil),
    ("mac_wubi_lookup", "znihao", "你好", "wqvb"),
  ]
  for check in checks {
    guard engine.selectSchema(check.schema) else {
      print("Cannot load", check.schema)
      exit(1)
    }
    let state = engine.replaceComposition(with: check.code)
    print(check.schema, check.code, state.candidates.prefix(5).map(\.text), state.committedText ?? "")
    guard let item = state.candidates.first(where: { $0.text == check.expected }),
      check.expectedComment == nil || item.comment == check.expectedComment,
      engine.selectCandidate(at: item.index).committedText == check.expected
    else {
      print("Check failed for", check.schema, check.code, "expected:", check.expected)
      exit(1)
    }
    engine.clearComposition()
  }
  exit(0)
}
let app = NSApplication.shared
let server = IMKServer(
  name: Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
  bundleIdentifier: Bundle.main.bundleIdentifier)
app.run()
