import AppKit
import InputMethodKit
import ShuiShuiLogic

// The controller uses the same Objective-C selectors as a real IMK text client.
@MainActor final class TestController: ShuiInputController {
  let documentClient = TestClient()
  override var input: IMKTextInput? { documentClient }
}

final class TestClient: NSObject, IMKTextInput {
  var text = ""
  var marked = ""
  var cursor: Int?
  var exposesContext = true
  func selectedRange() -> NSRange {
    NSRange(location: cursor ?? text.utf16.count, length: 0)
  }
  func attributedSubstring(from range: NSRange) -> NSAttributedString! {
    if !exposesContext { return nil }
    precondition(range.location >= 0 && range.location + range.length <= text.utf16.count)
    return NSAttributedString(string: (text as NSString).substring(with: range))
  }
  func insertText(_ string: Any!, replacementRange: NSRange) {
    marked = ""
    let value = string as! String
    let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
    text = (text as NSString).replacingCharacters(in: range, with: value)
    cursor = nil
  }
  func setMarkedText(_ text: Any!, selectionRange: NSRange, replacementRange: NSRange) {
    marked = text as? String ?? ""
  }
  func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
  func length() -> Int { text.utf16.count }
  func characterIndex(
    for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode,
    inMarkedRange: UnsafeMutablePointer<ObjCBool>!
  ) -> Int { 0 }
  func attributes(
    forCharacterIndex index: Int, lineHeightRectangle rect: UnsafeMutablePointer<NSRect>!
  ) -> [AnyHashable: Any]! { [:] }
  func validAttributesForMarkedText() -> [Any]! { [] }
  func overrideKeyboard(withKeyboardNamed name: String!) {}
  func selectMode(_ id: String!) {}
  func supportsUnicode() -> Bool { true }
  func bundleIdentifier() -> String! { "com.shuishui.MenuTests" }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String! { bundleIdentifier() }
  func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
    (text as NSString).substring(with: range)
  }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

// Run as a standalone test process, never in the installed input source.
MainActor.assumeIsolated {
  let verifySaved = CommandLine.arguments.contains("--verify-saved-settings")
  if !verifySaved {
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
  }
  _ = NSApplication.shared
  let server = IMKServer(
    name: "ShuiMenuTests_\(UUID().uuidString)", bundleIdentifier: "com.shuishui.MenuTests")
  let controller = TestController(server: server, delegate: nil, client: nil)!
  let client = controller.documentClient
  let items = controller.menu()!.items.filter { !$0.isSeparatorItem }
  precondition(items.count == 5)
  precondition(items.map(\.title) == ["全拼", "五笔 86", "英文", "打开睡睡剪贴板", "偏好设置…"])
  precondition(Set(items.compactMap(\.action)).count == items.count)
  for item in items {
    precondition(item.isEnabled && controller.responds(to: item.action!))
  }

  let preferences = PreferencesStore(defaults: .standard)
  let settingsStore = MacSettingsStore(suiteName: ProcessInfo.processInfo.processName)
  if verifySaved {
    precondition(controller.menu().item(withTitle: "五笔 86")?.state == .on)
    precondition(settingsStore.candidateStyle == .verticalSeamless)
    precondition(settingsStore.predictionMode == .local)
    precondition(settingsStore.localCorrection)
    precondition(preferences.pinyinCorrectionStrength == .standard)
    precondition(preferences.englishCorrectionStrength == .standard)
    print("PASS saved input preferences after relaunch")
    return
  }
  precondition(controller.menu().item(withTitle: "全拼")?.state == .on)
  precondition(settingsStore.candidateStyle == .floatingCapsule)
  precondition(settingsStore.predictionMode == .off)
  precondition(!settingsStore.localCorrection)
  precondition(preferences.pinyinCorrectionStrength == .off)
  precondition(preferences.englishCorrectionStrength == .off)
  precondition(preferences.predictionMode == .off && preferences.candidateMode == .local)
  print("PASS first launch: Pinyin, predictions off, both corrections off")

  @MainActor func click(_ title: String, _ expected: NSControl.StateValue = .on) {
    let item = controller.menu()!.item(withTitle: title)!
    controller.doCommand(by: item.action!, command: [kIMKCommandMenuItemName as String: item])
    precondition(controller.menu()!.item(withTitle: title)!.state == expected, title)
    print("PASS", title)
  }

  click("五笔 86")
  click("英文")
  click("全拼")
  settingsStore.candidateMode = .onDevice
  precondition(preferences.candidateMode == .onDevice)
  settingsStore.candidateMode = .local
  precondition(preferences.candidateMode == .local)
  settingsStore.predictionMode = .onDevice
  precondition(preferences.predictionMode == .onDevice)
  settingsStore.predictionMode = .off
  precondition(preferences.predictionMode == .off)
  settingsStore.predictionMode = .local
  precondition(preferences.predictionMode == .local)
  settingsStore.localCorrection = true
  precondition(preferences.englishCorrectionStrength == .standard && preferences.pinyinCorrectionStrength == .standard)
  settingsStore.localCorrection = false
  precondition(preferences.englishCorrectionStrength == .off && preferences.pinyinCorrectionStrength == .off)

  @MainActor func press(_ key: String, flags: NSEvent.ModifierFlags = [], keyCode: UInt16 = 47)
    -> Bool
  {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: key,
      charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)!
    return controller.handle(event, client: client)
  }
  @MainActor func expect(_ before: String, _ key: String, _ result: String, caret: Int? = nil) {
    client.text = before
    client.cursor = caret
    precondition(press(key))
    precondition(client.text == result, "\(before) + \(key) got \(client.text)")
  }
  precondition(!settingsStore.fullWidth)
  precondition(settingsStore.smartPunctuation)
  for (key, mark) in Typography.chineseMarks {
    expect("中文", key, "中文" + mark)
    expect("Mac", key, "Mac" + key)
    expect("７", key, "７" + key)
  }
  expect("3", ".", "3.")
  expect("12", ":", "12:")
  expect("ABC中文", ",", "ABC,中文", caret: 3)
  expect("中A", ".", "中。A", caret: 1)
  expect("", ".", "。")
  expect("🙂", ".", "🙂。")
  click("五笔 86")
  expect("v2", ".", "v2.")
  settingsStore.smartPunctuation = false
  expect("v2", ".", "v2。")
  settingsStore.smartPunctuation = true
  client.exposesContext = false
  precondition(!press("9"))
  expect("9", ".", "9.")
  client.exposesContext = true
  settingsStore.fullWidth = true
  precondition(settingsStore.fullWidth)
  expect("", "9", "９")
  expect("９", ",", "９，")
  expect("", " ", "　")
  click("英文")
  expect("", "A", "Ａ")
  expect("", "z", "ｚ")
  expect("", ".", "．")
  precondition(!press("a", flags: .command))
  precondition(!press("\t"))
  settingsStore.fullWidth = false
  precondition(!press("A"))
  click("全拼")

  @MainActor func flagsChanged(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
    let event = NSEvent.keyEvent(
      with: .flagsChanged, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: "",
      charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    return controller.handle(event, client: client)
  }
  @MainActor func tapShift(keyCode: UInt16 = 56) {
    _ = flagsChanged(.shift, keyCode: keyCode)
    _ = flagsChanged([], keyCode: keyCode)
  }

  // Caps Lock: commits active composition and uses English punctuation even after Chinese
  // or with smart punctuation disabled.
  settingsStore.smartPunctuation = false
  client.text = ""
  for letter in "nihao" { precondition(press(String(letter))) }
  _ = flagsChanged(.capsLock, keyCode: 57)
  precondition(client.text == "nihao" && client.marked.isEmpty)
  for key in Typography.chineseMarks.keys {
    client.text = "中文"
    precondition(!press(key, flags: .capsLock), "CapsLock should pass English punctuation \(key)")
  }
  _ = flagsChanged([], keyCode: 57)
  expect("中文", ".", "中文。")

  // Tap Shift: switches to English with English punctuation, and back to previous Chinese mode.
  client.text = ""
  for letter in "hello" { precondition(press(String(letter))) }
  tapShift(keyCode: 56)
  precondition(client.text == "hello" && client.marked.isEmpty)
  precondition(controller.menu().item(withTitle: "英文")?.state == .on)
  for key in Typography.chineseMarks.keys {
    client.text = "中文"
    precondition(!press(key), "Shift-English should pass English punctuation \(key)")
  }
  tapShift(keyCode: 60)
  precondition(controller.menu().item(withTitle: "全拼")?.state == .on)
  expect("中文", ",", "中文，")

  // Shift + punctuation stays in Chinese mode and still emits Chinese punctuation.
  _ = flagsChanged(.shift, keyCode: 56)
  client.text = "中文"
  precondition(press("?", flags: .shift))
  precondition(client.text == "中文？")
  _ = flagsChanged([], keyCode: 56)
  precondition(controller.menu().item(withTitle: "全拼")?.state == .on)

  // Shift + Control combo does not trigger Shift switch.
  _ = flagsChanged(.shift, keyCode: 56)
  _ = flagsChanged([.shift, .control], keyCode: 59)
  _ = flagsChanged(.shift, keyCode: 59)
  _ = flagsChanged([], keyCode: 56)
  precondition(controller.menu().item(withTitle: "全拼")?.state == .on)

  // Tap Shift remembers Wubi 86 when toggling to English and back.
  click("五笔 86")
  tapShift(keyCode: 56)
  precondition(controller.menu().item(withTitle: "英文")?.state == .on)
  tapShift(keyCode: 56)
  precondition(controller.menu().item(withTitle: "五笔 86")?.state == .on)
  click("全拼")
  settingsStore.smartPunctuation = true
  print("PASS context, width, shortcut, CapsLock, Shift and cursor tests")
  settingsStore.predictionMode = .off
  @MainActor func checkPanel(_ expected: String, count: Int) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    let windows = NSApp.windows.compactMap { $0 as? CandidateWindow }.filter(\.isVisible)
    precondition(windows.count == 1, "Expected one visible candidate window")
    let window = windows[0]
    precondition(!window.isKeyWindow && !window.hidesOnDeactivate)
    precondition(NSScreen.screens.contains { $0.visibleFrame.contains(window.frame) })
    let view = window.contentView!
    func collectButtons(_ root: NSView) -> [NSButton] {
      root.subviews.flatMap { sub in
        (sub as? NSButton).map { [$0] } ?? collectButtons(sub)
      }
    }
    let buttons = collectButtons(view)
    precondition(buttons.count == count && buttons[0].toolTip == expected)
    precondition(buttons[0].attributedTitle.string.hasSuffix(expected), "Missing label: \(expected)")
    for button in buttons {
      let frame = button.convert(button.bounds, to: view)
      precondition(!button.isHiddenOrHasHiddenAncestor && view.bounds.contains(frame))
      precondition(frame.width >= button.attributedTitle.size().width)
    }
    func collectLabels(_ root: NSView) -> [NSTextField] {
      root.subviews.flatMap { sub in
        (sub as? NSTextField).map { [$0] } ?? collectLabels(sub)
      }
    }
    for label in collectLabels(view) where !label.isHiddenOrHasHiddenAncestor && !label.stringValue.isEmpty {
      precondition(
        label.frame.width >= ceil(label.fittingSize.width),
        "Label truncated: \(label.stringValue) frame=\(label.frame.width) fit=\(label.fittingSize.width)")
    }
    print("PASS visible candidates", expected, buttons.count)
  }
  let screen = NSRect(x: -1440, y: -90, width: 1440, height: 870)
  let caret = NSRect(x: -10, y: -85, width: 0, height: 22)
  let frame = CandidateWindow.placement(
    size: .init(width: 310, height: 44), caret: caret, bounds: screen)
  precondition(screen.contains(frame) && frame.minY > caret.maxY && frame.maxX == screen.maxX)
  client.text = ""
  for letter in "nihao" { precondition(press(String(letter))) }
  checkPanel("你好", count: 5)
  precondition(
    NSApp.windows.compactMap { $0 as? CandidateWindow }.first(where: \.isVisible)?.appearance == nil,
    "Floating capsule should follow system appearance")
  settingsStore.candidateStyle = .frostedSeamless
  checkPanel("你好", count: 5)
  settingsStore.candidateStyle = .seamlessGrid
  checkPanel("你好", count: 5)
  settingsStore.candidateStyle = .verticalSeamless
  checkPanel("你好", count: 5)
  settingsStore.candidateStyle = .floatingCapsule
  checkPanel("你好", count: 5)
  controller.hidePalettes()
  controller.activateServer(client)
  checkPanel("你好", count: 5)
  precondition(press(","))
  precondition(client.text == "你好，", client.text)
  precondition(!NSApp.windows.contains { $0 is CandidateWindow && $0.isVisible })

  // Full Pinyin URL / Email mode: punctuation (., @, :, /) stays in preedit without committing.
  client.text = ""
  for ch in "baidu." { precondition(press(String(ch))) }
  precondition(client.text.isEmpty && client.marked == "baidu.", "URL mode must not commit on dot")
  checkPanel("baidu.com", count: 5)
  precondition(press(" ") && client.text == "baidu.com" && client.marked.isEmpty)

  client.text = ""
  for ch in "www.go" { precondition(press(String(ch))) }
  precondition(client.text.isEmpty && client.marked == "www.go")
  checkPanel("www.google.com", count: 5)
  precondition(press(" ") && client.text == "www.google.com" && client.marked.isEmpty)

  client.text = ""
  for ch in "apple." { precondition(press(String(ch))) }
  checkPanel("apple.com", count: 5)
  precondition(press("\r", keyCode: 36) && client.text == "apple." && client.marked.isEmpty)

  client.text = ""
  for ch in "alice@g" { precondition(press(String(ch))) }
  checkPanel("alice@gmail.com", count: 2)
  precondition(press(" ") && client.text == "alice@gmail.com" && client.marked.isEmpty)

  // Backspace from URL mode back to pure letters seamlessly restores Pinyin composition.
  client.text = ""
  for ch in "nihao." { precondition(press(String(ch))) }
  precondition(client.text.isEmpty && client.marked == "nihao.")
  precondition(press("\u{7F}", keyCode: 51))
  checkPanel("你好", count: 5)
  precondition(press(" ") && client.text == "你好")
  precondition(press(".") && client.text == "你好。", client.text)

  // Hyphen and equals append in URL mode instead of paging.
  client.text = ""
  for ch in "my.com/a-b=9" { precondition(press(String(ch))) }
  precondition(client.text.isEmpty && client.marked == "my.com/a-b=9")
  precondition(press("\r", keyCode: 36) && client.text == "my.com/a-b=9")

  // Committed-context URL / Email recognition (already on screen before cursor).
  client.text = "baidu"
  precondition(press("."))
  precondition(client.text == "baidu" && client.marked == ".")
  checkPanel(".com", count: 5)
  precondition(press(" ") && client.text == "baidu.com" && client.marked.isEmpty)

  client.text = "GMAIL"
  precondition(press("."))
  precondition(client.text == "GMAIL" && client.marked == ".")
  checkPanel(".com", count: 5)
  precondition(press(" ") && client.text == "GMAIL.com" && client.marked.isEmpty)

  client.text = "www."
  precondition(press("g"))
  precondition(client.text == "www." && client.marked == "g")
  checkPanel("google.com", count: 5)
  precondition(press(" ") && client.text == "www.google.com" && client.marked.isEmpty)

  client.text = "alice@"
  precondition(press("g"))
  precondition(client.text == "alice@" && client.marked == "g")
  checkPanel("gmail.com", count: 2)
  precondition(press(" ") && client.text == "alice@gmail.com" && client.marked.isEmpty)

  client.text = "alice"
  precondition(press("@") && press("g"))
  precondition(client.text == "alice" && client.marked == "@g")
  checkPanel("@gmail.com", count: 2)
  precondition(press(" ") && client.text == "alice@gmail.com" && client.marked.isEmpty)

  // Bare `@` keeps Chinese #1 while offering email domain at #2.
  client.text = "@"
  precondition(press("g") && press("m"))
  precondition(press("2") && client.text == "@gmail.com", client.text)
  print("PASS Full Pinyin URL and email mode")
  click("五笔 86")
  settingsStore.fullWidth = true
  client.text = ""
  for letter in "wq" { precondition(press(String(letter))) }
  checkPanel("你", count: 5)
  precondition(press("1"))
  precondition(client.text == "你", client.text)
  print("PASS Pinyin + punctuation, full-width Wubi candidate selection")

  settingsStore.fullWidth = false
  @MainActor func typeCode(_ value: String) {
    for letter in value { precondition(press(String(letter))) }
  }
  precondition(settingsStore.wubiAutoCommit)
  client.text = ""
  typeCode("z")
  precondition(client.marked.contains("输入拼音查五笔") && client.text.isEmpty)
  typeCode("ni")
  checkPanel("你  wq wqi wqiy", count: 5)
  settingsStore.candidateStyle = .frostedSeamless
  checkPanel("你  wq wqi wqiy", count: 5)
  settingsStore.candidateStyle = .seamlessGrid
  checkPanel("你  wq wqi wqiy", count: 5)
  settingsStore.candidateStyle = .verticalSeamless
  checkPanel("你  wq wqi wqiy", count: 5)
  settingsStore.candidateStyle = .floatingCapsule
  typeCode("hao")
  checkPanel("你好  wqvb", count: 5)
  precondition(press(" ") && client.text == "你好" && client.marked.isEmpty)
  typeCode("zzhongguo")
  checkPanel("中国  khlg", count: 5)
  precondition(press("2") && client.text.hasPrefix("你好") && client.text.count > 2 && client.marked.isEmpty)
  typeCode("zshi")
  for _ in 0..<4 { precondition(press("=")) }
  do {
    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    let window = NSApp.windows.compactMap { $0 as? CandidateWindow }.filter(\.isVisible)[0]
    let buttons = window.contentView!.subviews.flatMap { sub -> [NSButton] in
      func collect(_ v: NSView) -> [NSButton] {
        v.subviews.flatMap { s in (s as? NSButton).map { [$0] } ?? collect(s) }
      }
      return (sub as? NSButton).map { [$0] } ?? collect(sub)
    }
    precondition(buttons.count == 5 && (buttons[0].toolTip?.contains("  ") ?? false),
                 "Expected 5 paged Wubi lookup candidates with codes, got: \(buttons.first?.toolTip ?? "nil")")
  }
  let beforePagedPick = client.text
  precondition(press("1") && client.text.count == beforePagedPick.count + 1)
  let afterPagedPick = client.text
  typeCode("zn")
  precondition(press("\u{7F}", keyCode: 51) && client.marked.contains("输入拼音查五笔"))
  precondition(press("\u{7F}", keyCode: 51) && client.marked.isEmpty)
  precondition(client.text == afterPagedPick)
  print("PASS Wubi pinyin lookup, code display, paging, selection and backspace")
  client.text = ""
  typeCode("imya")
  precondition(client.text == "测试" && client.marked.isEmpty, "default auto-commit")
  client.text = ""
  typeCode("ggtt")
  precondition(client.text.isEmpty, "ambiguous code must wait")
  precondition(press("2") && client.text == "来来往往")
  settingsStore.wubiAutoCommit = false
  client.text = ""
  typeCode("zxi'an")
  checkPanel("西安  sgpv", count: 5)
  precondition(press("\u{1B}", keyCode: 53) && client.text.isEmpty && client.marked.isEmpty)
  typeCode("imya")
  precondition(client.text.isEmpty && client.marked == "imya", "manual selection at four codes")
  checkPanel("测试", count: 1)
  precondition(press(" ") && client.text == "测试")
  client.text = ""
  typeCode("wq")
  checkPanel("你", count: 5)
  precondition(press(" ") && client.text == "你")
  client.text = ""
  typeCode("ltif")
  precondition(client.text.isEmpty && client.marked == "ltif")
  precondition(press("\u{7F}", keyCode: 51) && client.marked == "lti")
  typeCode("f")
  precondition(press("1") && client.text == "输入法")
  client.text = ""
  typeCode("imya")
  precondition(press("\u{1B}", keyCode: 53) && client.text.isEmpty && client.marked.isEmpty)
  typeCode("imyaltif")
  precondition(client.text == "测试" && client.marked == "ltif", "continuous Wubi")
  precondition(press(" ") && client.text == "测试输入法")
  click("全拼")
  client.text = ""
  typeCode("zhongguo")
  checkPanel("中国", count: 5)
  precondition(press(" ") && client.text == "中国")
  click("五笔 86")
  precondition(!settingsStore.wubiAutoCommit)
  settingsStore.wubiAutoCommit = true
  client.text = ""
  typeCode("ltif")
  precondition(client.text == "输入法" && client.marked.isEmpty)
  print("PASS Wubi four-code automatic and manual selection")
  settingsStore.candidateStyle = .verticalSeamless
  settingsStore.predictionMode = .local
  settingsStore.localCorrection = true
  precondition(UserDefaults.standard.synchronize())
}
