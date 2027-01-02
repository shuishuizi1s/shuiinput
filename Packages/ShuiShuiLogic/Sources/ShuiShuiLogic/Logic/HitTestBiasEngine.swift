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

        // 1. Core interior hit: a deliberate tap inside any key's inset core always stays
        //    loyal to that physical key and can never be stolen by a preferred neighbor.
        for rect in rects {
            let insetX = min(2.0, rect.width * 0.2)
            let insetY = min(2.0, rect.height * 0.2)
            if rect.contains(px: px, py: py, horizontalPadding: -insetX, verticalPadding: -insetY) {
                return rect.id
            }
        }

        // 2. Outer rim & inter-key gap resolution: compare all keys fairly using
        //    thumb-compensated distance, gentle preferred bonus, and guarded key penalty.
        let adjustedY = py - verticalThumbBias
        var bestID: String?
        var bestScore = Double.infinity
        var bestWasDirectHit = false

        for rect in rects {
            let rawDist = sqrt(rect.distanceSquaredToEdge(px: px, py: adjustedY))
            let directHit = rect.contains(px: px, py: py)
            guard directHit || rawDist <= maxSnapDistance else { continue }

            let effectiveDist: Double
            if preferredKeyIDs.contains(rect.id) {
                effectiveDist = rawDist - biasBonusDistance
            } else if guardedKeyIDs.contains(rect.id) {
                effectiveDist = rawDist + guardPenaltyDistance
            } else {
                effectiveDist = rawDist
            }

            if effectiveDist < bestScore - 1e-9
                || (abs(effectiveDist - bestScore) <= 1e-9 && directHit && !bestWasDirectHit)
            {
                bestScore = effectiveDist
                bestID = rect.id
                bestWasDirectHit = directHit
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
