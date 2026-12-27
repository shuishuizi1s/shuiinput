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
    precondition(range.length == 1 && range.location == selectedRange().location - 1)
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
  precondition(items.count == 19)
  precondition(Set(items.compactMap(\.action)).count == items.count)
  for item in items {
    precondition(item.isEnabled && controller.responds(to: item.action!))
  }

  let preferences = PreferencesStore(defaults: .standard)
  if verifySaved {
    precondition(controller.menu().item(withTitle: "五笔 86")?.state == .on)
    precondition(controller.menu().item(withTitle: "外观 · 无界纵列")?.state == .on)
    precondition(controller.menu().item(withTitle: "选词联想 · 本地")?.state == .on)
    precondition(controller.menu().item(withTitle: "本地纠错")?.state == .on)
    precondition(preferences.pinyinCorrectionStrength == .standard)
    precondition(preferences.englishCorrectionStrength == .standard)
    print("PASS saved input preferences after relaunch")
    return
  }
  precondition(controller.menu().item(withTitle: "全拼")?.state == .on)
  precondition(controller.menu().item(withTitle: "外观 · 无界浮光")?.state == .on)
  precondition(controller.menu().item(withTitle: "关闭选词联想")?.state == .on)
  precondition(controller.menu().item(withTitle: "本地纠错")?.state == .off)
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
  click("中文候选 · 端侧 AI")
  click("中文候选 · 本地")
  click("选词联想 · 端侧 AI")
  click("关闭选词联想")
  click("选词联想 · 本地")
  click("本地纠错")
  click("本地纠错", .off)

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
  let smart = "字母或数字后用英文标点"
  precondition(controller.menu().item(withTitle: "半角")?.state == .on)
  precondition(controller.menu().item(withTitle: smart)?.state == .on)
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
  click(smart, .off)
  expect("v2", ".", "v2。")
  click(smart)
  client.exposesContext = false
  precondition(!press("9"))
  expect("9", ".", "9.")
  client.exposesContext = true
  click("全角")
  precondition(controller.menu().item(withTitle: "半角")?.state == .off)
  expect("", "9", "９")
  expect("９", ",", "９，")
  expect("", " ", "　")
  click("英文")
  expect("", "A", "Ａ")
  expect("", "z", "ｚ")
  expect("", ".", "．")
  precondition(!press("a", flags: .command))
  precondition(!press("\t"))
  click("半角")
  precondition(!press("A"))
  click("全拼")
  print("PASS context, width, shortcut and cursor tests")
  click("关闭选词联想")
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
  click("外观 · 无界栅格")
  checkPanel("你好", count: 5)
  click("外观 · 无界纵列")
  checkPanel("你好", count: 5)
  click("外观 · 无界浮光")
  checkPanel("你好", count: 5)
  controller.hidePalettes()
  controller.activateServer(client)
  checkPanel("你好", count: 5)
  precondition(press("."))
  precondition(client.text == "你好。", client.text)
  precondition(!NSApp.windows.contains { $0 is CandidateWindow && $0.isVisible })
  click("五笔 86")
  click("全角")
  client.text = ""
  for letter in "wq" { precondition(press(String(letter))) }
  checkPanel("你", count: 5)
  precondition(press("1"))
  precondition(client.text == "你", client.text)
  print("PASS Pinyin + punctuation, full-width Wubi candidate selection")

  click("半角")
  let autoCommit = "五笔四码自动上屏"
  @MainActor func typeCode(_ value: String) {
    for letter in value { precondition(press(String(letter))) }
  }
  precondition(controller.menu().item(withTitle: autoCommit)?.state == .on)
  client.text = ""
  typeCode("imya")
  precondition(client.text == "测试" && client.marked.isEmpty, "default auto-commit")
  client.text = ""
  typeCode("ggtt")
  precondition(client.text.isEmpty, "ambiguous code must wait")
  precondition(press("2") && client.text == "来来往往")
  click(autoCommit, .off)
  client.text = ""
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
  click("五笔 86")
  precondition(controller.menu().item(withTitle: autoCommit)?.state == .off)
  click(autoCommit)
  client.text = ""
  typeCode("ltif")
  precondition(client.text == "输入法" && client.marked.isEmpty)
  print("PASS Wubi four-code automatic and manual selection")
  click("外观 · 无界纵列")
  click("选词联想 · 本地")
  click("本地纠错")
  precondition(UserDefaults.standard.synchronize())
}
