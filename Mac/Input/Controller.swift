import AppKit
import InputMethodKit
import ShuiShuiCloudSuggestions
import ShuiShuiLogic
import ShuiShuiRimeEngine

enum MacCandidateStyle: String, CaseIterable {
  case frostedSeamless
  case seamlessGrid
  case verticalSeamless
}

private extension RGBAColor {
  func nsColor(alpha overrideAlpha: CGFloat? = nil) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: overrideAlpha ?? a)
  }
}

@MainActor
private final class CandidateButton: NSButton {
  var isChosen = false { didSet { updateFill() } }
  var normalColor: CGColor = NSColor.clear.cgColor
  var hoverColor: CGColor = NSColor.clear.cgColor
  var chosenColor: CGColor = NSColor.controlAccentColor.cgColor
  private var hovered = false { didSet { updateFill() } }
  private var tracker: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracker { removeTrackingArea(tracker) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracker = area
  }

  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  func updateFill() {
    wantsLayer = true
    layer?.backgroundColor = isChosen ? chosenColor : (hovered ? hoverColor : normalColor)
  }
}

@MainActor
private final class PageControlView: NSView {
  var onStep: ((Int) -> Void)?
  var hasPrev = false
  var hasNext = false
  private let label = NSTextField(labelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    label.alignment = .right
    label.lineBreakMode = .byClipping
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func configure(
    page: Int, totalPages: Int?, hasPrev: Bool, hasNext: Bool, color: NSColor,
    rowHeight: CGFloat = 26, compact: Bool = false
  ) {
    self.hasPrev = hasPrev
    self.hasNext = hasNext
    let text: String
    if compact {
      text = hasNext ? "›" : "‹"
    } else {
      let left = hasPrev ? "‹ " : ""
      let right = hasNext ? " ›" : ""
      let mid = totalPages.map { "\(page)/\($0)" } ?? "\(page)"
      text = left + mid + right
    }
    label.usesSingleLineMode = true
    label.alignment = compact ? .center : .right
    label.attributedStringValue = NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: compact ? 13 : 11.5, weight: .medium),
        .foregroundColor: color,
      ])
    let fit = label.fittingSize
    let width = compact ? 28 : ceil(fit.width) + 6
    let height = ceil(fit.height)
    frame.size = NSSize(width: width, height: rowHeight)
    label.frame = NSRect(
      x: compact ? 0 : 3, y: floor((rowHeight - height) / 2),
      width: compact ? width : width - 6, height: height)
  }

  override func mouseDown(with event: NSEvent) {
    let x = convert(event.locationInWindow, from: nil).x
    if x < bounds.midX, hasPrev {
      onStep?(-1)
    } else if x >= bounds.midX, hasNext {
      onStep?(1)
    } else if hasPrev {
      onStep?(-1)
    } else if hasNext {
      onStep?(1)
    }
  }
}

@MainActor
final class CandidateWindow: NSPanel {
  private static let cornerRadius: CGFloat = 10
  private static let headerHeight: CGFloat = 26
  private static let rowHeight: CGFloat = 36
  private static let verticalRowHeight: CGFloat = 33

  private let surface = NSView()
  private let headerBar = NSView()
  private let preeditLabel = NSTextField(labelWithString: "")
  private let modeLabel = NSTextField(labelWithString: "")
  private let pageControl = PageControlView()
  private let pageTray = NSView()
  private let headerDivider = CALayer()
  private var cellDividers = [CALayer]()
  private var candidateButtons = [CandidateButton]()
  private var visualEffectView: NSVisualEffectView?
  private var glassHost: NSView?

  var select: ((Int) -> Void)?
  var pageStep: ((Int) -> Void)?

  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    hidesOnDeactivate = false
    canHide = false
    isOpaque = false
    backgroundColor = .clear
    level = .popUpMenu
    hasShadow = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

    surface.wantsLayer = true
    surface.layer?.cornerRadius = Self.cornerRadius
    surface.layer?.masksToBounds = true
    surface.autoresizingMask = [.width, .height]

    headerBar.wantsLayer = true
    pageTray.wantsLayer = true
    preeditLabel.usesSingleLineMode = true
    preeditLabel.maximumNumberOfLines = 1
    preeditLabel.lineBreakMode = .byTruncatingHead
    modeLabel.usesSingleLineMode = true
    modeLabel.maximumNumberOfLines = 1
    modeLabel.alignment = .right
    pageControl.onStep = { [weak self] delta in self?.pageStep?(delta) }
    headerBar.addSubview(preeditLabel)
    headerBar.addSubview(modeLabel)
    pageTray.addSubview(pageControl)
    surface.addSubview(headerBar)
    surface.addSubview(pageTray)
    surface.layer?.addSublayer(headerDivider)

    let blur = NSVisualEffectView()
    blur.material = .hudWindow
    blur.blendingMode = .behindWindow
    blur.state = .active
    blur.wantsLayer = true
    blur.layer?.cornerRadius = Self.cornerRadius
    blur.layer?.masksToBounds = true
    contentView = blur
    visualEffectView = blur

    if #available(macOS 26.0, *) {
      let glass = NSGlassEffectView()
      glass.style = .clear
      glass.cornerRadius = Self.cornerRadius
      glass.tintColor = nil
      glass.autoresizingMask = [.width, .height]
      glass.contentView = surface
      blur.addSubview(glass)
      glassHost = glass
    } else {
      blur.addSubview(surface)
    }
  }
  @objc private func pick(_ sender: NSButton) { select?(sender.tag) }
  // A zero-width caret is valid. Some clients return an empty or off-screen
  // rectangle while establishing marked text, so try a document range as well.
  private func anchor(_ client: IMKTextInput) -> (NSRect, NSRect) {
    let screens = NSScreen.screens
    func screen(for rect: NSRect) -> NSScreen? {
      guard rect.height > 0, rect.height < 512, rect.minX.isFinite, rect.midY.isFinite else {
        return nil
      }
      return screens.first { $0.frame.contains(NSPoint(x: rect.minX, y: rect.midY)) }
    }
    var caret = NSRect.zero
    _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
    if let screen = screen(for: caret) { return (caret, screen.visibleFrame) }
    let marked = client.markedRange()
    let location = marked.location == NSNotFound ? client.selectedRange().location : marked.location
    if location != NSNotFound, location >= 0 {
      caret = client.firstRect(
        forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
      if let screen = screen(for: caret) { return (caret, screen.visibleFrame) }
    }
    let cursor = NSEvent.mouseLocation
    let screen = screens.first { $0.frame.contains(cursor) } ?? NSScreen.main
    return (
      NSRect(origin: cursor, size: .zero),
      screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    )
  }

  static func placement(size: NSSize, caret: NSRect, bounds: NSRect) -> NSRect {
    let below = caret.minY - size.height - 5
    let y = below >= bounds.minY ? below : caret.maxY + 5
    let origin = NSPoint(
      x: max(bounds.minX, min(caret.minX, bounds.maxX - size.width)),
      y: max(bounds.minY, min(y, bounds.maxY - size.height)))
    return NSRect(origin: origin, size: size)
  }

  private func applyTheme(style: MacCandidateStyle, scale: CGFloat) -> KeyboardThemeTokens {
    let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let tokens = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: isDark)
    let hairline = 1.0 / max(1.0, scale)
    let radius: CGFloat = style == .seamlessGrid ? 8 : Self.cornerRadius
    let lineAlpha: CGFloat =
      style == .seamlessGrid ? (isDark ? 0.24 : 0.20) : (isDark ? 0.20 : 0.14)
    let lineColor = tokens.hairlineDivider.nsColor(alpha: lineAlpha).cgColor

    surface.layer?.cornerRadius = radius
    if let blur = visualEffectView {
      blur.material = style == .seamlessGrid ? .popover : .hudWindow
      blur.layer?.cornerRadius = radius
      blur.layer?.borderWidth = hairline
      blur.layer?.borderColor =
        (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10))
        .cgColor
    }
    if #available(macOS 26.0, *), let glass = glassHost as? NSGlassEffectView {
      glass.cornerRadius = radius
      glass.tintColor =
        style == .seamlessGrid
        ? tokens.keyBackground.nsColor(alpha: isDark ? 0.14 : 0.22)
        : nil
    }

    // Keep the candidate area transparent so the behind-window frosted/Liquid Glass shines through.
    surface.layer?.backgroundColor =
      style == .seamlessGrid
      ? tokens.keyBackground.nsColor(alpha: isDark ? 0.12 : 0.20).cgColor
      : NSColor.clear.cgColor
    let trayAlpha: CGFloat =
      style == .seamlessGrid ? (isDark ? 0.24 : 0.30) : (isDark ? 0.12 : 0.14)
    headerBar.layer?.backgroundColor = tokens.keyboardBackground.nsColor(alpha: trayAlpha).cgColor
    pageTray.layer?.backgroundColor = tokens.keyboardBackground.nsColor(alpha: trayAlpha).cgColor
    headerDivider.backgroundColor = lineColor
    return tokens
  }

  func show(
    _ items: [Candidate], start: Int, current: Int, client: IMKTextInput,
    preedit: String = "", modeText: String = "", hasMorePages: Bool = false,
    style: MacCandidateStyle = .frostedSeamless
  ) {
    guard items.indices.contains(start) else {
      orderOut(nil)
      return
    }
    let (caret, bounds) = anchor(client)
    let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    let hairline = 1.0 / max(1.0, scale)
    let tokens = applyTheme(style: style, scale: scale)
    let isDark = tokens.isDark

    candidateButtons.forEach { $0.removeFromSuperview() }
    candidateButtons.removeAll(keepingCapacity: true)
    cellDividers.forEach { $0.removeFromSuperlayer() }
    cellDividers.removeAll(keepingCapacity: true)

    let pageItems = Array(items.dropFirst(start).prefix(5))
    let primaryColor = tokens.primaryText.nsColor()
    let secondaryColor = tokens.secondaryText.nsColor()
    let accentFill = tokens.accentBackground.nsColor(alpha: isDark ? 0.88 : 0.90).cgColor
    let hoverFill = tokens.keyPressedBackground.nsColor().cgColor
    let accentText = tokens.accentText.nsColor()
    let lineAlpha: CGFloat =
      style == .seamlessGrid ? (isDark ? 0.22 : 0.20) : (isDark ? 0.16 : 0.13)
    let lineColor = tokens.hairlineDivider.nsColor(alpha: lineAlpha).cgColor

    let hasPrev = start > 0
    let hasNext = start + 5 < items.count || hasMorePages
    let showPaging = hasPrev || hasNext
    let currentPage = start / 5 + 1
    let totalPages = hasMorePages ? nil : max(currentPage, (items.count + 4) / 5)

    let preeditDisplay = preedit.isEmpty ? modeText : preedit
    let preeditAttr = NSAttributedString(
      string: preeditDisplay,
      attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: style == .seamlessGrid
          ? secondaryColor : primaryColor.withAlphaComponent(0.88),
      ])
    preeditLabel.attributedStringValue = preeditAttr
    preeditLabel.sizeToFit()
    let preeditW = ceil(max(preeditLabel.frame.width, preeditAttr.size().width + 8))
    let preeditH = ceil(max(preeditLabel.frame.height, preeditAttr.size().height + 2))

    if style == .seamlessGrid {
      // Plan A: Single-row seamless grid [preedit tray | 1..5 candidates | optional page cell]
      modeLabel.isHidden = true
      let maxLeft = max(220, floor(bounds.width * 0.40))
      let leftW: CGFloat = preeditDisplay.isEmpty ? 0 : min(maxLeft, preeditW + 20)
      pageTray.isHidden = !showPaging
      pageControl.isHidden = !showPaging
      if showPaging {
        pageControl.configure(
          page: currentPage, totalPages: totalPages, hasPrev: hasPrev, hasNext: hasNext,
          color: secondaryColor, rowHeight: Self.rowHeight, compact: true)
      }
      let rightW: CGFloat = showPaging ? pageControl.frame.width : 0
      let limit = max(60, floor((bounds.width - 16 - leftW - rightW) / 5))
      var widths = [CGFloat]()
      for (i, item) in pageItems.enumerated() {
        let button = makeCandidateButton(
          index: i, tag: i + start, text: item.text, chosen: i + start == current,
          primaryColor: primaryColor, secondaryColor: secondaryColor,
          accentText: accentText, accentFill: accentFill, hoverFill: hoverFill,
          alignment: .center)
        let natural = ceil(button.attributedTitle.size().width) + 20
        widths.append(min(limit, max(48, natural)))
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let totalWidth = min(bounds.width - 16, leftW + widths.reduce(0, +) + rightW)
      let size = NSSize(width: totalWidth, height: Self.rowHeight)

      setFrame(Self.placement(size: size, caret: caret, bounds: bounds), display: false)
      glassHost?.frame = NSRect(origin: .zero, size: size)
      surface.frame = NSRect(origin: .zero, size: size)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      headerBar.isHidden = leftW <= 0
      headerBar.frame = NSRect(x: 0, y: 0, width: leftW, height: Self.rowHeight)
      headerDivider.isHidden = leftW <= 0
      headerDivider.frame = NSRect(
        x: max(0, leftW - hairline), y: 0, width: hairline, height: Self.rowHeight)
      preeditLabel.frame = NSRect(
        x: 10, y: floor((Self.rowHeight - preeditH) / 2), width: max(0, leftW - 20), height: preeditH)

      var x = leftW
      for (i, button) in candidateButtons.enumerated() {
        let isLast = i == candidateButtons.count - 1
        let w = isLast ? max(widths[i], totalWidth - rightW - x) : floor(widths[i])
        button.frame = NSRect(x: x, y: 0, width: w, height: Self.rowHeight)
        if !isLast || showPaging {
          let divider = CALayer()
          divider.backgroundColor = lineColor
          divider.frame = NSRect(x: x + w - hairline, y: 0, width: hairline, height: Self.rowHeight)
          surface.layer?.addSublayer(divider)
          cellDividers.append(divider)
        }
        x += w
      }
      if showPaging {
        pageTray.frame = NSRect(x: totalWidth - rightW, y: 0, width: rightW, height: Self.rowHeight)
        pageControl.frame = NSRect(x: 0, y: 0, width: rightW, height: Self.rowHeight)
      }
      CATransaction.commit()
    } else if style == .verticalSeamless {
      // Plan C: Vertical seamless list with top preedit/page header
      headerBar.isHidden = false
      headerDivider.isHidden = false
      pageTray.isHidden = !showPaging
      pageTray.layer?.backgroundColor = NSColor.clear.cgColor

      let showMode = !modeText.isEmpty && modeText != preeditDisplay
      modeLabel.isHidden = !showMode
      if showMode {
        modeLabel.attributedStringValue = NSAttributedString(
          string: modeText,
          attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: secondaryColor,
          ])
      }
      let modeFit = showMode ? modeLabel.fittingSize : .zero

      pageControl.isHidden = !showPaging
      if showPaging {
        pageControl.configure(
          page: currentPage, totalPages: totalPages, hasPrev: hasPrev, hasNext: hasNext,
          color: secondaryColor, rowHeight: Self.headerHeight, compact: false)
      }

      var maxRowWidth: CGFloat = 196
      for (i, item) in pageItems.enumerated() {
        let button = makeCandidateButton(
          index: i, tag: i + start, text: item.text, chosen: i + start == current,
          primaryColor: primaryColor, secondaryColor: secondaryColor,
          accentText: accentText, accentFill: accentFill, hoverFill: hoverFill,
          alignment: .left)
        maxRowWidth = max(maxRowWidth, ceil(button.attributedTitle.size().width) + 28)
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let rightClusterWidth =
        (showMode ? ceil(modeFit.width) : 0)
        + (showMode && showPaging ? 8 : 0)
        + (showPaging ? pageControl.frame.width : 0)
      let headerMinWidth = preeditW + rightClusterWidth + 36
      let totalWidth = min(bounds.width - 16, min(480, max(maxRowWidth, headerMinWidth)))
      let rowsHeight = CGFloat(candidateButtons.count) * Self.verticalRowHeight
      let totalHeight = Self.headerHeight + rowsHeight
      let size = NSSize(width: totalWidth, height: totalHeight)

      setFrame(Self.placement(size: size, caret: caret, bounds: bounds), display: false)
      glassHost?.frame = NSRect(origin: .zero, size: size)
      surface.frame = NSRect(origin: .zero, size: size)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      headerBar.frame = NSRect(x: 0, y: rowsHeight, width: totalWidth, height: Self.headerHeight)
      headerDivider.frame = NSRect(x: 0, y: rowsHeight, width: totalWidth, height: hairline)

      var rightEdge = totalWidth - 10
      if showPaging {
        pageTray.frame = NSRect(
          x: rightEdge - pageControl.frame.width, y: rowsHeight,
          width: pageControl.frame.width, height: Self.headerHeight)
        pageControl.frame = NSRect(
          x: 0, y: 0, width: pageControl.frame.width, height: Self.headerHeight)
        rightEdge -= pageControl.frame.width + 6
      }
      if showMode {
        let mw = ceil(modeFit.width)
        let mh = ceil(modeFit.height)
        modeLabel.frame = NSRect(
          x: rightEdge - mw, y: floor((Self.headerHeight - mh) / 2), width: mw, height: mh)
        rightEdge -= mw + 8
      }
      preeditLabel.frame = NSRect(
        x: 8, y: floor((Self.headerHeight - preeditH) / 2),
        width: max(20, rightEdge - 8), height: preeditH)

      for (i, button) in candidateButtons.enumerated() {
        let y = rowsHeight - CGFloat(i + 1) * Self.verticalRowHeight
        button.frame = NSRect(x: 0, y: y, width: totalWidth, height: Self.verticalRowHeight)
        if i < candidateButtons.count - 1 {
          let divider = CALayer()
          divider.backgroundColor = lineColor
          divider.frame = NSRect(x: 0, y: y, width: totalWidth, height: hairline)
          surface.layer?.addSublayer(divider)
          cellDividers.append(divider)
        }
      }
      CATransaction.commit()
    } else {
      // Plan B (Default): Two-tier frosted / Liquid Glass seamless horizontal grid
      headerBar.isHidden = false
      headerDivider.isHidden = false
      pageTray.isHidden = !showPaging
      pageTray.layer?.backgroundColor = NSColor.clear.cgColor

      let limit = max(60, floor((bounds.width - 24) / 5))
      var widths = [CGFloat]()
      for (i, item) in pageItems.enumerated() {
        let button = makeCandidateButton(
          index: i, tag: i + start, text: item.text, chosen: i + start == current,
          primaryColor: primaryColor, secondaryColor: secondaryColor,
          accentText: accentText, accentFill: accentFill, hoverFill: hoverFill,
          alignment: .center)
        let natural = ceil(button.attributedTitle.size().width) + 20
        widths.append(min(limit, max(50, natural)))
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let showMode = !modeText.isEmpty && modeText != preeditDisplay
      modeLabel.isHidden = !showMode
      if showMode {
        modeLabel.attributedStringValue = NSAttributedString(
          string: modeText,
          attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: secondaryColor,
          ])
      }
      let modeFit = showMode ? modeLabel.fittingSize : .zero

      pageControl.isHidden = !showPaging
      if showPaging {
        pageControl.configure(
          page: currentPage, totalPages: totalPages, hasPrev: hasPrev, hasNext: hasNext,
          color: secondaryColor, rowHeight: Self.headerHeight, compact: false)
      }

      let rightClusterWidth =
        (showMode ? ceil(modeFit.width) : 0)
        + (showMode && showPaging ? 8 : 0)
        + (showPaging ? pageControl.frame.width : 0)
      let headerMinWidth = preeditW + rightClusterWidth + 36
      let rowSum = widths.reduce(0, +)
      let totalWidth = min(bounds.width - 16, max(rowSum, headerMinWidth))
      let totalHeight = Self.headerHeight + Self.rowHeight
      let size = NSSize(width: totalWidth, height: totalHeight)

      if totalWidth > rowSum, !widths.isEmpty {
        let extra = (totalWidth - rowSum) / CGFloat(widths.count)
        widths = widths.map { $0 + extra }
      }

      setFrame(Self.placement(size: size, caret: caret, bounds: bounds), display: false)
      glassHost?.frame = NSRect(origin: .zero, size: size)
      surface.frame = NSRect(origin: .zero, size: size)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      headerBar.frame = NSRect(
        x: 0, y: Self.rowHeight, width: totalWidth, height: Self.headerHeight)
      headerDivider.frame = NSRect(x: 0, y: Self.rowHeight, width: totalWidth, height: hairline)

      var rightEdge = totalWidth - 10
      if showPaging {
        pageTray.frame = NSRect(
          x: rightEdge - pageControl.frame.width, y: Self.rowHeight,
          width: pageControl.frame.width, height: Self.headerHeight)
        pageControl.frame = NSRect(
          x: 0, y: 0, width: pageControl.frame.width, height: Self.headerHeight)
        rightEdge -= pageControl.frame.width + 6
      }
      if showMode {
        let mw = ceil(modeFit.width)
        let mh = ceil(modeFit.height)
        modeLabel.frame = NSRect(
          x: rightEdge - mw, y: floor((Self.headerHeight - mh) / 2), width: mw, height: mh)
        rightEdge -= mw + 8
      }
      preeditLabel.frame = NSRect(
        x: 8, y: floor((Self.headerHeight - preeditH) / 2),
        width: max(20, rightEdge - 8), height: preeditH)

      var x: CGFloat = 0
      for (i, button) in candidateButtons.enumerated() {
        let w = (i == candidateButtons.count - 1) ? max(widths[i], totalWidth - x) : floor(widths[i])
        button.frame = NSRect(x: x, y: 0, width: w, height: Self.rowHeight)
        if i < candidateButtons.count - 1 {
          let divider = CALayer()
          divider.backgroundColor = lineColor
          divider.frame = NSRect(x: x + w - hairline, y: 0, width: hairline, height: Self.rowHeight)
          surface.layer?.addSublayer(divider)
          cellDividers.append(divider)
        }
        x += w
      }
      CATransaction.commit()
    }

    contentView?.layoutSubtreeIfNeeded()
    contentView?.needsDisplay = true
    orderFrontRegardless()
  }

  private func makeCandidateButton(
    index: Int, tag: Int, text: String, chosen: Bool,
    primaryColor: NSColor, secondaryColor: NSColor, accentText: NSColor,
    accentFill: CGColor, hoverFill: CGColor, alignment: NSTextAlignment
  ) -> CandidateButton {
    let button = CandidateButton(title: "", target: self, action: #selector(pick))
    button.isBordered = false
    button.tag = tag
    button.alignment = alignment
    button.chosenColor = accentFill
    button.hoverColor = hoverFill
    button.normalColor = NSColor.clear.cgColor
    button.isChosen = chosen

    let title = NSMutableAttributedString()
    if alignment == .left {
      title.append(NSAttributedString(string: "  "))
    }
    title.append(
      NSAttributedString(
        string: "\(index + 1) ",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
          .foregroundColor: chosen
            ? accentText.withAlphaComponent(0.84) : secondaryColor.withAlphaComponent(0.85),
        ]))
    title.append(
      NSAttributedString(
        string: String(text.prefix(12)),
        attributes: [
          .font: NSFont.systemFont(ofSize: alignment == .left ? 14.5 : 15.5, weight: .medium),
          .foregroundColor: chosen ? accentText : primaryColor,
        ]))
    button.attributedTitle = title
    button.toolTip = text
    return button
  }
}

@objc(ShuiInputController)
@MainActor class ShuiInputController: IMKInputController {
  private static let prefs = PreferencesStore.macInputMethod()
  private static let engine = RimeEngineAdapter(preferences: prefs)
  private static let model = DeviceLanguageModel()
  private static weak var owner: ShuiInputController?
  private let panel = CandidateWindow()
  private let online = CloudSuggestionSession()
  var input: IMKTextInput? { client() }
  private var spelling = EnglishCorrectionSession()
  private let document = UUID()
  private var code = "", preedit = "", context = ""
  private var choices = [Candidate]()
  private var index = 0, generation = 0
  private var prediction = false
  private var canPage = false
  private var mode: InputMode {
    get { InputMode(rawValue: UserDefaults.standard.string(forKey: "macMode") ?? "") ?? .pinyin26 }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "macMode") }
  }
  private var wubiAutoCommit: Bool {
    get { UserDefaults.standard.object(forKey: "macWubiFourCodeAutoCommit") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "macWubiFourCodeAutoCommit") }
  }
  private var fullWidth: Bool {
    get { UserDefaults.standard.bool(forKey: "macFullWidth") }
    set { UserDefaults.standard.set(newValue, forKey: "macFullWidth") }
  }
  private var smartPunctuation: Bool {
    get { UserDefaults.standard.object(forKey: "macSmartPunctuation") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "macSmartPunctuation") }
  }
  private var candidateStyle: MacCandidateStyle {
    get {
      MacCandidateStyle(rawValue: UserDefaults.standard.string(forKey: "macCandidateStyle") ?? "")
        ?? .frostedSeamless
    }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "macCandidateStyle") }
  }
  // For clients that don't expose text, retain only the class of the last literal key.
  private var lastWasAlphanumeric = false
  private let here = NSRange(location: NSNotFound, length: 0)

  override func recognizedEvents(_ sender: Any!) -> Int {
    Int(NSEvent.EventTypeMask.keyDown.rawValue)
  }
  override func activateServer(_ sender: Any!) {
    super.activateServer(sender)
    // IMK can reactivate the current client after hiding palettes without
    // ending its composition. Only a different owner needs to be cancelled.
    if Self.owner === self {
      draw()
      return
    }
    Self.owner?.cancel()
    Self.owner = self
    context = ""
    lastWasAlphanumeric = false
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
    if !code.isEmpty {
      lastWasAlphanumeric = Typography.endsInLatinOrDigit(code)
      input?.insertText(fullWidth ? Typography.wide(code) : code, replacementRange: here)
    }
    reset()
  }
  private func reset() {
    generation += 1
    online.reset()
    if Self.owner === self { Self.engine.clearComposition() }
    code = ""
    preedit = ""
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
    panel.pageStep = { [weak self] delta in
      guard let self else { return }
      self.move(self.index + delta * 5)
    }
    let displayCode = prediction ? "" : (preedit.isEmpty ? code : preedit)
    let modeText = prediction ? "联想" : (mode == .wubi86 ? "五笔" : "全拼")
    panel.show(
      choices, start: index / 5 * 5, current: index, client: client,
      preedit: displayCode, modeText: modeText, hasMorePages: canPage,
      style: candidateStyle)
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
    lastWasAlphanumeric = Typography.endsInLatinOrDigit(word)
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
      // On the fifth key Rime can commit the previous word and start another.
      if mode == .wubi86 { code = raw.preedit }
    }
    let state =
      mode == .pinyin26
      ? raw.correctingPinyin(strength: Self.prefs.pinyinCorrectionStrength, touches: []) : raw
    let marked = state.preedit.isEmpty ? code : state.preedit
    preedit = marked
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

  private func afterLetterOrDigit() -> Bool {
    guard let client = input else { return lastWasAlphanumeric }
    let location = client.selectedRange().location
    guard location != NSNotFound else { return lastWasAlphanumeric }
    guard location > 0 else { return false }
    let range = NSRange(location: location - 1, length: 1)
    guard let previous = client.attributedSubstring(from: range)?.string, !previous.isEmpty
    else { return lastWasAlphanumeric }
    return Typography.endsInLatinOrDigit(previous)
  }

  private func insertWideKey(_ key: String) -> Bool {
    guard let client = input, key.utf8.count == 1, let byte = key.utf8.first,
      (32...126).contains(byte)
    else { return false }
    client.insertText(Typography.wide(key), replacementRange: here)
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
      lastWasAlphanumeric = false
      spelling = .init()
      if prediction { reset() } else if !code.isEmpty { commitComposition(sender) }
      return false
    }
    if mode == .english {
      lastWasAlphanumeric = Typography.endsInLatinOrDigit(key)
      if fullWidth { return insertWideKey(key) }
      return english(event, key)
    }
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
      if mode == .wubi86, code.utf8.count == 4, !wubiAutoCommit,
        let pending = Self.engine.holdWubiCode(code)
      {
        update(pending)
      } else {
        update(Self.engine.processASCII(c.value))
      }
      return true
    }
    let committing = !code.isEmpty
    if committing {
      if choices.isEmpty {
        commitComposition(sender)
      } else {
        choose(index)
        reset()
      }
    }
    if let mark = Typography.chineseMarks[key] {
      // During the same keystroke a client can still expose the old marked pinyin.
      let useEnglish =
        !fullWidth && smartPunctuation
        && (committing ? lastWasAlphanumeric : afterLetterOrDigit())
      lastWasAlphanumeric = false
      input?.insertText(useEnglish ? key : mark, replacementRange: here)
      return true
    }
    lastWasAlphanumeric = Typography.endsInLatinOrDigit(key)
    return fullWidth && insertWideKey(key)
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
    add("五笔四码自动上屏", #selector(shuiWubiAutoCommit(_:)), wubiAutoCommit)
    menu.addItem(.separator())
    add("半角", #selector(shuiHalfWidth(_:)), !fullWidth)
    add("全角", #selector(shuiFullWidth(_:)), fullWidth)
    add("字母或数字后用英文标点", #selector(shuiSmartPunctuation(_:)), smartPunctuation)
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
    add("外观 · 无界浮光", #selector(shuiStyleFrosted(_:)), candidateStyle == .frostedSeamless)
    add("外观 · 无界栅格", #selector(shuiStyleSeamless(_:)), candidateStyle == .seamlessGrid)
    add("外观 · 无界纵列", #selector(shuiStyleVertical(_:)), candidateStyle == .verticalSeamless)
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

  @objc private func shuiWubiAutoCommit(_ sender: Any?) { wubiAutoCommit.toggle() }

  private func setWidth(_ wide: Bool) {
    fullWidth = wide
    Self.owner?.spelling = .init()
  }
  @objc private func shuiHalfWidth(_ sender: Any?) { setWidth(false) }
  @objc private func shuiFullWidth(_ sender: Any?) { setWidth(true) }
  @objc private func shuiSmartPunctuation(_ sender: Any?) { smartPunctuation.toggle() }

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

  private func setCandidateStyle(_ style: MacCandidateStyle) {
    candidateStyle = style
    Self.owner?.draw()
  }
  @objc private func shuiStyleFrosted(_ sender: Any?) { setCandidateStyle(.frostedSeamless) }
  @objc private func shuiStyleSeamless(_ sender: Any?) { setCandidateStyle(.seamlessGrid) }
  @objc private func shuiStyleVertical(_ sender: Any?) { setCandidateStyle(.verticalSeamless) }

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
