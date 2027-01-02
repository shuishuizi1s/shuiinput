import AppKit
import InputMethodKit
import ShuiShuiCloudSuggestions
import ShuiShuiLogic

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
  var pillCornerRadius: CGFloat = 0 { didSet { updateFill() } }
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
    layer?.cornerRadius = pillCornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = pillCornerRadius > 0
    layer?.backgroundColor = isChosen ? NSColor.clear.cgColor : (hovered ? hoverColor : normalColor)
  }
}

@MainActor
private final class SelectionHighlightView: NSView {
  private static let expoOut = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

  private let pillLayer = CALayer()
  private let clipLayer = CALayer()
  private let sheenLayer = CAGradientLayer()
  private let rimLayer = CALayer()
  private var hasPlacedPill = false

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = false

    pillLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    pillLayer.masksToBounds = false
    pillLayer.shadowOffset = CGSize(width: 0, height: -1)
    pillLayer.shadowRadius = 4
    pillLayer.shadowOpacity = 0

    clipLayer.masksToBounds = true
    clipLayer.cornerCurve = .continuous

    sheenLayer.colors = [
      NSColor.white.withAlphaComponent(0.0).cgColor,
      NSColor.white.withAlphaComponent(0.42).cgColor,
      NSColor.white.withAlphaComponent(0.0).cgColor,
    ]
    sheenLayer.locations = [0.18, 0.5, 0.82]
    sheenLayer.startPoint = CGPoint(x: 0.0, y: 0.25)
    sheenLayer.endPoint = CGPoint(x: 1.0, y: 0.75)
    sheenLayer.opacity = 0

    rimLayer.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor

    clipLayer.addSublayer(sheenLayer)
    clipLayer.addSublayer(rimLayer)
    pillLayer.addSublayer(clipLayer)
    layer?.addSublayer(pillLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func reset() {
    pillLayer.removeAllAnimations()
    clipLayer.removeAllAnimations()
    sheenLayer.removeAllAnimations()
    hasPlacedPill = false
  }

  func update(
    to targetRect: NSRect, fillColor: CGColor, cornerRadius: CGFloat,
    capsule: Bool, animated: Bool, duration: CFTimeInterval,
    withMagneticSheen: Bool, direction: CGFloat
  ) {
    let targetPos = CGPoint(x: targetRect.midX, y: targetRect.midY)
    let targetBounds = CGRect(origin: .zero, size: targetRect.size)

    let fromPos: CGPoint
    let fromBounds: CGRect
    if hasPlacedPill, let pres = pillLayer.presentation() {
      fromPos = pres.position
      fromBounds = pres.bounds
    } else {
      fromPos = pillLayer.position
      fromBounds = pillLayer.bounds
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pillLayer.backgroundColor = fillColor
    pillLayer.cornerRadius = cornerRadius
    pillLayer.cornerCurve = .continuous
    pillLayer.shadowColor = fillColor
    pillLayer.shadowOpacity = capsule ? 0.26 : 0.0
    pillLayer.shadowRadius = capsule ? 4.5 : 0.0
    pillLayer.position = targetPos
    pillLayer.bounds = targetBounds

    clipLayer.cornerRadius = cornerRadius
    clipLayer.frame = targetBounds
    rimLayer.frame = CGRect(x: 0, y: max(0, targetBounds.height - 0.5), width: targetBounds.width, height: 0.5)
    rimLayer.isHidden = !capsule
    sheenLayer.frame = targetBounds.insetBy(dx: -4, dy: -2)
    CATransaction.commit()

    let shouldAnimate =
      animated && hasPlacedPill
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && (hypot(targetPos.x - fromPos.x, targetPos.y - fromPos.y) > 0.5
        || abs(targetBounds.width - fromBounds.width) > 0.5
        || abs(targetBounds.height - fromBounds.height) > 0.5)

    hasPlacedPill = true
    guard shouldAnimate else {
      pillLayer.removeAllAnimations()
      clipLayer.removeAllAnimations()
      sheenLayer.removeAllAnimations()
      return
    }

    let posAnim = CABasicAnimation(keyPath: "position")
    posAnim.fromValue = NSValue(point: fromPos)
    posAnim.toValue = NSValue(point: targetPos)

    let boundsAnim = CABasicAnimation(keyPath: "bounds")
    boundsAnim.fromValue = NSValue(rect: fromBounds)
    boundsAnim.toValue = NSValue(rect: targetBounds)

    let moveGroup = CAAnimationGroup()
    moveGroup.animations = [posAnim, boundsAnim]
    moveGroup.duration = duration
    moveGroup.timingFunction = Self.expoOut
    pillLayer.add(moveGroup, forKey: "selectionGlide")

    let clipBoundsAnim = CABasicAnimation(keyPath: "bounds")
    clipBoundsAnim.fromValue = NSValue(rect: fromBounds)
    clipBoundsAnim.toValue = NSValue(rect: targetBounds)
    let clipPosAnim = CABasicAnimation(keyPath: "position")
    clipPosAnim.fromValue = NSValue(point: CGPoint(x: fromBounds.midX, y: fromBounds.midY))
    clipPosAnim.toValue = NSValue(point: CGPoint(x: targetBounds.midX, y: targetBounds.midY))
    let clipGroup = CAAnimationGroup()
    clipGroup.animations = [clipBoundsAnim, clipPosAnim]
    clipGroup.duration = duration
    clipGroup.timingFunction = Self.expoOut
    clipLayer.add(clipGroup, forKey: "clipGlide")

    guard withMagneticSheen else {
      sheenLayer.removeAllAnimations()
      return
    }

    let travel = max(targetBounds.width, fromBounds.width) * 0.65
    let fromX = targetBounds.midX - direction * travel
    let toX = targetBounds.midX + direction * travel

    let sheenMove = CABasicAnimation(keyPath: "position.x")
    sheenMove.fromValue = fromX
    sheenMove.toValue = toX

    let sheenOpacity = CAKeyframeAnimation(keyPath: "opacity")
    sheenOpacity.values = [0.0, 0.92, 0.0]
    sheenOpacity.keyTimes = [0.0, 0.35, 1.0]

    let sheenGroup = CAAnimationGroup()
    sheenGroup.animations = [sheenMove, sheenOpacity]
    sheenGroup.duration = duration + 0.025
    sheenGroup.timingFunction = Self.expoOut
    sheenLayer.add(sheenGroup, forKey: "magneticSheen")

    let baseOpacity: Float = capsule ? 0.26 : 0.0
    let peakOpacity: Float = capsule ? 0.66 : 0.45
    let glowOpacity = CAKeyframeAnimation(keyPath: "shadowOpacity")
    glowOpacity.values = [baseOpacity, peakOpacity, baseOpacity]
    glowOpacity.keyTimes = [0.0, 0.32, 1.0]
    glowOpacity.duration = duration + 0.015
    glowOpacity.timingFunction = Self.expoOut

    let baseRadius: CGFloat = capsule ? 4.5 : 0.0
    let glowRadius = CAKeyframeAnimation(keyPath: "shadowRadius")
    glowRadius.values = [baseRadius, 12.0, baseRadius]
    glowRadius.keyTimes = [0.0, 0.32, 1.0]
    glowRadius.duration = duration + 0.015
    glowRadius.timingFunction = Self.expoOut

    pillLayer.add(glowOpacity, forKey: "magneticGlowOpacity")
    pillLayer.add(glowRadius, forKey: "magneticGlowRadius")
  }
}

@MainActor
private final class PageControlView: NSView {
  var onStep: ((Int) -> Void)?
  var hasPrev = false
  var hasNext = false
  private var hoverColor: CGColor = NSColor.clear.cgColor
  private var pillCornerRadius: CGFloat = 0
  private var hovered = false { didSet { updateBackground() } }
  private var tracker: NSTrackingArea?
  private let label = NSTextField(labelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    label.alignment = .right
    label.lineBreakMode = .byClipping
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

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

  private func updateBackground() {
    layer?.cornerRadius = pillCornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = pillCornerRadius > 0
    layer?.backgroundColor = hovered ? hoverColor : NSColor.clear.cgColor
  }

  func configure(
    page: Int, totalPages: Int?, hasPrev: Bool, hasNext: Bool, color: NSColor,
    rowHeight: CGFloat = 26, compact: Bool = false, capsule: Bool = false,
    hoverColor: CGColor = NSColor.clear.cgColor
  ) {
    self.hasPrev = hasPrev
    self.hasNext = hasNext
    self.hoverColor = hoverColor
    self.pillCornerRadius = capsule ? 8 : 0
    self.hovered = false
    updateBackground()
    let text: String
    if capsule {
      if hasPrev && hasNext {
        text = "‹ ›"
      } else {
        text = hasNext ? "›" : "‹"
      }
    } else if compact {
      text = hasNext ? "›" : "‹"
    } else {
      let left = hasPrev ? "‹ " : ""
      let right = hasNext ? " ›" : ""
      let mid = totalPages.map { "\(page)/\($0)" } ?? "\(page)"
      text = left + mid + right
    }
    label.usesSingleLineMode = true
    label.alignment = (compact || capsule) ? .center : .right
    label.attributedStringValue = NSAttributedString(
      string: text,
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(
          ofSize: capsule ? 14 : (compact ? 13 : 11.5), weight: .medium),
        .foregroundColor: color,
      ])
    let fit = label.fittingSize
    let width: CGFloat
    if capsule {
      width = max(hasPrev && hasNext ? 34 : 24, ceil(fit.width) + 8)
    } else if compact {
      width = max(28, ceil(fit.width) + 6)
    } else {
      width = ceil(fit.width) + 6
    }
    let height = ceil(fit.height)
    frame.size = NSSize(width: width, height: rowHeight)
    label.frame = NSRect(
      x: (compact || capsule) ? 0 : 3, y: floor((rowHeight - height) / 2),
      width: (compact || capsule) ? width : width - 6, height: height)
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
  private static let capsuleCornerRadius: CGFloat = 12
  private static let capsulePillRadius: CGFloat = 8
  private static let capsulePadding: CGFloat = 4
  private static let capsulePillHeight: CGFloat = 30
  private static let capsulePillGap: CGFloat = 2
  private static let headerHeight: CGFloat = 26
  private static let rowHeight: CGFloat = 36
  private static let verticalRowHeight: CGFloat = 33

  private static let expoOutTiming = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
  private static let resizeSpringStiffness: CGFloat = 460
  private static let resizeSpringDamping: CGFloat = 31
  private static let resizeSpringMass: CGFloat = 0.9
  private static let resizeOvershootHeadroom: CGFloat = 8

  private let rootContainer = NSView()
  private let surface = NSView()
  private let selectionHighlight = SelectionHighlightView()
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

  // Animation continuity state
  private var lastPresentedStyle: MacCandidateStyle?
  private var lastPageStart: Int?
  private var lastSelectedIndex: Int?
  private var lastPrimaryText: String?
  private var lastTargetFrame: NSRect = .zero
  private var animatedShellSize: NSSize = .zero
  private var resizeVelocity: CGPoint = .zero
  private var resizeTargetFrame: NSRect = .zero
  private var resizeHostFrame: NSRect = .zero
  private var resizeLastTick: CFTimeInterval = 0
  private var resizeTimer: Timer?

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

    rootContainer.wantsLayer = true
    rootContainer.layer?.backgroundColor = NSColor.clear.cgColor
    rootContainer.layer?.masksToBounds = false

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
    surface.addSubview(selectionHighlight)
    surface.addSubview(headerBar)
    surface.addSubview(pageTray)
    surface.layer?.addSublayer(headerDivider)

    let darkAppearance = NSAppearance(named: .darkAqua)
    appearance = darkAppearance

    let blur = NSVisualEffectView()
    blur.appearance = darkAppearance
    blur.material = .hudWindow
    blur.blendingMode = .behindWindow
    blur.state = .active
    blur.wantsLayer = true
    blur.layer?.cornerRadius = Self.cornerRadius
    blur.layer?.masksToBounds = true
    rootContainer.addSubview(blur)
    contentView = rootContainer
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

  override func orderOut(_ sender: Any?) {
    stopResizeAnimation()
    selectionHighlight.reset()
    lastPresentedStyle = nil
    lastPageStart = nil
    lastSelectedIndex = nil
    lastPrimaryText = nil
    lastTargetFrame = .zero
    animatedShellSize = .zero
    super.orderOut(sender)
  }

  private func stopResizeAnimation() {
    resizeTimer?.invalidate()
    resizeTimer = nil
    resizeVelocity = .zero
  }

  private func applyShellSize(_ shellSize: NSSize, hostSize: NSSize) {
    let clampedW = max(1, min(shellSize.width, hostSize.width))
    let clampedH = max(1, min(shellSize.height, hostSize.height))
    let originY = max(0, hostSize.height - clampedH)
    let shellRect = NSRect(x: 0, y: originY, width: clampedW, height: clampedH)
    visualEffectView?.frame = shellRect
    glassHost?.frame = NSRect(origin: .zero, size: shellRect.size)
  }

  private func updateWindowFrame(
    targetFrame: NSRect, bounds: NSRect, animateResize: Bool
  ) {
    let targetSize = targetFrame.size
    let canAnimate =
      animateResize
      && animatedShellSize.width > 0 && animatedShellSize.height > 0
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && abs(targetFrame.minX - lastTargetFrame.minX) <= 24
      && abs(targetFrame.maxY - lastTargetFrame.maxY) <= 24
      && (abs(targetSize.width - animatedShellSize.width) > 0.5
        || abs(targetSize.height - animatedShellSize.height) > 0.5)

    lastTargetFrame = targetFrame
    resizeTargetFrame = targetFrame

    guard canAnimate else {
      stopResizeAnimation()
      animatedShellSize = targetSize
      resizeHostFrame = targetFrame
      setFrame(targetFrame, display: false)
      rootContainer.frame = NSRect(origin: .zero, size: targetSize)
      applyShellSize(targetSize, hostSize: targetSize)
      surface.frame = NSRect(origin: .zero, size: targetSize)
      selectionHighlight.frame = NSRect(origin: .zero, size: targetSize)
      return
    }

    // Reserve enough window width/height for current + target + spring overshoot, clamped to screen.
    let desiredW = max(animatedShellSize.width, targetSize.width) + Self.resizeOvershootHeadroom
    let desiredH = max(animatedShellSize.height, targetSize.height) + Self.resizeOvershootHeadroom
    let hostW = min(bounds.maxX - targetFrame.minX, desiredW)
    let hostH = min(targetFrame.maxY - bounds.minY, desiredH)
    let finalHostW = max(targetSize.width, hostW)
    let finalHostH = max(targetSize.height, hostH)
    let hostOriginX = min(targetFrame.minX, bounds.maxX - finalHostW)
    let hostOriginY = max(bounds.minY, targetFrame.maxY - finalHostH)
    let hostFrame = NSRect(x: hostOriginX, y: hostOriginY, width: finalHostW, height: finalHostH)

    resizeHostFrame = hostFrame
    setFrame(hostFrame, display: false)
    rootContainer.frame = NSRect(origin: .zero, size: hostFrame.size)
    applyShellSize(animatedShellSize, hostSize: hostFrame.size)
    surface.frame = NSRect(origin: .zero, size: targetSize)
    selectionHighlight.frame = NSRect(origin: .zero, size: targetSize)

    resizeLastTick = CACurrentMediaTime()
    if resizeTimer == nil {
      let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.stepResizeSpring()
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      resizeTimer = timer
    }
  }

  private func stepResizeSpring() {
    guard isVisible else {
      stopResizeAnimation()
      return
    }
    let now = CACurrentMediaTime()
    let dt = CGFloat(min(1.0 / 30.0, max(1.0 / 240.0, now - resizeLastTick)))
    resizeLastTick = now

    let targetW = resizeTargetFrame.width
    let targetH = resizeTargetFrame.height
    let k = Self.resizeSpringStiffness
    let c = Self.resizeSpringDamping
    let m = Self.resizeSpringMass

    let fw = -k * (animatedShellSize.width - targetW) - c * resizeVelocity.x
    resizeVelocity.x += (fw / m) * dt
    animatedShellSize.width += resizeVelocity.x * dt

    let fh = -k * (animatedShellSize.height - targetH) - c * resizeVelocity.y
    resizeVelocity.y += (fh / m) * dt
    animatedShellSize.height += resizeVelocity.y * dt

    let settled =
      abs(animatedShellSize.width - targetW) < 0.25
      && abs(animatedShellSize.height - targetH) < 0.25
      && abs(resizeVelocity.x) < 1.0
      && abs(resizeVelocity.y) < 1.0

    if settled {
      stopResizeAnimation()
      animatedShellSize = resizeTargetFrame.size
      resizeHostFrame = resizeTargetFrame
      setFrame(resizeTargetFrame, display: false)
      rootContainer.frame = NSRect(origin: .zero, size: resizeTargetFrame.size)
      applyShellSize(resizeTargetFrame.size, hostSize: resizeTargetFrame.size)
      invalidateShadow()
    } else {
      applyShellSize(animatedShellSize, hostSize: resizeHostFrame.size)
      invalidateShadow()
    }
  }

  private static func centeredScaleTransform(_ scale: CGFloat, size: CGSize) -> CATransform3D {
    let cx = size.width * 0.5
    let cy = size.height * 0.5
    var t = CATransform3DIdentity
    t = CATransform3DTranslate(t, cx, cy, 0)
    t = CATransform3DScale(t, scale, scale, 1)
    t = CATransform3DTranslate(t, -cx, -cy, 0)
    return t
  }

  private func animateSelectedWordSettle(_ button: CandidateButton) {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = button.layer else {
      return
    }
    let size = button.bounds.size
    let anim = CAKeyframeAnimation(keyPath: "transform")
    anim.values = [
      NSValue(caTransform3D: Self.centeredScaleTransform(0.965, size: size)),
      NSValue(caTransform3D: Self.centeredScaleTransform(1.015, size: size)),
      NSValue(caTransform3D: CATransform3DIdentity),
    ]
    anim.keyTimes = [0.0, 0.62, 1.0]
    anim.duration = 0.15
    anim.timingFunction = Self.expoOutTiming
    layer.add(anim, forKey: "selectedWordSettle")
  }

  private func animatePrimaryWordFade(_ button: CandidateButton) {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = button.layer else {
      return
    }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0.28
    fade.toValue = 1.0
    fade.duration = 0.095
    fade.timingFunction = Self.expoOutTiming
    layer.add(fade, forKey: "primaryWordFade")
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

  private func applyTheme(style: MacCandidateStyle, scale: CGFloat) -> (KeyboardThemeTokens, Bool) {
    let isDark: Bool
    if style == .floatingCapsule {
      appearance = nil
      visualEffectView?.appearance = nil
      isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    } else {
      let darkAppearance = NSAppearance(named: .darkAqua)
      appearance = darkAppearance
      visualEffectView?.appearance = darkAppearance
      isDark = true
    }

    let tokens = KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: isDark)
    let hairline = 1.0 / max(1.0, scale)
    let radius: CGFloat
    switch style {
    case .floatingCapsule: radius = Self.capsuleCornerRadius
    case .seamlessGrid: radius = 8
    case .frostedSeamless, .verticalSeamless: radius = Self.cornerRadius
    }

    surface.layer?.cornerRadius = radius
    surface.layer?.cornerCurve = .continuous
    if let blur = visualEffectView {
      blur.material = style == .floatingCapsule ? .popover : .hudWindow
      blur.layer?.cornerRadius = radius
      blur.layer?.cornerCurve = .continuous
      blur.layer?.borderWidth = hairline
      if style == .floatingCapsule {
        blur.layer?.borderColor =
          (isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.12)
          ).cgColor
      } else {
        blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
      }
    }
    if #available(macOS 26.0, *), let glass = glassHost as? NSGlassEffectView {
      glass.cornerRadius = radius
      glass.tintColor = nil
    }

    if style == .floatingCapsule {
      surface.layer?.backgroundColor =
        (isDark
          ? NSColor(srgbRed: 0.14, green: 0.14, blue: 0.155, alpha: 0.64)
          : NSColor(srgbRed: 0.965, green: 0.965, blue: 0.973, alpha: 0.72)
        ).cgColor
      headerBar.layer?.backgroundColor = NSColor.clear.cgColor
      pageTray.layer?.backgroundColor = NSColor.clear.cgColor
      headerDivider.backgroundColor = NSColor.clear.cgColor
    } else {
      let lineColor = NSColor.white.withAlphaComponent(style == .seamlessGrid ? 0.16 : 0.13).cgColor
      // Pure #000000 black translucent tint over behind-window frosted blur.
      surface.layer?.backgroundColor =
        NSColor.black.withAlphaComponent(style == .seamlessGrid ? 0.80 : 0.72).cgColor
      let trayBg = NSColor.black.withAlphaComponent(style == .seamlessGrid ? 0.34 : 0.26).cgColor
      headerBar.layer?.backgroundColor = trayBg
      pageTray.layer?.backgroundColor = trayBg
      headerDivider.backgroundColor = lineColor
    }
    return (tokens, isDark)
  }

  func show(
    _ items: [Candidate], start: Int, current: Int, client: IMKTextInput,
    preedit: String = "", modeText: String = "", hasMorePages: Bool = false,
    style: MacCandidateStyle = .floatingCapsule, showWubiCodes: Bool = false
  ) {
    guard items.indices.contains(start) else {
      orderOut(nil)
      return
    }
    let (caret, bounds) = anchor(client)
    let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    let hairline = 1.0 / max(1.0, scale)
    let (tokens, isDark) = applyTheme(style: style, scale: scale)
    let isContinuousSameStyle = isVisible && lastPresentedStyle == style
    if !isContinuousSameStyle {
      selectionHighlight.reset()
    }

    candidateButtons.forEach { $0.removeFromSuperview() }
    candidateButtons.removeAll(keepingCapacity: true)
    cellDividers.forEach { $0.removeFromSuperlayer() }
    cellDividers.removeAll(keepingCapacity: true)

    let pageItems = Array(items.dropFirst(start).prefix(5))
    let primaryColor: NSColor
    let secondaryColor: NSColor
    let accentFill: CGColor
    let hoverFill: CGColor
    let accentText: NSColor
    if style == .floatingCapsule {
      primaryColor =
        isDark
        ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
      secondaryColor =
        isDark
        ? NSColor(srgbRed: 0.922, green: 0.922, blue: 0.961, alpha: 0.54)
        : NSColor(srgbRed: 0.235, green: 0.235, blue: 0.263, alpha: 0.56)
      accentFill =
        (isDark
          ? NSColor(srgbRed: 0.04, green: 0.518, blue: 1.0, alpha: 1.0)
          : NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)
        ).cgColor
      hoverFill =
        (isDark
          ? NSColor.white.withAlphaComponent(0.12)
          : NSColor.black.withAlphaComponent(0.075)
        ).cgColor
      accentText = NSColor.white
    } else {
      primaryColor = NSColor(srgbRed: 0.97, green: 0.98, blue: 0.99, alpha: 1.0)
      secondaryColor = NSColor(srgbRed: 0.92, green: 0.94, blue: 0.98, alpha: 0.62)
      accentFill = tokens.accentBackground.nsColor(alpha: 0.92).cgColor
      hoverFill = NSColor.white.withAlphaComponent(0.10).cgColor
      accentText = tokens.accentText.nsColor()
    }
    let lineColor = NSColor.white.withAlphaComponent(style == .seamlessGrid ? 0.15 : 0.12).cgColor

    func candidateButton(_ i: Int, _ item: Candidate) -> CandidateButton {
      makeCandidateButton(
        index: i, tag: i + start, text: item.text, wubiCodes: showWubiCodes ? item.comment : nil,
        chosen: i + start == current, primaryColor: primaryColor, secondaryColor: secondaryColor,
        accentText: accentText, accentFill: accentFill, hoverFill: hoverFill,
        alignment: style == .verticalSeamless ? .left : .center,
        capsule: style == .floatingCapsule, isURL: item.isURLCandidate)
    }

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

    preeditLabel.isHidden = style == .floatingCapsule || preeditDisplay.isEmpty
    if style == .floatingCapsule {
      // Single-row adaptive frosted capsule with concentric rounded pills and no dividers.
      let pad = Self.capsulePadding
      let pillH = Self.capsulePillHeight
      let gap = Self.capsulePillGap
      let barH = pillH + pad * 2

      headerBar.isHidden = true
      headerDivider.isHidden = true
      modeLabel.isHidden = true
      pageTray.isHidden = !showPaging
      pageControl.isHidden = !showPaging

      if showPaging {
        pageControl.configure(
          page: currentPage, totalPages: totalPages, hasPrev: hasPrev, hasNext: hasNext,
          color: secondaryColor, rowHeight: pillH, compact: false, capsule: true,
          hoverColor: hoverFill)
      }
      let pagerGap: CGFloat = showPaging ? gap : 0
      let rightW: CGFloat = showPaging ? pageControl.frame.width : 0
      let totalGaps = CGFloat(max(0, pageItems.count - 1)) * gap + pagerGap
      let availableForPills = max(200, bounds.width - 16 - pad * 2 - rightW - totalGaps)
      let limit = max(64, floor(availableForPills / CGFloat(max(1, pageItems.count))))

      var widths = [CGFloat]()
      for (i, item) in pageItems.enumerated() {
        let button = candidateButton(i, item)
        let titleW = ceil(button.attributedTitle.size().width)
        let natural = max(44, titleW + 20)
        widths.append(max(titleW, min(limit, natural)))
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let contentWidth = widths.reduce(0, +) + totalGaps + rightW
      let totalWidth = min(bounds.width - 16, contentWidth + pad * 2)
      let size = NSSize(width: totalWidth, height: barH)

      updateWindowFrame(
        targetFrame: Self.placement(size: size, caret: caret, bounds: bounds),
        bounds: bounds, animateResize: isContinuousSameStyle)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      var x = pad
      for (i, button) in candidateButtons.enumerated() {
        let w = floor(widths[i])
        button.frame = NSRect(x: x, y: pad, width: w, height: pillH)
        x += w + gap
      }
      if showPaging {
        pageTray.frame = NSRect(x: totalWidth - pad - rightW, y: pad, width: rightW, height: pillH)
        pageControl.frame = NSRect(x: 0, y: 0, width: rightW, height: pillH)
      }
      CATransaction.commit()
    } else if style == .seamlessGrid {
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
        let button = candidateButton(i, item)
        let titleW = ceil(button.attributedTitle.size().width)
        let natural = titleW + 20
        widths.append(max(titleW, min(limit, max(48, natural))))
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let totalWidth = min(bounds.width - 16, leftW + widths.reduce(0, +) + rightW)
      let size = NSSize(width: totalWidth, height: Self.rowHeight)

      updateWindowFrame(
        targetFrame: Self.placement(size: size, caret: caret, bounds: bounds),
        bounds: bounds, animateResize: isContinuousSameStyle)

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

      let showHeader = !preeditDisplay.isEmpty || showMode || showPaging
      headerBar.isHidden = !showHeader
      headerDivider.isHidden = !showHeader
      preeditLabel.isHidden = preeditDisplay.isEmpty

      var maxRowWidth: CGFloat = 196
      for (i, item) in pageItems.enumerated() {
        let button = candidateButton(i, item)
        maxRowWidth = max(maxRowWidth, ceil(button.attributedTitle.size().width) + 28)
        surface.addSubview(button)
        candidateButtons.append(button)
      }

      let rightClusterWidth =
        (showMode ? ceil(modeFit.width) : 0)
        + (showMode && showPaging ? 8 : 0)
        + (showPaging ? pageControl.frame.width : 0)
      let headerMinWidth: CGFloat = showHeader ? (preeditDisplay.isEmpty ? 0 : preeditW) + rightClusterWidth + 36 : 0
      let totalWidth = min(bounds.width - 16, min(480, max(maxRowWidth, headerMinWidth)))
      let rowsHeight = CGFloat(candidateButtons.count) * Self.verticalRowHeight
      let headerH: CGFloat = showHeader ? Self.headerHeight : 0
      let totalHeight = headerH + rowsHeight
      let size = NSSize(width: totalWidth, height: totalHeight)

      updateWindowFrame(
        targetFrame: Self.placement(size: size, caret: caret, bounds: bounds),
        bounds: bounds, animateResize: isContinuousSameStyle)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      if showHeader {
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
      }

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
      pageTray.isHidden = !showPaging
      pageTray.layer?.backgroundColor = NSColor.clear.cgColor

      let limit = max(60, floor((bounds.width - 24) / 5))
      var widths = [CGFloat]()
      for (i, item) in pageItems.enumerated() {
        let button = candidateButton(i, item)
        let titleW = ceil(button.attributedTitle.size().width)
        let natural = titleW + 20
        widths.append(max(titleW, min(limit, max(50, natural))))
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

      let showHeader = !preeditDisplay.isEmpty || showMode || showPaging
      headerBar.isHidden = !showHeader
      headerDivider.isHidden = !showHeader
      preeditLabel.isHidden = preeditDisplay.isEmpty

      let rightClusterWidth =
        (showMode ? ceil(modeFit.width) : 0)
        + (showMode && showPaging ? 8 : 0)
        + (showPaging ? pageControl.frame.width : 0)
      let headerMinWidth: CGFloat = showHeader ? (preeditDisplay.isEmpty ? 0 : preeditW) + rightClusterWidth + 36 : 0
      let rowSum = widths.reduce(0, +)
      let totalWidth = min(bounds.width - 16, max(rowSum, headerMinWidth))
      let headerH: CGFloat = showHeader ? Self.headerHeight : 0
      let totalHeight = headerH + Self.rowHeight
      let size = NSSize(width: totalWidth, height: totalHeight)

      if totalWidth > rowSum, !widths.isEmpty {
        let extra = (totalWidth - rowSum) / CGFloat(widths.count)
        widths = widths.map { $0 + extra }
      }

      updateWindowFrame(
        targetFrame: Self.placement(size: size, caret: caret, bounds: bounds),
        bounds: bounds, animateResize: isContinuousSameStyle)

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      if showHeader {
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
      }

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

    let chosenLocalIndex = current - start
    if candidateButtons.indices.contains(chosenLocalIndex) {
      let chosenButton = candidateButtons[chosenLocalIndex]
      let pillRadius: CGFloat = style == .floatingCapsule ? Self.capsulePillRadius : 0
      let primaryChanged = lastPrimaryText != nil && lastPrimaryText != pageItems.first?.text
      let isSamePageSelectionChange =
        isContinuousSameStyle
        && !primaryChanged
        && lastPageStart == start
        && lastSelectedIndex != nil
        && lastSelectedIndex != current
      let isPrimaryWordChange =
        isContinuousSameStyle
        && start == 0
        && current == 0
        && primaryChanged

      if isSamePageSelectionChange, let prevSelected = lastSelectedIndex {
        let direction: CGFloat = current > prevSelected ? 1 : -1
        selectionHighlight.update(
          to: chosenButton.frame, fillColor: accentFill, cornerRadius: pillRadius,
          capsule: style == .floatingCapsule, animated: true, duration: 0.155,
          withMagneticSheen: true, direction: direction)
        animateSelectedWordSettle(chosenButton)
      } else if isPrimaryWordChange {
        selectionHighlight.update(
          to: chosenButton.frame, fillColor: accentFill, cornerRadius: pillRadius,
          capsule: style == .floatingCapsule, animated: true, duration: 0.12,
          withMagneticSheen: false, direction: 1)
        animatePrimaryWordFade(chosenButton)
      } else {
        selectionHighlight.update(
          to: chosenButton.frame, fillColor: accentFill, cornerRadius: pillRadius,
          capsule: style == .floatingCapsule, animated: false, duration: 0,
          withMagneticSheen: false, direction: 1)
      }
    }

    lastPresentedStyle = style
    lastPageStart = start
    lastSelectedIndex = current
    lastPrimaryText = pageItems.first?.text

    contentView?.layoutSubtreeIfNeeded()
    contentView?.needsDisplay = true
    invalidateShadow()
    orderFrontRegardless()
  }

  private func makeCandidateButton(
    index: Int, tag: Int, text: String, wubiCodes: String?, chosen: Bool,
    primaryColor: NSColor, secondaryColor: NSColor, accentText: NSColor,
    accentFill: CGColor, hoverFill: CGColor, alignment: NSTextAlignment,
    capsule: Bool = false, isURL: Bool = false
  ) -> CandidateButton {
    let button = CandidateButton(title: "", target: self, action: #selector(pick))
    button.isBordered = false
    button.tag = tag
    button.alignment = alignment
    button.pillCornerRadius = capsule ? Self.capsulePillRadius : 0
    button.hoverColor = hoverFill
    button.normalColor = NSColor.clear.cgColor
    button.isChosen = chosen

    let title = NSMutableAttributedString()
    if alignment == .left {
      title.append(NSAttributedString(string: "  "))
    }
    var indexAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
      .foregroundColor: chosen
        ? accentText.withAlphaComponent(capsule ? 0.88 : 0.84)
        : (capsule ? secondaryColor : secondaryColor.withAlphaComponent(0.85)),
    ]
    if capsule {
      indexAttrs[.baselineOffset] = 0.5
    }
    title.append(NSAttributedString(string: "\(index + 1) ", attributes: indexAttrs))

    let maxLength = isURL ? 28 : (capsule ? 24 : 12)
    let wordFont: NSFont
    if capsule {
      wordFont = NSFont.systemFont(ofSize: 15, weight: chosen ? .medium : .regular)
    } else {
      wordFont = NSFont.systemFont(ofSize: alignment == .left ? 14.5 : 15.5, weight: .medium)
    }
    title.append(
      NSAttributedString(
        string: String(text.prefix(maxLength)),
        attributes: [
          .font: wordFont,
          .foregroundColor: chosen ? accentText : primaryColor,
        ]))
    button.toolTip = text
    if let wubiCodes, !wubiCodes.isEmpty {
      title.append(
        NSAttributedString(
          string: "  " + wubiCodes,
          attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: chosen ? accentText.withAlphaComponent(0.88) : secondaryColor,
          ]))
      button.toolTip = text + "  " + wubiCodes
    }
    button.attributedTitle = title
    return button
  }
}

@objc(ShuiInputController)
@MainActor class ShuiInputController: IMKInputController {
  private static let prefs = PreferencesStore.macInputMethod()
  private static let engine: StandaloneChineseEngine = {
    configureDesktopLexiconResources()
    return StandaloneChineseEngine(preferences: prefs)
  }()
  private static let model = DeviceLanguageModel()
  private static weak var owner: ShuiInputController?
  private static var prefsObserverInstalled = false

  private static func configureDesktopLexiconResources() {
    let fm = FileManager.default
    let resURL = Bundle.main.resourceURL
    let mandarinCandidates = [
      resURL?.appendingPathComponent("Mandarin_full.t9"),
      resURL?.appendingPathComponent("RimeData/Mandarin_full.t9"),
    ].compactMap { $0 }
    let gramCandidates = [
      resURL?.appendingPathComponent("wanxiang-lts-zh-hans.gram"),
      resURL?.appendingPathComponent("RimeData/wanxiang-lts-zh-hans.gram"),
    ].compactMap { $0 }
    let mandarinURL = mandarinCandidates.first { fm.fileExists(atPath: $0.path) }
    let gramURL = gramCandidates.first { fm.fileExists(atPath: $0.path) }
    if mandarinURL != nil || gramURL != nil {
      StandaloneChineseEngine.configureDesktopLexicon(mandarinURL: mandarinURL, grammarURL: gramURL)
    }
  }

  private static func installPreferencesObserverIfNeeded() {
    guard !prefsObserverInstalled else { return }
    prefsObserverInstalled = true
    DistributedNotificationCenter.default().addObserver(
      forName: MacIPC.preferencesChanged,
      object: nil,
      queue: .main
    ) { _ in
      Task { @MainActor in
        ShuiInputController.owner?.handleExternalPreferencesChange()
      }
    }
  }

  private func handleExternalPreferencesChange() {
    spelling = EnglishCorrectionSession()
    Self.engine.setOption("wubi_auto_commit", value: wubiAutoCommit)
    if prediction && Self.prefs.predictionMode == .off {
      reset()
    } else if !choices.isEmpty {
      draw()
    }
  }
  private let panel = CandidateWindow()
  private let online = CloudSuggestionSession()
  var input: IMKTextInput? { client() }
  private var spelling = EnglishCorrectionSession()
  private let document = UUID()
  private var code = "", preedit = "", context = ""
  private var rankingTask: Task<Void, Never>?
  private var choices = [Candidate]()
  private var index = 0, generation = 0
  private var prediction = false
  private var urlMode = false
  private var urlContextPrefix = ""
  private var recentCommittedTail = ""
  private var canPage = false
  private var mode: InputMode {
    get { InputMode(rawValue: UserDefaults.standard.string(forKey: MacPreferenceKey.mode) ?? "") ?? .pinyin26 }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: MacPreferenceKey.mode) }
  }
  private var lastChineseMode: InputMode {
    get {
      let saved = InputMode(
        rawValue: UserDefaults.standard.string(forKey: MacPreferenceKey.lastChineseMode) ?? "")
      return saved == .wubi86 ? .wubi86 : .pinyin26
    }
    set {
      if newValue != .english {
        UserDefaults.standard.set(newValue.rawValue, forKey: MacPreferenceKey.lastChineseMode)
      }
    }
  }
  private var pendingShiftSwitch = false
  private static let shiftKeyCodes: Set<UInt16> = [56, 60]
  private var isWubiLookup: Bool { code.hasPrefix("z") && mode == .wubi86 }
  private var wubiAutoCommit: Bool {
    get { UserDefaults.standard.object(forKey: MacPreferenceKey.wubiFourCodeAutoCommit) as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: MacPreferenceKey.wubiFourCodeAutoCommit)
      Self.engine.setOption("wubi_auto_commit", value: newValue)
    }
  }
  private var fullWidth: Bool {
    get { UserDefaults.standard.bool(forKey: MacPreferenceKey.fullWidth) }
    set { UserDefaults.standard.set(newValue, forKey: MacPreferenceKey.fullWidth) }
  }
  private var smartPunctuation: Bool {
    get { UserDefaults.standard.object(forKey: MacPreferenceKey.smartPunctuation) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: MacPreferenceKey.smartPunctuation) }
  }
  private var candidateStyle: MacCandidateStyle {
    get {
      MacCandidateStyle(rawValue: UserDefaults.standard.string(forKey: MacPreferenceKey.candidateStyle) ?? "")
        ?? .floatingCapsule
    }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: MacPreferenceKey.candidateStyle) }
  }
  // For clients that don't expose text, retain only the class of the last literal key.
  private var lastWasAlphanumeric = false
  private let here = NSRange(location: NSNotFound, length: 0)

  override func recognizedEvents(_ sender: Any!) -> Int {
    Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
  }
  override func activateServer(_ sender: Any!) {
    super.activateServer(sender)
    Self.installPreferencesObserverIfNeeded()
    pendingShiftSwitch = false
    // IMK can reactivate the current client after hiding palettes without
    // ending its composition. Only a different owner needs to be cancelled.
    if Self.owner === self {
      draw()
      return
    }
    Self.owner?.cancel()
    Self.owner = self
    context = ""
    recentCommittedTail = ""
    lastWasAlphanumeric = false
    spelling = EnglishCorrectionSession()
    if mode == .wubi86 {
      Self.engine.warmUpWubiLookupAsync()
    }
    if Self.prefs.candidateMode == .onDevice || Self.prefs.predictionMode == .onDevice {
      Task(priority: .utility) { await Self.model.warmUp() }
    }
  }
  override func deactivateServer(_ sender: Any!) {
    pendingShiftSwitch = false
    if Self.owner === self {
      commitComposition(sender)
      Self.owner = nil
    }
    panel.orderOut(nil)
    super.deactivateServer(sender)
  }
  override func hidePalettes() {
    pendingShiftSwitch = false
    panel.orderOut(nil)
  }
  override func commitComposition(_ sender: Any!) {
    if !code.isEmpty {
      let out = fullWidth ? Typography.wide(code) : code
      lastWasAlphanumeric = Typography.endsInLatinOrDigit(code)
      recordCommitted(out)
      input?.insertText(out, replacementRange: here)
    }
    reset()
  }
  private func recordCommitted(_ text: String) {
    guard !text.isEmpty else { return }
    recentCommittedTail = String((recentCommittedTail + text).suffix(64))
  }
  private func textBeforeCursor(maxLength: Int = 64) -> String {
    guard let client = input else { return recentCommittedTail }
    let cursor = client.selectedRange()
    guard cursor.location != NSNotFound else { return recentCommittedTail }
    guard cursor.length == 0 else { return "" }
    guard cursor.location > 0 else { return "" }
    let count = min(maxLength, cursor.location)
    if let before = client.attributedSubstring(
      from: NSRange(location: cursor.location - count, length: count))?.string
    {
      return before
    }
    return recentCommittedTail
  }
  private func trailingChineseScalars(from text: String, limit: Int = 6) -> String {
    let scalars = Array(text.unicodeScalars)
    var start = scalars.count
    while start > 0 && scalars[start - 1].properties.isIdeographic && (scalars.count - start) < limit {
      start -= 1
    }
    guard start < scalars.count else { return "" }
    return String(String.UnicodeScalarView(scalars[start...]))
  }
  private func chineseContextForAI(after committedWord: String? = nil) -> String {
    let before = textBeforeCursor(maxLength: 16)
    if let word = committedWord {
      let source = before.hasSuffix(word) ? before : (context + word)
      return trailingChineseScalars(from: source, limit: 6)
    }
    let fromClient = trailingChineseScalars(from: before, limit: 6)
    return fromClient.isEmpty ? context : fromClient
  }
  private func reset() {
    generation += 1
    rankingTask?.cancel()
    rankingTask = nil
    online.reset()
    if Self.owner === self { Self.engine.clearComposition() }
    code = ""
    preedit = ""
    choices = []
    index = 0
    canPage = false
    prediction = false
    urlMode = false
    urlContextPrefix = ""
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
    let modeText: String
    if prediction {
      modeText = ""
    } else if urlMode {
      modeText = "网址"
    } else if mode == .wubi86 {
      modeText = isWubiLookup ? "五笔反查" : "五笔"
    } else {
      modeText = Self.prefs.pinyinScheme.displayName
    }
    panel.show(
      choices, start: index / 5 * 5, current: index, client: client,
      preedit: displayCode, modeText: modeText, hasMorePages: canPage,
      style: candidateStyle, showWubiCodes: isWubiLookup)
  }
  private func present(_ state: CompositionState, after word: String? = nil) {
    generation += 1
    online.reset()
    prediction = word != nil
    index = 0
    choices = state.candidates
    canPage = !prediction && state.hasMoreCandidates
    draw()
    guard !isWubiLookup && !urlMode else { return }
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
      let kind: DeviceLanguageModel.Purpose = prediction ? .prediction : .input
      let shouldRank =
        prediction
        || (state.candidates.count > 1 && state.candidates.first?.text.count == 1)
      let previous = prediction ? context : chineseContextForAI()
      if shouldRank && !previous.isEmpty {
        rankingTask?.cancel()
        rankingTask = Task { [weak self] in
          guard !Task.isCancelled else { return }
          let sorted = await Self.model.rank(state.candidates, context: previous, for: kind)
          guard !Task.isCancelled, valid() else { return }
          self?.choices = sorted
          self?.draw()
        }
      }
    }
  }
  private func finish(_ word: String, suppressPrediction: Bool = false) {
    reset()
    lastWasAlphanumeric = Typography.endsInLatinOrDigit(word)
    recordCommitted(word)
    input?.insertText(word, replacementRange: here)
    guard !suppressPrediction else {
      context = ""
      return
    }
    context = chineseContextForAI(after: word)
    guard Self.prefs.predictionMode != .off,
      word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic })
    else { return }
    let longBuiltIn = context != word ? WordPrediction.local(after: context) : []
    let builtIn = WordPrediction.local(after: word)
    var seen = Set<String>()
    let next = (longBuiltIn + builtIn).filter { seen.insert($0).inserted }.enumerated().map {
      Candidate(index: -200 - $0.offset, text: $0.element)
    }
    present(CompositionState(preedit: "", candidates: next), after: word)
  }
  private func updateURL() {
    let state = URLInputMatcher.compositionState(
      contextPrefix: urlContextPrefix, for: code, limit: 10)
    preedit = code
    input?.setMarkedText(
      code, selectionRange: NSRange(location: code.utf16.count, length: 0),
      replacementRange: here)
    present(state)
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
    let state: CompositionState
    if mode == .pinyin26 {
      if Self.prefs.pinyinScheme.isDoublePinyin {
        state = raw
      } else {
        state = raw
          .correctingPinyin(strength: Self.prefs.pinyinCorrectionStrength, touches: [])
          .preferringSentenceFinalParticle(precedingContext: chineseContextForAI())
          .mergingMixedEnglishForPinyin(enabled: Self.prefs.mixedEnglishInput)
          .mergingBareAtEmailCandidates(beforeCursor: textBeforeCursor())
      }
    } else {
      state = raw
    }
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
    // A lookup picks exactly the displayed word, even if it covers only a pinyin prefix.
    if isWubiLookup || item.index < 0 {
      finish(item.text, suppressPrediction: urlMode || item.isURLCandidate)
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

  private func handleFlagsChanged(_ event: NSEvent, sender: Any!) -> Bool {
    if Self.owner !== self {
      Self.owner?.cancel()
      Self.owner = self
    }
    let flags = event.modifierFlags
    if flags.contains(.capsLock) {
      pendingShiftSwitch = false
      if prediction {
        reset()
      } else if !code.isEmpty {
        commitComposition(sender)
      }
      return false
    }
    guard flags.intersection([.command, .control, .option]).isEmpty else {
      pendingShiftSwitch = false
      return false
    }
    guard Self.shiftKeyCodes.contains(event.keyCode) else { return false }
    if flags.contains(.shift) {
      pendingShiftSwitch = true
    } else if pendingShiftSwitch {
      pendingShiftSwitch = false
      toggleEnglishWithShift(sender)
    }
    return false
  }

  private func toggleEnglishWithShift(_ sender: Any!) {
    if mode == .english {
      spelling = .init()
      mode = lastChineseMode
      if mode == .wubi86 {
        Self.engine.warmUpWubiLookupAsync()
      }
    } else {
      lastChineseMode = mode
      if prediction {
        reset()
      } else if !code.isEmpty {
        commitComposition(sender)
      }
      spelling = .init()
      mode = .english
    }
  }

  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event else { return false }
    if event.type == .flagsChanged {
      return handleFlagsChanged(event, sender: sender)
    }
    guard event.type == .keyDown else { return false }
    pendingShiftSwitch = false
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
      recentCommittedTail = ""
      spelling = .init()
      if prediction { reset() } else if !code.isEmpty { commitComposition(sender) }
      return false
    }
    if mode == .english || flags.contains(.capsLock) {
      if prediction {
        reset()
      } else if !code.isEmpty {
        commitComposition(sender)
      }
      lastWasAlphanumeric = Typography.endsInLatinOrDigit(key)
      if event.keyCode == 51 {
        if !recentCommittedTail.isEmpty { recentCommittedTail.removeLast() }
      } else if !key.isEmpty {
        recordCommitted(fullWidth ? Typography.wide(key) : key)
      }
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
        let target = index / 5 * 5 + n - 1
        if !urlMode || choices.indices.contains(target) {
          choose(target)
          return true
        }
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
        } else if urlMode {
          if urlContextPrefix.isEmpty, URLInputMatcher.shouldReturnToPinyin(buffer: code) {
            urlMode = false
            let schema = Self.prefs.pinyinScheme.rimeSchemaID(
              correctionStrength: Self.prefs.pinyinCorrectionStrength)
            if Self.engine.selectSchema(schema) {
              update(Self.engine.replaceComposition(with: code))
            } else {
              cancel()
            }
          } else {
            updateURL()
          }
        } else {
          update(Self.engine.processBackspace())
        }
        return true
      default: break
      }
      if !urlMode && (key == "-" || key == "=") {
        move(index + (key == "-" ? -5 : 5))
        return true
      }
    }
    if urlMode {
      if let char = URLInputMatcher.normalizedContinuation(for: key) {
        code += char
        updateURL()
        return true
      }
    } else if !code.isEmpty, mode == .pinyin26, !Self.prefs.pinyinScheme.isDoublePinyin,
      let trigger = URLInputMatcher.normalizedTrigger(for: key),
      let asciiPrefix = URLInputMatcher.cleanASCIIPrefix(
        fromPinyinPreedit: preedit.isEmpty ? code : preedit)
    {
      Self.engine.clearComposition()
      urlMode = true
      urlContextPrefix = ""
      code = asciiPrefix + trigger
      updateURL()
      return true
    } else if code.isEmpty, mode == .pinyin26, !Self.prefs.pinyinScheme.isDoublePinyin, !fullWidth {
      if let trigger = URLInputMatcher.normalizedTrigger(for: key),
        let ctx = URLInputMatcher.committedContextForTrigger(trigger, beforeCursor: textBeforeCursor())
      {
        urlMode = true
        urlContextPrefix = ctx
        code = trigger
        updateURL()
        return true
      }
      if let char = URLInputMatcher.normalizedContinuation(for: key),
        let byte = char.utf8.first,
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte),
        let ctx = URLInputMatcher.committedContextForLetter(beforeCursor: textBeforeCursor())
      {
        urlMode = true
        urlContextPrefix = ctx
        code = char
        updateURL()
        return true
      }
    }
    if let c = key.unicodeScalars.first, key.utf8.count == 1,
      (97...122).contains(c.value)
        || (key == "'" && !code.isEmpty && (mode == .pinyin26 || isWubiLookup))
        || (key == ";" && mode == .pinyin26 && (Self.prefs.pinyinScheme == .mspy || Self.prefs.pinyinScheme == .sogou))
    {
      if code.isEmpty {
        let schema: String
        if mode == .wubi86 {
          schema = key == "z" ? "mac_wubi_lookup" : "wubi86"
        } else {
          schema = Self.prefs.pinyinScheme.rimeSchemaID(correctionStrength: Self.prefs.pinyinCorrectionStrength)
        }
        guard Self.engine.selectSchema(schema) else { return false }
        Self.engine.setOption("wubi_auto_commit", value: wubiAutoCommit)
        Self.engine.setPrecedingContext(chineseContextForAI())
      }
      code += key
      update(Self.engine.processASCII(c.value))
      return true
    }
    let committing = !code.isEmpty
    if committing {
      if urlMode || choices.isEmpty {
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
      let out = useEnglish ? key : mark
      recordCommitted(out)
      input?.insertText(out, replacementRange: here)
      return true
    }
    if event.keyCode == 51 {
      if !recentCommittedTail.isEmpty { recentCommittedTail.removeLast() }
    } else if !key.isEmpty {
      recordCommitted(fullWidth ? Typography.wide(key) : key)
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
    add("打开睡睡剪贴板", #selector(shuiClipboard(_:)))
    add("偏好设置…", #selector(shuiPreferences(_:)))
    return menu
  }

  private func switchMode(_ newMode: InputMode) {
    let controller = Self.owner ?? self
    controller.pendingShiftSwitch = false
    controller.cancel()
    controller.spelling = .init()
    if mode != .english {
      lastChineseMode = mode
    }
    if newMode != .english {
      lastChineseMode = newMode
    }
    mode = newMode
    if newMode == .wubi86 {
      Self.engine.warmUpWubiLookupAsync()
    }
    MacIPC.postPreferencesChanged()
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
  @objc private func shuiStyleCapsule(_ sender: Any?) { setCandidateStyle(.floatingCapsule) }
  @objc private func shuiStyleFrosted(_ sender: Any?) { setCandidateStyle(.frostedSeamless) }
  @objc private func shuiStyleSeamless(_ sender: Any?) { setCandidateStyle(.seamlessGrid) }
  @objc private func shuiStyleVertical(_ sender: Any?) { setCandidateStyle(.verticalSeamless) }

  @objc private func shuiMixedEnglish(_ sender: Any?) {
    Self.prefs.mixedEnglishInput.toggle()
    Self.owner?.cancel()
  }
  @objc private func shuiCorrection(_ sender: Any?) {
    let strength: CorrectionStrength =
      Self.prefs.englishCorrectionStrength == .off ? .standard : .off
    Self.prefs.englishCorrectionStrength = strength
    Self.prefs.pinyinCorrectionStrength = strength
    Self.owner?.spelling = .init()
  }
  private func companionAppURL() -> URL? {
    let app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Applications/ShuiShuiClipboard.app")
    if FileManager.default.fileExists(atPath: app.path) { return app }
    return NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: "com.shuishui.input.clipboard")
  }

  @objc private func shuiClipboard(_ sender: Any?) {
    guard let url = companionAppURL() else {
      NSSound.beep()
      return
    }
    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
      if error != nil { NSSound.beep() }
    }
  }

  @objc private func shuiPreferences(_ sender: Any?) {
    let running = !NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.shuishui.input.clipboard"
    ).isEmpty
    if running {
      MacIPC.postOpenSettings(tab: "input")
      return
    }
    guard let url = companionAppURL() else {
      NSSound.beep()
      return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = ["--settings"]
    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
      if error != nil { NSSound.beep() }
    }
  }
}
