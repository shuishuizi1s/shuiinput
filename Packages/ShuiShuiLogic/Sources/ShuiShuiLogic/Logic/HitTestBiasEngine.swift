import Foundation

public struct KeyHitRect: Equatable, Sendable {
    public let id: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(id: String, x: Double, y: Double, width: Double, height: Double) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func contains(px: Double, py: Double, horizontalPadding: Double = 0, verticalPadding: Double = 0) -> Bool {
        px >= (minX - horizontalPadding) &&
        px <= (maxX + horizontalPadding) &&
        py >= (minY - verticalPadding) &&
        py <= (maxY + verticalPadding)
    }

    public func distanceSquaredToEdge(px: Double, py: Double) -> Double {
        let clampedX = min(max(px, minX), maxX)
        let clampedY = min(max(py, minY), maxY)
        let dx = px - clampedX
        let dy = py - clampedY
        return dx * dx + dy * dy
    }
}

/// Eliminates dead zones between keys and gently biases hit-testing toward likely next keys.
public struct HitTestBiasEngine: Sendable {
    public let maxSnapDistance: Double
    public let biasBonusDistance: Double

    public init(maxSnapDistance: Double = 14.0, biasBonusDistance: Double = 3.0) {
        self.maxSnapDistance = maxSnapDistance
        self.biasBonusDistance = biasBonusDistance
    }

    public func resolveKeyID(
        atX px: Double,
        y py: Double,
        in rects: [KeyHitRect],
        preferredKeyIDs: Set<String> = []
    ) -> String? {
        guard !rects.isEmpty else { return nil }

        // 1. Direct containment check with slight horizontal expansion for preferred keys.
        for rect in rects where preferredKeyIDs.contains(rect.id) {
            if rect.contains(px: px, py: py, horizontalPadding: biasBonusDistance) {
                return rect.id
            }
        }
        for rect in rects {
            if rect.contains(px: px, py: py) {
                return rect.id
            }
        }

        // 2. Gap snap: pick nearest key within maxSnapDistance.
        var bestID: String?
        var bestScore = maxSnapDistance * maxSnapDistance

        for rect in rects {
            var distSq = rect.distanceSquaredToEdge(px: px, py: py)
            if preferredKeyIDs.contains(rect.id) {
                distSq = max(0, distSq - biasBonusDistance * biasBonusDistance)
            }
            if distSq <= bestScore {
                bestScore = distSq
                bestID = rect.id
            }
        }
        return bestID
    }
}

public extension HitTestBiasEngine {
    /// Keep the highlighted key through finger jitter and gaps. Only an intentional
    /// slide into the interior of a letter can change a pending letter tap.
    func slideTarget(from currentID: String, atX x: Double, y: Double, in rects: [KeyHitRect]) -> String? {
        guard currentID.hasPrefix("qwerty.") else { return nil }
        return rects.first {
            $0.id != currentID && $0.id.hasPrefix("qwerty.") &&
            $0.contains(px: x, py: y, horizontalPadding: -4, verticalPadding: -4)
        }?.id
    }
}
