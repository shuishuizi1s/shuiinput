import UIKit
import ShuiShuiLogic

/// Vertical scrollable candidate pinyin column replacing Col 0 in T9 mode while composing.
/// Backed by GlassSurfaceView matching T9's exact outer corner radius, with concentric inset selection pills.
@MainActor
public final class T9PinyinSidebarView: UIView {
    public var onSelectSyllable: ((T9SyllableCandidate) -> Void)?

    private let glassView = GlassSurfaceView()
    private let scrollView = SidebarScrollView()
    private let stackView = UIStackView()
    private var candidates: [T9SyllableCandidate] = []
    private var currentTheme: KeyboardThemeTokens = .light

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerCurve = .continuous

        addSubview(glassView)

        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.layer.cornerCurve = .continuous
        scrollView.clipsToBounds = true
        addSubview(scrollView)

        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.distribution = .fill
        stackView.spacing = 0
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stackView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        scrollView.frame = bounds
    }

    public func update(candidates: [T9SyllableCandidate], theme: KeyboardThemeTokens) {
        let changed = (self.candidates != candidates)
        let themeChanged = (self.currentTheme != theme)
        self.candidates = candidates
        self.currentTheme = theme

        let radius = CGFloat(theme.t9CornerRadius)
        layer.cornerRadius = radius
        scrollView.layer.cornerRadius = radius
        glassView.apply(
            style: .function,
            theme: theme,
            cornerRadius: radius,
            gridEdges: theme.isSeamlessGrid ? [.right, .bottom] : []
        )

        if changed {
            rebuildItems()
            scrollView.setContentOffset(.zero, animated: false)
        } else if themeChanged {
            restyleItems()
        } else {
            restyleItems()
        }
    }

    private func rebuildItems() {
        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let inset = CGFloat(currentTheme.sidebarInset)
        let itemHeight: CGFloat = 42
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairline = 1.0 / scale

        for (idx, candidate) in candidates.enumerated() {
            let row = UIView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: itemHeight).isActive = true

            let pill = UIView()
            pill.tag = 777
            pill.isUserInteractionEnabled = false
            pill.layer.cornerCurve = .continuous
            pill.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(pill)

            let button = UIButton(type: .system)
            button.tag = idx
            button.setTitle(candidate.pinyin, for: .normal)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.titleLabel?.lineBreakMode = .byClipping
            button.translatesAutoresizingMaskIntoConstraints = false
            button.addTarget(self, action: #selector(handleButtonTap(_:)), for: .touchUpInside)
            row.addSubview(button)

            NSLayoutConstraint.activate([
                pill.topAnchor.constraint(equalTo: row.topAnchor, constant: inset * 0.65),
                pill.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -inset * 0.65),
                pill.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
                pill.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -inset),

                button.topAnchor.constraint(equalTo: row.topAnchor),
                button.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                button.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            ])

            if idx < candidates.count - 1 {
                let divider = UIView()
                divider.tag = 999
                divider.isUserInteractionEnabled = false
                divider.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(divider)
                NSLayoutConstraint.activate([
                    divider.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                    divider.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
                    divider.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    divider.heightAnchor.constraint(equalToConstant: hairline),
                ])
            }

            stackView.addArrangedSubview(row)
        }

        restyleItems()
    }

    private func restyleItems() {
        let pillRadius = CGFloat(currentTheme.sidebarPillCornerRadius)
        for (idx, row) in stackView.arrangedSubviews.enumerated() {
            guard candidates.indices.contains(idx) else { continue }
            let candidate = candidates[idx]
            let pill = row.viewWithTag(777)
            pill?.layer.cornerRadius = pillRadius

            if let button = row.subviews.first(where: { $0 is UIButton }) as? UIButton {
                if candidate.isSelected {
                    button.titleLabel?.font = .systemFont(ofSize: 15.5, weight: .semibold)
                    button.setTitleColor(UIColor(currentTheme.accentBackground), for: .normal)
                    pill?.backgroundColor = UIColor(currentTheme.accentBackground).withAlphaComponent(currentTheme.isDark ? 0.22 : 0.14)
                } else {
                    button.titleLabel?.font = .systemFont(ofSize: 15.5, weight: .regular)
                    button.setTitleColor(UIColor(currentTheme.primaryText), for: .normal)
                    pill?.backgroundColor = .clear
                }
            }
            if let divider = row.viewWithTag(999) {
                let nextSelected = candidates.indices.contains(idx + 1) && candidates[idx + 1].isSelected
                divider.isHidden = candidate.isSelected || nextSelected
                divider.backgroundColor = UIColor(currentTheme.hairlineDivider)
            }
        }
    }

    @objc private func handleButtonTap(_ sender: UIButton) {
        guard candidates.indices.contains(sender.tag) else { return }
        onSelectSyllable?(candidates[sender.tag])
    }
}

@MainActor
private final class SidebarScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDecelerating, event?.type == .touches, bounds.contains(point) {
            if #available(iOS 17.4, *) {
                stopScrollingAndZooming()
            } else {
                setContentOffset(contentOffset, animated: false)
            }
        }
        return super.hitTest(point, with: event)
    }
}
