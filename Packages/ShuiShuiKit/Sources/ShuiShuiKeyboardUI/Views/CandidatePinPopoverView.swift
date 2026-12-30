import UIKit
import ShuiShuiLogic

/// Compact floating capsule popover shown on candidate long-press to pin or unpin a word's frequency.
@MainActor
final class CandidatePinPopoverView: UIView {
    private let scrimButton = UIControl()
    private let pillButton = UIButton(type: .system)
    private var sourceRect: CGRect = .zero
    private var onAction: (() -> Void)?
    private var onDismiss: (() -> Void)?

    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        scrimButton.addTarget(self, action: #selector(handleScrimTap), for: .touchUpInside)
        addSubview(scrimButton)

        pillButton.layer.cornerCurve = .continuous
        pillButton.layer.shadowColor = UIColor.black.cgColor
        pillButton.layer.shadowOffset = CGSize(width: 0, height: 6)
        pillButton.layer.shadowRadius = 14
        pillButton.layer.shadowOpacity = 0.22
        pillButton.addTarget(self, action: #selector(handleActionTap), for: .touchUpInside)
        addSubview(pillButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present(
        candidateText: String,
        isPinned: Bool,
        from sourceRect: CGRect,
        theme: KeyboardThemeTokens,
        onAction: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.sourceRect = sourceRect
        self.onAction = onAction
        self.onDismiss = onDismiss

        scrimButton.backgroundColor = theme.isDark
            ? UIColor.black.withAlphaComponent(0.24)
            : UIColor.black.withAlphaComponent(0.10)

        let title = isPinned ? "删除固定「\(candidateText)」" : "固定词频「\(candidateText)」"
        let symbolName = isPinned ? "pin.slash.fill" : "pin.fill"
        let tint: UIColor = isPinned ? .systemRed : UIColor(theme.accentBackground)

        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: symbolName, withConfiguration: Self.symbolConfig)
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        config.baseForegroundColor = tint
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
            return out
        }
        pillButton.configuration = config
        pillButton.accessibilityLabel = title

        pillButton.backgroundColor = theme.isDark
            ? UIColor(white: 0.19, alpha: 0.98)
            : UIColor(white: 0.99, alpha: 0.98)
        pillButton.layer.borderWidth = 1.0 / max(1.0, traitCollection.displayScale)
        pillButton.layer.borderColor = (theme.isDark
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor.black.withAlphaComponent(0.10)).cgColor

        setNeedsLayout()
        layoutIfNeeded()

        pillButton.alpha = 0
        pillButton.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        scrimButton.alpha = 0
        UIView.animate(
            withDuration: 0.16,
            delay: 0,
            usingSpringWithDamping: 0.86,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .curveEaseOut]
        ) {
            self.scrimButton.alpha = 1
            self.pillButton.alpha = 1
            self.pillButton.transform = .identity
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrimButton.frame = bounds
        guard bounds.width > 20, bounds.height > 20 else { return }

        let maxW = max(120, bounds.width - 20)
        let fitting = pillButton.sizeThatFits(CGSize(width: maxW, height: 44))
        let pillW = min(maxW, ceil(fitting.width))
        let pillH = max(36, ceil(fitting.height))

        let marginX: CGFloat = 10
        let idealX = sourceRect.midX - pillW * 0.5
        let clampedX = min(max(marginX, idealX), bounds.width - pillW - marginX)

        let gap: CGFloat = 6
        let belowY = sourceRect.maxY + gap
        let aboveY = sourceRect.minY - pillH - gap
        let resolvedY: CGFloat
        if belowY + pillH <= bounds.height - 8 {
            resolvedY = belowY
        } else if aboveY >= 6 {
            resolvedY = aboveY
        } else {
            resolvedY = max(6, min(bounds.height - pillH - 6, belowY))
        }

        pillButton.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        pillButton.center = CGPoint(x: clampedX + pillW * 0.5, y: resolvedY + pillH * 0.5)
        pillButton.layer.cornerRadius = pillH * 0.5
    }

    @objc private func handleActionTap() {
        let action = onAction
        onAction = nil
        onDismiss = nil
        action?()
    }

    @objc private func handleScrimTap() {
        let dismiss = onDismiss
        onAction = nil
        onDismiss = nil
        dismiss?()
    }
}
