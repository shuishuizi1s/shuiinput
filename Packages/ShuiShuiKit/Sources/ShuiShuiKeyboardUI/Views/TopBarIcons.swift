import UIKit

enum TopBarIconKind: Hashable {
    case clipboard
    case phrases
    case settings
    case dismiss
}

/// Pure CoreGraphics vector renderer for minimalist hollow-outline toolbar icons (24×24 coordinate space).
@MainActor
enum TopBarIcons {
    private struct CacheKey: Hashable {
        let kind: TopBarIconKind
        let active: Bool
        let sizeBucket: Int
    }

    private static var cache: [CacheKey: UIImage] = [:]

    static func image(for kind: TopBarIconKind, active: Bool, pointSize: CGFloat) -> UIImage {
        let key = CacheKey(
            kind: kind,
            active: active,
            sizeBucket: Int((pointSize * 2).rounded())
        )
        if let cached = cache[key] {
            return cached
        }

        let size = CGSize(width: pointSize, height: pointSize)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.preferredRange = .standard

        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let ctx = rendererContext.cgContext
            let scale = pointSize / 24.0
            ctx.scaleBy(x: scale, y: scale)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setFillColor(UIColor.black.cgColor)

            switch kind {
            case .clipboard:
                drawClipboard(in: ctx, active: active)
            case .phrases:
                drawPhrases(in: ctx, active: active)
            case .settings:
                drawSettings(in: ctx, active: active)
            case .dismiss:
                drawDismiss(in: ctx)
            }
        }

        let template = rendered.withRenderingMode(.alwaysTemplate)
        cache[key] = template
        return template
    }

    // MARK: - Clipboard

    private static func drawClipboard(in ctx: CGContext, active: Bool) {
        if active {
            let board = UIBezierPath(
                roundedRect: CGRect(x: 5.2, y: 5.4, width: 13.6, height: 14.8),
                cornerRadius: 2.3
            )
            ctx.addPath(board.cgPath)
            ctx.fillPath()

            // Crisp negative-space notch separating clip from board
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            let notch = UIBezierPath(
                roundedRect: CGRect(x: 7.7, y: 3.5, width: 8.6, height: 4.65),
                cornerRadius: 1.45
            )
            ctx.addPath(notch.cgPath)
            ctx.fillPath()
            ctx.restoreGState()

            let clip = UIBezierPath(
                roundedRect: CGRect(x: 8.8, y: 3.5, width: 6.4, height: 3.1),
                cornerRadius: 1.15
            )
            ctx.addPath(clip.cgPath)
            ctx.fillPath()
            return
        }

        // Open-top rounded frame broken cleanly at the clip edges
        let r: CGFloat = 2.1
        let frame = UIBezierPath()
        frame.move(to: CGPoint(x: 9.1, y: 5.4))
        frame.addLine(to: CGPoint(x: 5.4 + r, y: 5.4))
        frame.addArc(
            withCenter: CGPoint(x: 5.4 + r, y: 5.4 + r),
            radius: r,
            startAngle: -.pi / 2,
            endAngle: .pi,
            clockwise: false
        )
        frame.addLine(to: CGPoint(x: 5.4, y: 20.0 - r))
        frame.addArc(
            withCenter: CGPoint(x: 5.4 + r, y: 20.0 - r),
            radius: r,
            startAngle: .pi,
            endAngle: .pi / 2,
            clockwise: false
        )
        frame.addLine(to: CGPoint(x: 18.6 - r, y: 20.0))
        frame.addArc(
            withCenter: CGPoint(x: 18.6 - r, y: 20.0 - r),
            radius: r,
            startAngle: .pi / 2,
            endAngle: 0,
            clockwise: false
        )
        frame.addLine(to: CGPoint(x: 18.6, y: 5.4 + r))
        frame.addArc(
            withCenter: CGPoint(x: 18.6 - r, y: 5.4 + r),
            radius: r,
            startAngle: 0,
            endAngle: -.pi / 2,
            clockwise: false
        )
        frame.addLine(to: CGPoint(x: 14.9, y: 5.4))

        let clip = UIBezierPath(
            roundedRect: CGRect(x: 9.1, y: 3.8, width: 5.8, height: 2.8),
            cornerRadius: 0.95
        )

        ctx.setLineWidth(1.75)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(frame.cgPath)
        ctx.addPath(clip.cgPath)
        ctx.strokePath()
    }

    // MARK: - Phrases

    private static func drawPhrases(in ctx: CGContext, active: Bool) {
        let bubble = UIBezierPath()
        let left: CGFloat = active ? 4.8 : 5.0
        let right: CGFloat = active ? 19.2 : 19.0
        let top: CGFloat = active ? 4.9 : 5.1
        let bottom: CGFloat = active ? 16.2 : 15.8
        let r: CGFloat = active ? 2.5 : 2.3
        let tailX: CGFloat = active ? 7.75 : 7.91
        let tailRightX: CGFloat = active ? 12.05 : 11.75
        let tailTipY: CGFloat = active ? 18.88 : 18.35

        bubble.move(to: CGPoint(x: left + r, y: top))
        bubble.addLine(to: CGPoint(x: right - r, y: top))
        bubble.addArc(
            withCenter: CGPoint(x: right - r, y: top + r),
            radius: r,
            startAngle: -.pi / 2,
            endAngle: 0,
            clockwise: true
        )
        bubble.addLine(to: CGPoint(x: right, y: bottom - r))
        bubble.addArc(
            withCenter: CGPoint(x: right - r, y: bottom - r),
            radius: r,
            startAngle: 0,
            endAngle: .pi / 2,
            clockwise: true
        )
        bubble.addLine(to: CGPoint(x: tailRightX, y: bottom))
        bubble.addLine(to: CGPoint(x: tailX + 0.72, y: tailTipY))
        bubble.addQuadCurve(
            to: CGPoint(x: tailX, y: tailTipY - 0.52),
            controlPoint: CGPoint(x: tailX, y: tailTipY + 0.35)
        )
        bubble.addLine(to: CGPoint(x: tailX, y: bottom))
        bubble.addLine(to: CGPoint(x: left + r, y: bottom))
        bubble.addArc(
            withCenter: CGPoint(x: left + r, y: bottom - r),
            radius: r,
            startAngle: .pi / 2,
            endAngle: .pi,
            clockwise: true
        )
        bubble.addLine(to: CGPoint(x: left, y: top + r))
        bubble.addArc(
            withCenter: CGPoint(x: left + r, y: top + r),
            radius: r,
            startAngle: .pi,
            endAngle: -.pi / 2,
            clockwise: true
        )
        bubble.close()

        ctx.addPath(bubble.cgPath)
        if active {
            ctx.fillPath()
        } else {
            ctx.setLineWidth(1.75)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }

    // MARK: - Settings (8-fold symmetric smooth gear)

    private static func buildSmoothGearPath(
        cx: CGFloat = 12,
        cy: CGFloat = 12,
        rOut: CGFloat = 8.15,
        rIn: CGFloat = 5.65,
        teeth: Int = 8
    ) -> UIBezierPath {
        let path = UIBezierPath()
        let step = (CGFloat.pi * 2) / CGFloat(teeth)
        let tipHalf = step * 0.135
        let valHalf = step * 0.155
        let midR = (rOut + rIn) * 0.5

        func polar(_ r: CGFloat, _ a: CGFloat) -> CGPoint {
            CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
        }

        for i in 0..<teeth {
            let a0 = CGFloat(i) * step - .pi / 2
            let aNext = CGFloat(i + 1) * step - .pi / 2
            let aVal = a0 + step * 0.5

            let tL = polar(rOut, a0 - tipHalf)
            let tC = polar(rOut + 0.18, a0)
            let tR = polar(rOut, a0 + tipHalf)

            let s1 = polar(midR, a0 + step * 0.25)
            let vL = polar(rIn, aVal - valHalf)
            let vC = polar(rIn - 0.12, aVal)
            let vR = polar(rIn, aVal + valHalf)
            let s2 = polar(midR, a0 + step * 0.75)
            let nextTL = polar(rOut, aNext - tipHalf)

            if i == 0 {
                path.move(to: tL)
            }
            path.addQuadCurve(to: tR, controlPoint: tC)
            path.addQuadCurve(to: s1, controlPoint: polar(rOut - 0.35, a0 + step * 0.22))
            path.addQuadCurve(to: vL, controlPoint: polar(rIn + 0.35, aVal - step * 0.22))
            path.addQuadCurve(to: vR, controlPoint: vC)
            path.addQuadCurve(to: s2, controlPoint: polar(rIn + 0.35, aVal + step * 0.22))
            path.addQuadCurve(to: nextTL, controlPoint: polar(rOut - 0.35, aNext - step * 0.22))
        }
        path.close()
        return path
    }

    private static func drawSettings(in ctx: CGContext, active: Bool) {
        let gear = buildSmoothGearPath()
        if active {
            let holeRadius: CGFloat = 2.75
            let hole = UIBezierPath(
                ovalIn: CGRect(
                    x: 12 - holeRadius,
                    y: 12 - holeRadius,
                    width: holeRadius * 2,
                    height: holeRadius * 2
                )
            )
            ctx.addPath(gear.cgPath)
            ctx.addPath(hole.cgPath)
            ctx.fillPath(using: .evenOdd)
            return
        }

        let holeRadius: CGFloat = 2.65
        let hole = UIBezierPath(
            ovalIn: CGRect(
                x: 12 - holeRadius,
                y: 12 - holeRadius,
                width: holeRadius * 2,
                height: holeRadius * 2
            )
        )
        ctx.setLineWidth(1.65)
        ctx.setLineJoin(.round)
        ctx.addPath(gear.cgPath)
        ctx.addPath(hole.cgPath)
        ctx.strokePath()
    }

    // MARK: - Dismiss Keyboard

    private static func drawDismiss(in ctx: CGContext) {
        let body = UIBezierPath(
            roundedRect: CGRect(x: 4.6, y: 5.1, width: 14.8, height: 9.4),
            cornerRadius: 2.2
        )
        let chevron = UIBezierPath()
        chevron.move(to: CGPoint(x: 9.6, y: 17.5))
        chevron.addLine(to: CGPoint(x: 12.0, y: 19.7))
        chevron.addLine(to: CGPoint(x: 14.4, y: 17.5))

        ctx.setLineWidth(1.75)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(body.cgPath)
        ctx.addPath(chevron.cgPath)
        ctx.strokePath()
    }
}
