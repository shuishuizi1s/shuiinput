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

/// Eliminates dead zones between keys, gently biases hit-testing toward likely next keys,
/// compensates for downward thumb bias, and guards high-risk function keys from accidental taps.
public struct HitTestBiasEngine: Sendable {
    public let maxSnapDistance: Double
    public let biasBonusDistance: Double
    public let guardPenaltyDistance: Double

    public init(
        maxSnapDistance: Double = 14.0,
        biasBonusDistance: Double = 3.0,
        guardPenaltyDistance: Double = 4.0
    ) {
        self.maxSnapDistance = maxSnapDistance
        self.biasBonusDistance = biasBonusDistance
        self.guardPenaltyDistance = guardPenaltyDistance
    }

    public func resolveKeyID(
        atX px: Double,
        y py: Double,
        in rects: [KeyHitRect],
        preferredKeyIDs: Set<String> = [],
        guardedKeyIDs: Set<String> = [],
        verticalThumbBias: Double = 0.0
    ) -> String? {
        guard !rects.isEmpty else { return nil }

        let verticalBonus = biasBonusDistance * 0.5
        let adjustedY = py - verticalThumbBias

        // 1. Direct containment check with slight 2D expansion for preferred next keys.
        if !preferredKeyIDs.isEmpty {
            for rect in rects where preferredKeyIDs.contains(rect.id) {
                if rect.contains(px: px, py: adjustedY, horizontalPadding: biasBonusDistance, verticalPadding: verticalBonus) {
                    return rect.id
                }
            }
        }

        // 2. Direct containment on the raw touch point (preserving exact geometric hit targets).
        for rect in rects {
            if rect.contains(px: px, py: py) {
                return rect.id
            }
        }

        // 3. Gap snap: pick nearest key within maxSnapDistance using thumb-compensated Y,
        // applying a distance bonus to preferred keys and a penalty to guarded function keys.
        var bestID: String?
        var bestScore = maxSnapDistance * maxSnapDistance

        for rect in rects {
            var dist = sqrt(rect.distanceSquaredToEdge(px: px, py: adjustedY))
            if preferredKeyIDs.contains(rect.id) {
                dist = max(0, dist - biasBonusDistance)
            } else if guardedKeyIDs.contains(rect.id) {
                dist += guardPenaltyDistance
            }
            let score = dist * dist
            if score <= bestScore {
                bestScore = score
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
