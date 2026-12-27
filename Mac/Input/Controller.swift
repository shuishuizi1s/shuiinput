import AppKit
import InputMethodKit
import ShuiShuiCloudSuggestions
import ShuiShuiLogic
import ShuiShuiRimeEngine

@MainActor
private final class CandidateWindow: NSPanel {
  private let row = NSStackView()
  var select: ((Int) -> Void)?
  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isOpaque = false
    backgroundColor = .clear
    level = .popUpMenu
    hasShadow = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    let glass = NSVisualEffectView()
    glass.material = .popover
    glass.state = .active
    glass.wantsLayer = true
    glass.layer?.cornerRadius = 11
    glass.layer?.masksToBounds = true
    contentView = glass
    row.spacing = 3
    glass.addSubview(row)
  }
  @objc private func pick(_ sender: NSButton) { select?(sender.tag) }
  func show(_ items: [Candidate], start: Int, current: Int, client: IMKTextInput) {
    row.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    var caret = NSRect.zero
    _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
    let bounds =
      (NSScreen.screens.first { $0.frame.contains(caret.origin) } ?? screen)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    for (i, item) in items.dropFirst(start).prefix(5).enumerated() {
      let button = NSButton(title: "", target: self, action: #selector(pick))
      button.isBordered = false
      button.tag = i + start
      button.wantsLayer = true
      button.layer?.cornerRadius = 7
      let chosen = button.tag == current
      button.layer?.backgroundColor = chosen ? NSColor.controlAccentColor.cgColor : nil
      let label = " \(i+1)  " + String(item.text.prefix(12)) + " "
      button.attributedTitle = NSAttributedString(
        string: label,
        attributes: [
          .font: NSFont.systemFont(ofSize: 16, weight: .medium),
          .foregroundColor: chosen ? NSColor.white : NSColor.labelColor,
        ])
      button.toolTip = item.text
      button.heightAnchor.constraint(equalToConstant: 32).isActive = true
      button.widthAnchor.constraint(
        equalToConstant: min(bounds.width / 5 - 6, button.attributedTitle.size().width + 10)
      ).isActive = true
      row.addArrangedSubview(button)
    }
    let size = row.fittingSize
    row.frame = NSRect(origin: NSPoint(x: 6, y: 6), size: size)
    let width = size.width + 12
    let height = size.height + 12
    let x = max(bounds.minX, min(caret.minX, bounds.maxX - width))
    let y = caret.minY - height - 5
    setFrame(
      NSRect(
        x: x, y: min(bounds.maxY - height, y < bounds.minY ? caret.maxY + 5 : y),
        width: width, height: height), display: true)
    orderFrontRegardless()
  }
}

@objc(ShuiInputController)
@MainActor final class ShuiInputController: IMKInputController {
  private static let prefs = PreferencesStore(defaults: .standard)
  private static let engine = RimeEngineAdapter(preferences: prefs)
  private static let model = DeviceLanguageModel()
  private static weak var owner: ShuiInputController?
  private let panel = CandidateWindow()
  private let online = CloudSuggestionSession()
  private var input: IMKTextInput? { client() }
  private var spelling = EnglishCorrectionSession()
  private let document = UUID()
  private var code = "", context = ""
  private var choices = [Candidate]()
  private var index = 0, generation = 0
  private var prediction = false
  private var canPage = false
  private var mode: InputMode {
    get { InputMode(rawValue: UserDefaults.standard.string(forKey: "macMode") ?? "") ?? .pinyin26 }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "macMode") }
  }
  private let here = NSRange(location: NSNotFound, length: 0)

  override func recognizedEvents(_ sender: Any!) -> Int {
    Int(NSEvent.EventTypeMask.keyDown.rawValue)
  }
  override func activateServer(_ sender: Any!) {
    super.activateServer(sender)
    Self.owner?.cancel()
    Self.owner = self
    context = ""
    spelling = EnglishCorrectionSession()
  }
  override func deactivateServer(_ sender: Any!) {
    if Self.owner === self {
      commitComposition(sender)
      Self.owner = nil
    }
    panel.orderOut(nil)
    super.deactivateServer(sender)
  }
  override func hidePalettes() { panel.orderOut(nil) }
  override func commitComposition(_ sender: Any!) {
    if !code.isEmpty { input?.insertText(code, replacementRange: here) }
    reset()
  }
  private func reset() {
    generation += 1
    online.reset()
    if Self.owner === self { Self.engine.clearComposition() }
    code = ""
    choices = []
    index = 0
    canPage = false
    prediction = false
    panel.orderOut(nil)
  }
  private func cancel() {
    if !code.isEmpty {
      input?.setMarkedText(
        "", selectionRange: NSRange(location: 0, length: 0), replacementRange: here)
    }
    reset()
  }
  private func draw() {
    guard !choices.isEmpty, let client = input, Self.owner === self else {
      panel.orderOut(nil)
      return
    }
    panel.select = { [weak self] in self?.choose($0) }
    panel.show(choices, start: index / 5 * 5, current: index, client: client)
  }
  private func present(_ state: CompositionState, after word: String? = nil) {
    generation += 1
    online.reset()
    prediction = word != nil
    index = 0
    choices = state.candidates
    canPage = !prediction && state.hasMoreCandidates
    draw()
    let request = generation
    let valid = { @MainActor [weak self] in
      guard let self else { return false }
      return Self.owner === self && self.generation == request && self.index == 0
    }
    let merge = { @MainActor [weak self] in
      guard let self, valid() else { return }
      self.choices = self.online.merging(with: state.candidates)
      self.draw()
    }
    if let word, Self.prefs.predictionMode == .online {
      online.predict(after: word, local: choices, allowed: valid, onResults: merge)
    } else if !prediction && Self.prefs.candidateMode == .online {
      online.update(mode: mode, composition: state, allowed: valid, onResults: merge)
    } else if prediction
      ? Self.prefs.predictionMode == .onDevice : Self.prefs.candidateMode == .onDevice
    {
      let previous = context
      let kind: DeviceLanguageModel.Purpose = prediction ? .prediction : .input
      Task { [weak self] in
        let sorted = await Self.model.rank(state.candidates, context: previous, for: kind)
        if valid() {
          self?.choices = sorted
          self?.draw()
        }
      }
    }
  }
  private func finish(_ word: String) {
    reset()
    input?.insertText(word, replacementRange: here)
    context = String((context + word).suffix(2))
    guard Self.prefs.predictionMode != .off else { return }
    let next = WordPrediction.local(after: word).enumerated().map {
      Candidate(index: -200 - $0.offset, text: $0.element)
    }
    present(CompositionState(preedit: "", candidates: next), after: word)
  }
  private func update(_ raw: CompositionState) {
    if let text = raw.committedText, !text.isEmpty {
      if !raw.isComposing {
        finish(text)
        return
      }
      input?.insertText(text, replacementRange: here)
    }
    let state =
      mode == .pinyin26
      ? raw.correctingPinyin(strength: Self.prefs.pinyinCorrectionStrength, touches: []) : raw
    let marked = state.preedit.isEmpty ? code : state.preedit
    input?.setMarkedText(
      marked, selectionRange: NSRange(location: marked.utf16.count, length: 0),
      replacementRange: here)
    present(state)
  }
  private func choose(_ n: Int) {
    guard choices.indices.contains(n), Self.owner === self else { return }
    let item = choices[n]
    if item.index < 0 {
      finish(item.text)
      return
    }
    let state = Self.engine.selectCandidate(at: item.index)
    if state.isComposing {
      code = state.preedit.replacingOccurrences(of: " ", with: "")
      update(state)
    } else {
      finish(state.committedText ?? item.text)
    }
  }
  private func move(_ requested: Int) {
    if requested >= choices.count && canPage {
      let more = Self.engine.fetchCandidates(
        offset: choices.filter { $0.index >= 0 }.count, limit: 20)
      canPage = more.count == 20
      choices += more
    }
    index = max(0, min(choices.count - 1, requested))
    draw()
  }
  private func english(_ event: NSEvent, _ key: String) -> Bool {
    guard Self.prefs.englishCorrectionStrength != .off, let client = input else { return false }
    if key.count == 1, let c = key.first, c.isASCII && c.isLetter {
      spelling.record(letter: key, in: document)
      return false
    }
    let cursor = client.selectedRange()
    guard cursor.location != NSNotFound, cursor.length == 0, cursor.location > 0 else {
      spelling = .init()
      return false
    }
    let count = min(64, cursor.location)
    guard
      let before = client.attributedSubstring(
        from: NSRange(location: cursor.location - count, length: count))?.string
    else {
      spelling = .init()
      return false
    }
    let edit: EnglishCorrectionSession.Edit?
    if event.keyCode == 51 {
      edit = spelling.backspace(before: before, in: document)
    } else if key.count == 1 && " ,.;?!:".contains(key) {
      let after = client.attributedSubstring(from: NSRange(location: cursor.location, length: 1))?
        .string
      edit = spelling.finish(
        delimiter: key, before: before, after: after, in: document,
        strength: Self.prefs.englishCorrectionStrength
      ) { word in
        let checker = NSSpellChecker.shared
        let range = checker.checkSpelling(
          of: word, startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: 0,
          wordCount: nil)
        guard range.location != NSNotFound else { return nil }
        return checker.guesses(
          forWordRange: range, in: word, language: "en_US", inSpellDocumentWithTag: 0)
      }
    } else {
      spelling = .init()
      return false
    }
    guard let edit, edit.deleteCount <= count else { return false }
    client.insertText(
      edit.insertion,
      replacementRange: NSRange(
        location: cursor.location - edit.deleteCount, length: edit.deleteCount))
    return true
  }

  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event, event.type == .keyDown else { return false }
    if Self.owner !== self {
      Self.owner?.cancel()
      Self.owner = self
    }
    let flags = event.modifierFlags
    let key = event.characters ?? ""
    if flags.intersection([.command, .control, .option, .shift]) == [.control, .shift]
      && event.keyCode == 49
    {
      switchMode(mode == .english ? .pinyin26 : mode == .pinyin26 ? .wubi86 : .english)
      return true
    }
    if !flags.intersection([.command, .option, .control]).isEmpty {
      spelling = .init()
      if prediction { reset() } else if !code.isEmpty { commitComposition(sender) }
      return false
    }
    if mode == .english { return english(event, key) }
    if !choices.isEmpty {
      switch event.keyCode {
      case 123, 126:
        move(index - 1)
        return true
      case 124, 125:
        move(index + 1)
        return true
      case 116:
        move(index - 5)
        return true
      case 121:
        move(index + 5)
        return true
      default: break
      }
      if let n = Int(key), (1...5).contains(n) {
        choose(index / 5 * 5 + n - 1)
        return true
      }
      if key == " " && !prediction {
        choose(index)
        return true
      }
      if prediction && event.keyCode == 48 {
        choose(index)
        return true
      }
    }
    if prediction { reset() }
    if !code.isEmpty {
      switch event.keyCode {
      case 53:
        cancel()
        return true
      case 36, 76:
        commitComposition(sender)
        return true
      case 51:
        code.removeLast()
        if code.isEmpty {
          cancel()
          input?.setMarkedText(
            "", selectionRange: NSRange(location: 0, length: 0), replacementRange: here)
        } else {
          update(Self.engine.processBackspace())
        }
        return true
      default: break
      }
      if key == "-" || key == "=" {
        move(index + (key == "-" ? -5 : 5))
        return true
      }
    }
    if let c = key.unicodeScalars.first, key.utf8.count == 1,
      (97...122).contains(c.value) || (key == "'" && !code.isEmpty && mode == .pinyin26)
    {
      if code.isEmpty {
        let schema = mode == .wubi86 ? "wubi86" : Self.prefs.pinyinCorrectionStrength.pinyinSchema
        guard Self.engine.selectSchema(schema) else { return false }
      }
      code += key
      update(Self.engine.processASCII(c.value))
      return true
    }
    if !code.isEmpty {
      if choices.isEmpty {
        commitComposition(sender)
      } else {
        choose(index)
        reset()
      }
    }
    if let p = [",": "，", ".": "。", "?": "？", "!": "！", ";": "；", ":": "："][key] {
      input?.insertText(p, replacementRange: here)
      return true
    }
    return false
  }
  // InputMethodKit calls each selector with a command dictionary. A menu item
  // and its representedObject are not guaranteed to survive the system menu.
  override func menu() -> NSMenu! {
    let menu = NSMenu()
    menu.autoenablesItems = false
    func add(_ title: String, _ action: Selector, _ checked: Bool = false) {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.isEnabled = true
      item.state = checked ? .on : .off
    }
    add("全拼", #selector(shuiPinyin(_:)), mode == .pinyin26)
    add("五笔 86", #selector(shuiWubi(_:)), mode == .wubi86)
    add("英文", #selector(shuiEnglish(_:)), mode == .english)
    menu.addItem(.separator())
    let candidates = Self.prefs.candidateMode
    add("中文候选 · 本地", #selector(shuiLocalCandidates(_:)), candidates == .local)
    add("中文候选 · 端侧 AI", #selector(shuiDeviceCandidates(_:)), candidates == .onDevice)
    add("中文候选 · 联网", #selector(shuiOnlineCandidates(_:)), candidates == .online)
    menu.addItem(.separator())
    let predictions = Self.prefs.predictionMode
    add("选词联想 · 本地", #selector(shuiLocalPrediction(_:)), predictions == .local)
    add("选词联想 · 端侧 AI", #selector(shuiDevicePrediction(_:)), predictions == .onDevice)
    add("选词联想 · 联网", #selector(shuiOnlinePrediction(_:)), predictions == .online)
    add("关闭选词联想", #selector(shuiDisablePrediction(_:)), predictions == .off)
    menu.addItem(.separator())
    add("本地纠错", #selector(shuiCorrection(_:)), Self.prefs.englishCorrectionStrength != .off)
    add("打开睡睡剪贴板", #selector(shuiClipboard(_:)))
    return menu
  }

  private func switchMode(_ newMode: InputMode) {
    let controller = Self.owner ?? self
    controller.cancel()
    controller.spelling = .init()
    mode = newMode
  }
  @objc private func shuiPinyin(_ sender: Any?) { switchMode(.pinyin26) }
  @objc private func shuiWubi(_ sender: Any?) { switchMode(.wubi86) }
  @objc private func shuiEnglish(_ sender: Any?) { switchMode(.english) }

  private func allowOnline(_ question: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = question
    alert.informativeText = "仅用于获取联网建议。剪贴板不会随请求发送。"
    alert.addButton(withTitle: "允许")
    alert.addButton(withTitle: "取消")
    alert.window.level = .floating
    NSApp.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
  }
  private func setCandidates(_ value: CandidateMode) {
    if value == .online && !allowOnline("允许向百度发送当前拼音？") { return }
    Self.prefs.candidateMode = value
    Self.owner?.cancel()
  }
  private func setPrediction(_ value: PredictionMode) {
    if value == .online && !allowOnline("允许向百度发送刚选中的中文词？") { return }
    Self.prefs.predictionMode = value
    if let controller = Self.owner, controller.prediction { controller.reset() }
  }
  @objc private func shuiLocalCandidates(_ sender: Any?) { setCandidates(.local) }
  @objc private func shuiDeviceCandidates(_ sender: Any?) { setCandidates(.onDevice) }
  @objc private func shuiOnlineCandidates(_ sender: Any?) { setCandidates(.online) }
  @objc private func shuiLocalPrediction(_ sender: Any?) { setPrediction(.local) }
  @objc private func shuiDevicePrediction(_ sender: Any?) { setPrediction(.onDevice) }
  @objc private func shuiOnlinePrediction(_ sender: Any?) { setPrediction(.online) }
  @objc private func shuiDisablePrediction(_ sender: Any?) { setPrediction(.off) }

  @objc private func shuiCorrection(_ sender: Any?) {
    let strength: CorrectionStrength =
      Self.prefs.englishCorrectionStrength == .off ? .standard : .off
    Self.prefs.englishCorrectionStrength = strength
    Self.prefs.pinyinCorrectionStrength = strength
    Self.owner?.spelling = .init()
  }
  @objc private func shuiClipboard(_ sender: Any?) {
    let app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Applications/ShuiShuiClipboard.app")
    let installed = NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: "com.shuishui.input.clipboard")
    guard let url = FileManager.default.fileExists(atPath: app.path) ? app : installed else {
      NSSound.beep()
      return
    }
    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
      if error != nil { NSSound.beep() }
    }
  }
}
