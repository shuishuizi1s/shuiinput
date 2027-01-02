import Foundation

public enum DirectionalLongPressDirection: Equatable, Sendable {
    case left
    case up
    case right
    case down
}

public struct DirectionalLongPressOptions: Equatable, Sendable {
    public let left: String
    public let up: String
    public let right: String
    public let down: String?

    public init(left: String, up: String, right: String, down: String? = nil) {
        self.left = left
        self.up = up
        self.right = right
        self.down = down
    }

    public func value(for direction: DirectionalLongPressDirection) -> String? {
        switch direction {
        case .left: return left
        case .up: return up
        case .right: return right
        case .down: return down
        }
    }
}

public enum KeyGestureKind: Equatable, Sendable {
    case character(primary: String, flickUp: String?)
    case directionalCharacter(primary: String, options: DirectionalLongPressOptions)
    case space
    case delete
    case custom
}

public enum TouchGestureEvent: Equatable, Sendable {
    case none
    case showPopup(label: String, isFlick: Bool)
    case showDirectionalPopup(options: DirectionalLongPressOptions, selected: DirectionalLongPressDirection?)
    case commitPrimary
    case commitFlick(String)
    case commitDirectional(String)
    case moveCursor(delta: Int)
    case deleteSingle
    case deleteClearAll
}

/// Pure, deterministic state machine for sub-frame key response, flick-up punctuation,
/// spacebar trackpad cursor gliding, and delete swipe-left clear.
public final class TouchGestureStateMachine {
    public struct Config: Equatable, Sendable {
        public let flickUpThreshold: Double
        public let flickCancelThreshold: Double
        public let directionalSelectThreshold: Double
        public let directionalCancelThreshold: Double
        public let directionalLongPressDuration: TimeInterval
        public let spaceTrackpadActivationDistance: Double
        public let spaceTrackpadStepPoints: Double
        public let deleteSwipeLeftThreshold: Double

        public static let `default` = Config(
            flickUpThreshold: 18.0,
            flickCancelThreshold: 12.0,
            directionalSelectThreshold: 16.0,
            directionalCancelThreshold: 10.0,
            directionalLongPressDuration: 0.25,
            spaceTrackpadActivationDistance: 10.0,
            spaceTrackpadStepPoints: 12.0,
            deleteSwipeLeftThreshold: 28.0
        )

        public init(
            flickUpThreshold: Double,
            flickCancelThreshold: Double,
            directionalSelectThreshold: Double = 16.0,
            directionalCancelThreshold: Double = 10.0,
            directionalLongPressDuration: TimeInterval = 0.25,
            spaceTrackpadActivationDistance: Double,
            spaceTrackpadStepPoints: Double,
            deleteSwipeLeftThreshold: Double
        ) {
            self.flickUpThreshold = flickUpThreshold
            self.flickCancelThreshold = flickCancelThreshold
            self.directionalSelectThreshold = directionalSelectThreshold
            self.directionalCancelThreshold = directionalCancelThreshold
            self.directionalLongPressDuration = directionalLongPressDuration
            self.spaceTrackpadActivationDistance = spaceTrackpadActivationDistance
            self.spaceTrackpadStepPoints = spaceTrackpadStepPoints
            self.deleteSwipeLeftThreshold = deleteSwipeLeftThreshold
        }
    }

    public let config: Config
    private var activeKind: KeyGestureKind?
    private var startX: Double = 0
    private var startY: Double = 0
    private var lastX: Double = 0
    private var lastY: Double = 0
    private var directionalAnchorX: Double = 0
    private var directionalAnchorY: Double = 0
    private var lastTrackpadX: Double = 0
    private var flickActive = false
    private var directionalActive = false
    private var selectedDirection: DirectionalLongPressDirection?
    private var trackpadActive = false
    private var didMoveCursor = false
    private var deleteSwipeTriggered = false

    public init(config: Config = .default) {
        self.config = config
    }

    public func begin(kind: KeyGestureKind, x: Double, y: Double) -> TouchGestureEvent {
        activeKind = kind
        startX = x
        startY = y
        lastX = x
        lastY = y
        directionalAnchorX = x
        directionalAnchorY = y
        lastTrackpadX = x
        flickActive = false
        directionalActive = false
        selectedDirection = nil
        trackpadActive = false
        didMoveCursor = false
        deleteSwipeTriggered = false

        switch kind {
        case let .character(primary, _), let .directionalCharacter(primary, _):
            return .showPopup(label: primary, isFlick: false)
        default:
            return .none
        }
    }

    public func activateDirectionalLongPress() -> TouchGestureEvent {
        guard case let .directionalCharacter(_, options) = activeKind, !directionalActive else {
            return .none
        }
        directionalActive = true
        directionalAnchorX = lastX
        directionalAnchorY = lastY
        selectedDirection = nil
        return .showDirectionalPopup(options: options, selected: nil)
    }

    public func move(x: Double, y: Double, flickEnabled: Bool = true, trackpadEnabled: Bool = true) -> TouchGestureEvent {
        guard let kind = activeKind else { return .none }
        lastX = x
        lastY = y
        let dx = x - startX
        let dy = y - startY

        switch kind {
        case let .character(primary, flickUp):
            guard flickEnabled, let flick = flickUp else { return .none }
            if !flickActive && dy <= -config.flickUpThreshold {
                flickActive = true
                return .showPopup(label: flick, isFlick: true)
            } else if flickActive && dy > -config.flickCancelThreshold {
                flickActive = false
                return .showPopup(label: primary, isFlick: false)
            }
            return .none

        case let .directionalCharacter(_, options):
            guard directionalActive else { return .none }
            let adx = x - directionalAnchorX
            let ady = y - directionalAnchorY
            let dist = hypot(adx, ady)
            let nextDirection: DirectionalLongPressDirection?
            if selectedDirection == nil {
                if dist >= config.directionalSelectThreshold {
                    nextDirection = resolveDirection(dx: adx, dy: ady, allowDown: options.down != nil)
                } else {
                    nextDirection = nil
                }
            } else {
                if dist <= config.directionalCancelThreshold {
                    nextDirection = nil
                } else {
                    nextDirection = resolveDirection(dx: adx, dy: ady, allowDown: options.down != nil)
                }
            }
            guard nextDirection != selectedDirection else { return .none }
            selectedDirection = nextDirection
            return .showDirectionalPopup(options: options, selected: nextDirection)

        case .space:
            guard trackpadEnabled else { return .none }
            if !didMoveCursor {
                // Measure the first step from the edge of the activation zone so
                // a small drift and return cannot move the cursor backwards.
                let threshold = config.spaceTrackpadActivationDistance
                guard abs(dx) >= threshold else { return .none }
                trackpadActive = true
                lastTrackpadX = startX + (dx < 0 ? -threshold : threshold)
            }
            let steps = Int((x - lastTrackpadX) / config.spaceTrackpadStepPoints)
            guard steps != 0 else { return .none }
            lastTrackpadX = didMoveCursor ? lastTrackpadX + Double(steps) * config.spaceTrackpadStepPoints : x
            didMoveCursor = true
            return .moveCursor(delta: steps)

        case .delete:
            if !deleteSwipeTriggered && dx <= -config.deleteSwipeLeftThreshold {
                deleteSwipeTriggered = true
                return .deleteClearAll
            }
            return .none

        case .custom:
            return .none
        }
    }

    public func retargetLetter(to kind: KeyGestureKind, x: Double, y: Double) -> TouchGestureEvent {
        guard case .character = activeKind, case .character = kind, !flickActive,
              hypot(x - startX, y - startY) >= 9 else { return .none }
        return begin(kind: kind, x: x, y: y)
    }

    public func end(cancelled: Bool = false) -> TouchGestureEvent {
        defer { reset() }
        guard !cancelled, let kind = activeKind else { return .none }

        switch kind {
        case let .character(_, flickUp):
            if flickActive, let flick = flickUp {
                return .commitFlick(flick)
            }
            return .commitPrimary
        case let .directionalCharacter(_, options):
            if directionalActive {
                if let dir = selectedDirection, let value = options.value(for: dir) {
                    return .commitDirectional(value)
                }
                return .none
            }
            return .commitPrimary
        case .space:
            // Slight thumb drift can arm the trackpad without actually moving the cursor.
            return didMoveCursor ? .none : .commitPrimary
        case .delete:
            return deleteSwipeTriggered ? .none : .deleteSingle
        case .custom:
            return .commitPrimary
        }
    }

    public var isDeleteSwipeTriggered: Bool { deleteSwipeTriggered }
    public var isTrackpadActive: Bool { trackpadActive }
    public var isFlickActive: Bool { flickActive }
    public var isDirectionalLongPressActive: Bool { directionalActive }
    public var currentDirectionalSelection: DirectionalLongPressDirection? { selectedDirection }

    public func reset() {
        activeKind = nil
        flickActive = false
        directionalActive = false
        selectedDirection = nil
        trackpadActive = false
        didMoveCursor = false
        deleteSwipeTriggered = false
    }

    private func resolveDirection(dx: Double, dy: Double, allowDown: Bool) -> DirectionalLongPressDirection? {
        if abs(dx) >= abs(dy) {
            return dx < 0 ? .left : .right
        }
        if dy < 0 {
            return .up
        }
        return allowDown ? .down : nil
    }

    /// Accelerated delete repeat interval based on continuous hold duration (seconds).
    public static func deleteRepeatInterval(heldDuration: TimeInterval) -> TimeInterval {
        if heldDuration < 0.8 { return 0.11 }
        if heldDuration < 1.8 { return 0.065 }
        return 0.035
    }

    /// Linearly accelerating deletion rate (characters per second) for committed text
    /// during continuous long-press backspace, driven by display-synced frame steps.
    /// `repeatElapsed` is the seconds elapsed since continuous repeat began.
    public static func committedDeleteRate(repeatElapsed: TimeInterval) -> Double {
        let minRate = 10.0
        let maxRate = 34.0
        let rampDuration = 1.6
        let progress = min(max(repeatElapsed, 0.0), rampDuration) / rampDuration
        return minRate + (maxRate - minRate) * progress
    }
}
