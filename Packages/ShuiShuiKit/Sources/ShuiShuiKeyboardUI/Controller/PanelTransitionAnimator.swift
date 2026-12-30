import UIKit
import QuartzCore
import ShuiShuiLogic

/// Logical identity of the active panel inside `bodyContainer`.
public enum PanelIdentity: Equatable {
    case keyboard(InputMode)
    case drawer(TopBarDrawerKind)
}

/// Directional vector describing how a panel transition moves in space.
public enum PanelTransitionVector: Equatable {
    /// Positive direction means incoming enters from the right and outgoing leaves to the left.
    case horizontal(direction: CGFloat)
    case fromTop
    case toTop
    case fromBottom
    case toBottom

    public static func resolve(
        from: PanelIdentity,
        to: PanelIdentity,
        enabledModes: [InputMode]
    ) -> PanelTransitionVector {
        switch (from, to) {
        case let (.keyboard(fromMode), .keyboard(toMode)):
            let fromIndex = enabledModes.firstIndex(of: fromMode) ?? 0
            let toIndex = enabledModes.firstIndex(of: toMode) ?? 0
            return .horizontal(direction: toIndex >= fromIndex ? 1 : -1)

        case (.keyboard, .drawer(let drawer)):
            return isTopDrawer(drawer) ? .fromTop : .fromBottom

        case (.drawer(let drawer), .keyboard):
            return isTopDrawer(drawer) ? .toTop : .toBottom

        case let (.drawer(fromDrawer), .drawer(toDrawer)):
            let fromTop = isTopDrawer(fromDrawer)
            let toTop = isTopDrawer(toDrawer)
            if fromTop == toTop {
                let order: [TopBarDrawerKind] = fromTop
                    ? [.candidates, .clipboard, .phrases, .quickSettings]
                    : [.numbers, .symbols, .emoji]
                let i1 = order.firstIndex(of: fromDrawer) ?? 0
                let i2 = order.firstIndex(of: toDrawer) ?? 0
                return .horizontal(direction: i2 >= i1 ? 1 : -1)
            }
            return toTop ? .fromTop : .fromBottom
        }
    }

    private static func isTopDrawer(_ drawer: TopBarDrawerKind) -> Bool {
        switch drawer {
        case .candidates, .clipboard, .phrases, .quickSettings:
            return true
        case .numbers, .symbols, .emoji:
            return false
        }
    }
}

/// Interruptible, GPU-driven CoreAnimation engine powering the four keyboard & drawer transition styles.
/// Incoming views animate purely on presentation layers so model `frame`, `alpha`, and hit-testing remain
/// immediately accurate for rapid typing. Transitions avoid overlapping transparent key grids so dense
/// key labels never produce double-image ghosting.
@MainActor
final class PanelTransitionAnimator {
    private static let animationKey = "com.shuishui.panelTransition"

    private var transitionGeneration: UInt64 = 0
    private var outgoingSnapshot: UIView?
    private var animatedLayers: [CALayer] = []
    private weak var activeBodyContainer: UIView?
    private weak var activeOverlay: UIView?

    func cancelActiveTransition() {
        transitionGeneration &+= 1

        for layer in animatedLayers {
            layer.removeAnimation(forKey: Self.animationKey)
        }
        animatedLayers.removeAll()

        outgoingSnapshot?.layer.removeAllAnimations()
        outgoingSnapshot?.removeFromSuperview()
        outgoingSnapshot = nil

        activeBodyContainer?.clipsToBounds = false
        activeOverlay?.clipsToBounds = false
        activeBodyContainer = nil
        activeOverlay = nil
    }

    func animate(
        bodyContainer: UIView,
        overlay: UIView,
        outgoingSnapshot: UIView?,
        incomingView: UIView,
        fromIdentity: PanelIdentity,
        toIdentity: PanelIdentity,
        enabledModes: [InputMode],
        style: PanelTransitionStyle
    ) {
        cancelActiveTransition()

        guard style != .none,
              !UIAccessibility.isReduceMotionEnabled,
              fromIdentity != toIdentity,
              !bodyContainer.bounds.isEmpty else {
            outgoingSnapshot?.removeFromSuperview()
            return
        }

        let vector = PanelTransitionVector.resolve(
            from: fromIdentity,
            to: toIdentity,
            enabledModes: enabledModes
        )

        let gen = transitionGeneration
        activeBodyContainer = bodyContainer
        activeOverlay = overlay

        if let snap = outgoingSnapshot {
            snap.frame = overlay.bounds
            snap.isUserInteractionEnabled = false
            overlay.addSubview(snap)
            self.outgoingSnapshot = snap
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.transitionGeneration == gen else { return }
            self.cleanupFinishedTransition()
        }

        switch style {
        case .tactileSpring:
            runTactileSpring(outgoing: outgoingSnapshot, incoming: incomingView, vector: vector, generation: gen)
        case .spatialSlide:
            bodyContainer.clipsToBounds = true
            overlay.clipsToBounds = true
            runSpatialSlide(
                bounds: bodyContainer.bounds,
                outgoing: outgoingSnapshot,
                incoming: incomingView,
                vector: vector,
                generation: gen
            )
        case .depthMorph:
            runDepthMorph(outgoing: outgoingSnapshot, incoming: incomingView, generation: gen)
        case .staggeredCascade:
            runStaggeredCascade(outgoing: outgoingSnapshot, incoming: incomingView, vector: vector, generation: gen)
        case .none:
            break
        }

        CATransaction.commit()
    }

    // MARK: - 1. Tactile Spring (触觉微弹)

    private func runTactileSpring(
        outgoing: UIView?,
        incoming: UIView,
        vector: PanelTransitionVector,
        generation: UInt64
    ) {
        let dx: CGFloat
        let dy: CGFloat
        switch vector {
        case .horizontal(let dir): dx = dir * 16; dy = 0
        case .fromTop: dx = 0; dy = -12
        case .toTop: dx = 0; dy = 12
        case .fromBottom: dx = 0; dy = 12
        case .toBottom: dx = 0; dy = -12
        }

        let exitDuration: TimeInterval = outgoing == nil ? 0 : 0.045
        if let outgoing {
            let outTransform = CATransform3DScale(CATransform3DMakeTranslation(-dx * 0.45, -dy * 0.45, 0), 0.985, 0.985, 1)
            animateOutgoing(
                outgoing,
                toTransform: outTransform,
                duration: exitDuration,
                timing: CAMediaTimingFunction(name: .easeOut),
                fadeOut: true,
                generation: generation
            )
        }

        let inTransform = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), 0.985, 0.985, 1)
        let inSpring = makeSpringGroup(
            fromTransform: inTransform,
            toTransform: CATransform3DIdentity,
            fromOpacity: 0,
            toOpacity: 1,
            stiffness: 480,
            damping: 38,
            duration: 0.17,
            delay: max(0, exitDuration - 0.005),
            on: incoming.layer
        )
        add(inSpring, to: incoming.layer)
    }

    // MARK: - 2. Spatial Slide (空间滑移)

    private func runSpatialSlide(
        bounds: CGRect,
        outgoing: UIView?,
        incoming: UIView,
        vector: PanelTransitionVector,
        generation: UInt64
    ) {
        let w = bounds.width
        let h = bounds.height

        // Strictly non-overlapping full-span slide in both horizontal and vertical directions.
        let inStart: CATransform3D
        let outEnd: CATransform3D
        switch vector {
        case .horizontal(let dir):
            inStart = CATransform3DMakeTranslation(dir * w, 0, 0)
            outEnd = CATransform3DMakeTranslation(-dir * w, 0, 0)
        case .fromTop:
            inStart = CATransform3DMakeTranslation(0, -h, 0)
            outEnd = CATransform3DMakeTranslation(0, h, 0)
        case .toTop:
            inStart = CATransform3DMakeTranslation(0, h, 0)
            outEnd = CATransform3DMakeTranslation(0, -h, 0)
        case .fromBottom:
            inStart = CATransform3DMakeTranslation(0, h, 0)
            outEnd = CATransform3DMakeTranslation(0, -h, 0)
        case .toBottom:
            inStart = CATransform3DMakeTranslation(0, -h, 0)
            outEnd = CATransform3DMakeTranslation(0, h, 0)
        }

        let timing = CAMediaTimingFunction(controlPoints: 0.24, 1.0, 0.34, 1.0)
        let duration: TimeInterval = 0.20

        let inGroup = makeCubicGroup(
            fromTransform: inStart,
            toTransform: CATransform3DIdentity,
            fromOpacity: 1.0,
            toOpacity: 1.0,
            timing: timing,
            duration: duration
        )
        add(inGroup, to: incoming.layer)

        if let outgoing {
            animateOutgoing(
                outgoing,
                toTransform: outEnd,
                duration: duration,
                timing: timing,
                fadeOut: false,
                generation: generation
            )
        }
    }

    // MARK: - 3. Depth Morph (景深折叠)

    private func runDepthMorph(outgoing: UIView?, incoming: UIView, generation: UInt64) {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        let exitDuration: TimeInterval = outgoing == nil ? 0 : 0.05

        if let outgoing {
            animateOutgoing(
                outgoing,
                toTransform: CATransform3DMakeScale(0.96, 0.96, 1),
                duration: exitDuration,
                timing: CAMediaTimingFunction(name: .easeOut),
                fadeOut: true,
                generation: generation
            )
        }

        let inGroup = makeCubicGroup(
            fromTransform: CATransform3DMakeScale(1.028, 1.028, 1),
            toTransform: CATransform3DIdentity,
            fromOpacity: 0,
            toOpacity: 1,
            timing: timing,
            duration: 0.16,
            delay: max(0, exitDuration - 0.005),
            on: incoming.layer
        )
        add(inGroup, to: incoming.layer)
    }

    // MARK: - 4. Staggered Cascade (键群波纹)

    private func runStaggeredCascade(
        outgoing: UIView?,
        incoming: UIView,
        vector: PanelTransitionVector,
        generation: UInt64
    ) {
        let exitDuration: TimeInterval = outgoing == nil ? 0 : 0.04
        if let outgoing {
            animateOutgoing(
                outgoing,
                toTransform: CATransform3DMakeScale(0.985, 0.985, 1),
                duration: exitDuration,
                timing: CAMediaTimingFunction(name: .easeOut),
                fadeOut: true,
                generation: generation
            )
        }

        let rows = collectVisualRows(in: incoming)
        let fromTop = (vector == .fromTop || vector == .toBottom)
        let orderedRows = fromTop ? rows : rows.reversed()
        let yOffset: CGFloat = fromTop ? -8 : 8
        let baseDelay: TimeInterval = max(0, exitDuration - 0.005)
        let stepDelay: TimeInterval = 0.014
        let rowDuration: TimeInterval = 0.145
        let timing = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.32, 1.0)
        let startTransform = CATransform3DScale(CATransform3DMakeTranslation(0, yOffset, 0), 0.985, 0.985, 1)

        if orderedRows.isEmpty {
            let fallback = makeCubicGroup(
                fromTransform: startTransform,
                toTransform: CATransform3DIdentity,
                fromOpacity: 0,
                toOpacity: 1,
                timing: timing,
                duration: rowDuration,
                delay: baseDelay,
                on: incoming.layer
            )
            add(fallback, to: incoming.layer)
            return
        }

        for (rowIndex, rowViews) in orderedRows.enumerated() {
            let delay = baseDelay + TimeInterval(rowIndex) * stepDelay
            for view in rowViews {
                let group = makeCubicGroup(
                    fromTransform: startTransform,
                    toTransform: CATransform3DIdentity,
                    fromOpacity: 0,
                    toOpacity: 1,
                    timing: timing,
                    duration: rowDuration,
                    delay: delay,
                    on: view.layer
                )
                add(group, to: view.layer)
            }
        }
    }

    private func collectVisualRows(in root: UIView) -> [[UIView]] {
        let directVisible = root.subviews.filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
        guard !directVisible.isEmpty else { return [] }

        var candidates: [UIView] = []
        for view in directVisible {
            let coversMostHeight = view.frame.height >= root.bounds.height * 0.72
            let childVisible = view.subviews.filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
            if coversMostHeight && childVisible.count >= 3 && !(view is UICollectionView) && !(view is UITableView) {
                candidates.append(contentsOf: childVisible)
            } else {
                candidates.append(view)
            }
        }

        guard candidates.count >= 2 else { return [] }

        let totalHeight = max(1, root.bounds.height)
        let bucketCount = 4
        var buckets: [[UIView]] = Array(repeating: [], count: bucketCount)
        for view in candidates {
            let centerInRoot = root.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)
            let normalized = min(0.999, max(0, centerInRoot.y / totalHeight))
            let idx = min(bucketCount - 1, Int(normalized * CGFloat(bucketCount)))
            buckets[idx].append(view)
        }
        return buckets.filter { !$0.isEmpty }
    }

    // MARK: - Outgoing & CoreAnimation Builders

    private func animateOutgoing(
        _ outgoing: UIView,
        toTransform: CATransform3D,
        duration: TimeInterval,
        timing: CAMediaTimingFunction,
        fadeOut: Bool,
        generation: UInt64
    ) {
        // Set model layer to final offscreen/invisible state first so completion can never flash back.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.layer.opacity = fadeOut ? 0 : 1
        outgoing.layer.transform = toTransform
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak outgoing] in
            guard let self, self.transitionGeneration == generation else { return }
            outgoing?.removeFromSuperview()
            if self.outgoingSnapshot === outgoing {
                self.outgoingSnapshot = nil
            }
        }

        let group = makeCubicGroup(
            fromTransform: CATransform3DIdentity,
            toTransform: toTransform,
            fromOpacity: 1,
            toOpacity: fadeOut ? 0 : 1,
            timing: timing,
            duration: duration
        )
        add(group, to: outgoing.layer)
        CATransaction.commit()
    }

    private func makeSpringGroup(
        fromTransform: CATransform3D,
        toTransform: CATransform3D,
        fromOpacity: Float,
        toOpacity: Float,
        stiffness: CGFloat,
        damping: CGFloat,
        duration: TimeInterval,
        delay: TimeInterval = 0,
        on layer: CALayer? = nil
    ) -> CAAnimationGroup {
        let transform = CASpringAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: fromTransform)
        transform.toValue = NSValue(caTransform3D: toTransform)
        transform.stiffness = stiffness
        transform.damping = damping
        transform.mass = 1.0
        transform.duration = duration

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fromOpacity
        opacity.toValue = toOpacity
        opacity.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        opacity.duration = duration * 0.72

        let group = CAAnimationGroup()
        group.animations = [transform, opacity]
        group.duration = duration
        group.isRemovedOnCompletion = true
        if delay > 0, let layer {
            group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            group.fillMode = .backwards
        }
        return group
    }

    private func makeCubicGroup(
        fromTransform: CATransform3D,
        toTransform: CATransform3D,
        fromOpacity: Float,
        toOpacity: Float,
        timing: CAMediaTimingFunction,
        duration: TimeInterval,
        delay: TimeInterval = 0,
        on layer: CALayer? = nil
    ) -> CAAnimationGroup {
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: fromTransform)
        transform.toValue = NSValue(caTransform3D: toTransform)

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fromOpacity
        opacity.toValue = toOpacity

        let group = CAAnimationGroup()
        group.animations = [transform, opacity]
        group.timingFunction = timing
        group.duration = duration
        group.isRemovedOnCompletion = true
        if delay > 0, let layer {
            group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            group.fillMode = .backwards
        }
        return group
    }

    private func add(_ animation: CAAnimation, to layer: CALayer) {
        layer.add(animation, forKey: Self.animationKey)
        animatedLayers.append(layer)
    }

    private func cleanupFinishedTransition() {
        animatedLayers.removeAll()
        outgoingSnapshot?.removeFromSuperview()
        outgoingSnapshot = nil
        activeBodyContainer?.clipsToBounds = false
        activeOverlay?.clipsToBounds = false
        activeBodyContainer = nil
        activeOverlay = nil
    }
}
