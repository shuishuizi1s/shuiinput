import AppKit
import InputMethodKit
import ShuiShuiLogic
import ShuiShuiRimeEngine

if CommandLine.arguments.contains("--test-engine") {
  guard ProcessInfo.processInfo.environment["SS_TEST_ROOT"] != nil else { exit(2) }
  guard NSClassFromString("ShuiInputController") != nil,
    !WordPrediction.local(after: "今天").isEmpty,
    Bundle.main.url(forResource: "ShuiNext", withExtension: "mlmodelc") != nil
  else {
    print("Missing input controller or language assets")
    exit(3)
  }
  let engine = RimeEngineAdapter(
    preferences: PreferencesStore(defaults: UserDefaults(suiteName: UUID().uuidString)!))
  for (schema, code, expected) in [
    ("shuishui_pinyin_smart", "nihao", "你好"), ("wubi86", "wq", "你"),
    ("mac_wubi_lookup", "znihao", "你好"),
  ] {
    guard engine.selectSchema(schema) else {
      print("Cannot load", schema)
      exit(1)
    }
    let state = engine.replaceComposition(with: code)
    print(schema, code, state.candidates.prefix(5).map(\.text), state.committedText ?? "")
    guard let item = state.candidates.first(where: { $0.text == expected }),
      schema != "mac_wubi_lookup" || item.comment == "wqvb",
      engine.selectCandidate(at: item.index).committedText == expected
    else { exit(1) }
    engine.clearComposition()
  }
  exit(0)
}
let app = NSApplication.shared
let server = IMKServer(
  name: Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
  bundleIdentifier: Bundle.main.bundleIdentifier)
app.run()
