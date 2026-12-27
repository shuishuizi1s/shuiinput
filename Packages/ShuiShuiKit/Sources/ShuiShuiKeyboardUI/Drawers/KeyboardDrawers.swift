import UIKit
import Combine
import ShuiShuiLogic

@MainActor
public protocol KeyboardDrawerDelegate: AnyObject {
    func drawerDidInsertText(_ text: String)
    func drawerDidDeleteSingle()
    func drawerDidTapSpace()
    func drawerDidTapReturn()
    func drawerDidSelectCandidate(at index: Int)
    func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate)
    func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate]
    func drawerDidClearClipboard()
    func drawerDidClose()
    func drawerDidUpdatePreferences()
}

// MARK: - Multi-Row Candidate Drawer

@MainActor
public final class CandidateDrawerView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public weak var delegate: KeyboardDrawerDelegate?

    var acceptsSuggestions: Bool {
        !collectionView.isTracking && !collectionView.isDecelerating && collectionView.contentOffset.y <= 0
    }

    private static let candidateFont = UIFont.systemFont(ofSize: 20, weight: .semibold)
    private var candidates: [Candidate] = []
    private var pinyinCandidates: [T9SyllableCandidate] = []
    private var theme: KeyboardThemeTokens = .light
    private let pinyinSidebar = T9PinyinSidebarView()
    private let collectionView: UICollectionView
    private let haptic = HapticController()
    public var hapticsEnabled: Bool = true
    public var soundEnabled: Bool = false
    public var hasFullAccess: Bool = false

    public override init(frame: CGRect) {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        self.collectionView = SnapGridCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)

        pinyinSidebar.isHidden = true
        pinyinSidebar.onSelectSyllable = { [weak self] candidate in
            guard let self else { return }
            self.haptic.triggerKeyTap(
                hapticsEnabled: self.hapticsEnabled,
                soundEnabled: self.soundEnabled,
                kind: .character,
                hasFullAccess: self.hasFullAccess
            )
            self.delegate?.drawerDidSelectT9Syllable(candidate)
        }
        addSubview(pinyinSidebar)

        collectionView.backgroundColor = .clear
        collectionView.delaysContentTouches = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(GridTextCell.self, forCellWithReuseIdentifier: GridTextCell.reuseID)
        addSubview(collectionView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            haptic.attach(to: self)
            haptic.prepare()
        }
    }

    private var shouldShowPinyinSidebar: Bool {
        !pinyinCandidates.isEmpty
    }

    public func update(
        candidates: [Candidate],
        pinyinCandidates: [T9SyllableCandidate] = [],
        theme: KeyboardThemeTokens
    ) {
        let sidebarVisibilityChanged = (self.pinyinCandidates.isEmpty != pinyinCandidates.isEmpty)
        let wasSeamless = self.theme.isSeamlessGrid
        self.candidates = candidates
        self.pinyinCandidates = pinyinCandidates
        self.theme = theme

        if let flow = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            if flow.minimumInteritemSpacing != 0 || flow.minimumLineSpacing != 0 {
                flow.minimumInteritemSpacing = 0
                flow.minimumLineSpacing = 0
                flow.invalidateLayout()
            }
        }
        collectionView.backgroundColor = theme.isSeamlessGrid ? UIColor(theme.keyBackground) : .clear

        pinyinSidebar.isHidden = !shouldShowPinyinSidebar
        if shouldShowPinyinSidebar {
            pinyinSidebar.update(candidates: pinyinCandidates, theme: theme)
        }
        if sidebarVisibilityChanged || wasSeamless != theme.isSeamlessGrid {
            setNeedsLayout()
        }
        collectionView.reloadData()
        if !candidates.isEmpty {
            collectionView.setContentOffset(.zero, animated: false)
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let totalW = bounds.width
        let totalH = bounds.height
        guard totalW > 20, totalH > 20 else { return }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0

        if shouldShowPinyinSidebar {
            let grid = KeyboardGrid(size: bounds.size, scale: scale, gap: theme.isSeamlessGrid ? 0 : KeyboardGrid.gap)
            pinyinSidebar.frame = grid.frame(row: 0, col: 0, rowSpan: 4)
            collectionView.frame = grid.frame(row: 0, col: 1, rowSpan: 4, colSpan: 4)
        } else {
            pinyinSidebar.frame = .zero
            collectionView.frame = bounds
        }
        collectionView.collectionViewLayout.invalidateLayout()
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if shouldShowPinyinSidebar, !pinyinSidebar.isHidden {
            let splitX = (pinyinSidebar.frame.maxX + collectionView.frame.minX) * 0.5
            if point.x < splitX {
                let clamped = CGPoint(
                    x: min(max(point.x, pinyinSidebar.frame.minX), max(pinyinSidebar.frame.minX, pinyinSidebar.frame.maxX - 0.5)),
                    y: min(max(point.y, pinyinSidebar.frame.minY), max(pinyinSidebar.frame.minY, pinyinSidebar.frame.maxY - 0.5))
                )
                return pinyinSidebar.hitTest(pinyinSidebar.convert(clamped, from: self), with: event)
            }
        }
        let clamped = CGPoint(
            x: min(max(point.x, collectionView.frame.minX), max(collectionView.frame.minX, collectionView.frame.maxX - 0.5)),
            y: min(max(point.y, collectionView.frame.minY), max(collectionView.frame.minY, collectionView.frame.maxY - 0.5))
        )
        return collectionView.hitTest(collectionView.convert(clamped, from: self), with: event)
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GridTextCell.reuseID, for: indexPath) as? GridTextCell else {
            return UICollectionViewCell()
        }
        cell.configure(
            text: candidates[indexPath.item].text,
            font: Self.candidateFont,
            theme: theme,
            cellInset: theme.isSeamlessGrid ? 0 : 3
        )
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let cols: CGFloat = shouldShowPinyinSidebar ? 4 : 5
        let w = floor(collectionView.bounds.width / cols)
        let text = candidates[indexPath.item].text as NSString
        let width = ceil(text.size(withAttributes: [.font: Self.candidateFont]).width) + 18
        return CGSize(width: min(collectionView.bounds.width, max(w, width)), height: 44)
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard candidates.indices.contains(indexPath.item) else { return }
        delegate?.drawerDidSelectCandidate(at: candidates[indexPath.item].index)
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offsetY = scrollView.contentOffset.y
        let contentH = scrollView.contentSize.height
        if contentH > 0 && offsetY + scrollView.bounds.height > contentH - 44 {
            // Virtual suggestions do not consume Rime indices.
            // A corrected candidate can move from the end of the page to the front.
            let offset = max(0, (candidates.lazy.map(\.index).max() ?? -1) + 1)
            if let more = delegate?.drawerDidRequestMoreCandidates(currentCount: offset), !more.isEmpty {
                candidates.append(contentsOf: more)
                collectionView.reloadData()
            }
        }
    }
}

// MARK: - 9-Key Number Pad Drawer (Unified with T9 KeyCapView & Gestures)

@MainActor
public final class NumberPadDrawerView: BaseTouchKeyboardView {
    public weak var delegate: KeyboardDrawerDelegate?
    private let cells = LayoutDefinitions.numberPadCells
    private var isComposing: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        for cell in cells {
            let cap = KeyCapView(id: cell.id)
            addSubview(cap)
            keyViews[cell.id] = cap
        }
        refreshKeys()
    }

    public func apply(theme: KeyboardThemeTokens, isComposing: Bool = false) {
        let themeChanged = self.currentTheme != theme
        self.currentTheme = theme
        self.isComposing = isComposing
        refreshKeys()
        if themeChanged { setNeedsLayout() }
    }

    private func refreshKeys() {
        let radius = CGFloat(currentTheme.t9CornerRadius)
        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            var displayTitle = cell.title
            var fontSize: CGFloat = 20
            var isAccent = false
            var pressedSymbol: String?
            var symbolSize: CGFloat = 19.5
            var symbolWeight: UIImage.SymbolWeight = .regular

            switch cell.action {
            case .close:
                fontSize = 15
            case .openSymbols:
                fontSize = 14.5
            case .space:
                fontSize = 15.5
            case .delete:
                pressedSymbol = "delete.left.fill"
                symbolSize = 19.5
            case .returnKey:
                isAccent = isComposing
                symbolSize = 21
                symbolWeight = .medium
            case .insert(let s) where cell.isFunctionStyle:
                // Use typographically crisp mathematical minus sign visually while inserting "-"
                if s == "-" { displayTitle = "−" }
                fontSize = (s == ".") ? 19.5 : 17.5
            default:
                fontSize = 20
            }

            cap.configure(
                title: displayTitle,
                sfSymbolName: cell.sfSymbolName,
                pressedSfSymbolName: pressedSymbol,
                symbolPointSize: symbolSize,
                symbolWeight: symbolWeight,
                fontSize: fontSize,
                fontWeight: .regular,
                cornerRadius: radius,
                isFunction: cell.isFunctionStyle,
                isAccent: isAccent,
                theme: currentTheme
            )
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 28, bounds.height > 21 else { return }
        let isSeamless = currentTheme.isSeamlessGrid
        let grid = KeyboardGrid(size: bounds.size, scale: resolvedScale, gap: isSeamless ? 0 : KeyboardGrid.gap)
        hitRects.removeAll(keepingCapacity: true)
        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            let rect = grid.frame(row: cell.row, col: cell.col, rowSpan: cell.rowSpan, colSpan: cell.colSpan)
            cap.setLayoutFrame(rect)
            if isSeamless {
                var edges: SeamlessGridEdges = [.bottom]
                if cell.col + cell.colSpan < 5 { edges.insert(.right) }
                cap.seamlessGridEdges = edges
            } else {
                cap.seamlessGridEdges = []
            }
            hitRects.append(KeyHitRect(id: cell.id, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        }
    }

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        guard let cell = cells.first(where: { $0.id == keyID }) else { return .custom }
        switch cell.action {
        case .delete: return .delete
        case .space: return .space
        default: return .custom
        }
    }

    override func executePrimaryAction(for keyID: String) {
        guard let cell = cells.first(where: { $0.id == keyID }) else { return }
        switch cell.action {
        case .close: delegate?.drawerDidClose()
        case .openSymbols: actionDelegate?.layoutDidTapOpenDrawer(.symbols)
        case let .insert(text): delegate?.drawerDidInsertText(text)
        case .delete: delegate?.drawerDidDeleteSingle()
        case .space: delegate?.drawerDidTapSpace()
        case .returnKey: delegate?.drawerDidTapReturn()
        }
    }
}

// MARK: - Symbol Drawer Right Rail (Unified Delete / Space / Return)

@MainActor
private final class SymbolRightRailView: BaseTouchKeyboardView {
    private let deleteID = "sym.del"
    private let spaceID = "sym.space"
    private let returnID = "sym.ret"
    private var isComposing: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        for id in [deleteID, spaceID, returnID] {
            let cap = KeyCapView(id: id)
            addSubview(cap)
            keyViews[id] = cap
        }
        refreshKeys()
    }

    func apply(theme: KeyboardThemeTokens, isComposing: Bool) {
        let themeChanged = self.currentTheme != theme
        self.currentTheme = theme
        self.isComposing = isComposing
        refreshKeys()
        if themeChanged { setNeedsLayout() }
    }

    private func refreshKeys() {
        let radius = CGFloat(currentTheme.t9CornerRadius)
        keyViews[deleteID]?.configure(
            title: nil,
            sfSymbolName: "delete.left",
            pressedSfSymbolName: "delete.left.fill",
            symbolPointSize: 19.5,
            symbolWeight: .regular,
            cornerRadius: radius,
            isFunction: true,
            theme: currentTheme
        )
        keyViews[spaceID]?.configure(
            title: "空格",
            fontSize: 14.5,
            cornerRadius: radius,
            isFunction: true,
            theme: currentTheme
        )
        keyViews[returnID]?.configure(
            title: nil,
            sfSymbolName: "return",
            symbolPointSize: 21,
            symbolWeight: .medium,
            cornerRadius: radius,
            isFunction: true,
            isAccent: isComposing,
            theme: currentTheme
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isSeamless = currentTheme.isSeamlessGrid
        let gap: CGFloat = isSeamless ? 0 : KeyboardGrid.gap
        let w = bounds.width
        let h = bounds.height
        guard w > 10, h > 20 else { return }

        let scale = resolvedScale
        let rowH = (h - gap * 3) / 4
        let delRect = KeyboardThemeResolver.pixelAlign(CGRect(x: 0, y: 0, width: w, height: rowH), scale: scale)
        let spaceRect = KeyboardThemeResolver.pixelAlign(CGRect(x: 0, y: rowH + gap, width: w, height: rowH), scale: scale)
        let retY = (rowH + gap) * 2
        let retH = isSeamless ? (h - retY) : (rowH * 2 + gap)
        let retRect = KeyboardThemeResolver.pixelAlign(CGRect(x: 0, y: retY, width: w, height: retH), scale: scale)

        let edges: SeamlessGridEdges = isSeamless ? [.bottom] : []
        for (id, rect) in [(deleteID, delRect), (spaceID, spaceRect), (returnID, retRect)] {
            if let cap = keyViews[id] {
                cap.setLayoutFrame(rect)
                cap.seamlessGridEdges = edges
            }
        }

        hitRects = [
            KeyHitRect(id: deleteID, x: delRect.minX, y: delRect.minY, width: delRect.width, height: delRect.height),
            KeyHitRect(id: spaceID, x: spaceRect.minX, y: spaceRect.minY, width: spaceRect.width, height: spaceRect.height),
            KeyHitRect(id: returnID, x: retRect.minX, y: retRect.minY, width: retRect.width, height: retRect.height),
        ]
    }

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        switch keyID {
        case deleteID: return .delete
        case spaceID: return .space
        default: return .custom
        }
    }

    override func executePrimaryAction(for keyID: String) {
        switch keyID {
        case deleteID: actionDelegate?.layoutDidDeleteSingle()
        case spaceID: actionDelegate?.layoutDidTapSpace()
        case returnID: actionDelegate?.layoutDidTapReturn()
        default: break
        }
    }

    func triggerModifierFeedback() {
        haptic.triggerKeyTap(
            hapticsEnabled: hapticsEnabled,
            soundEnabled: soundEnabled,
            kind: .modifier,
            hasFullAccess: hasFullAccess
        )
    }
}

// MARK: - Symbol Drawer

@MainActor
public final class SymbolDrawerView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public weak var delegate: KeyboardDrawerDelegate?
    public var actionDelegate: KeyboardLayoutActionDelegate? {
        get { rightRail.actionDelegate }
        set { rightRail.actionDelegate = newValue }
    }

    private let categories: [SymbolCategory]
    private let itemFont: UIFont
    private var selectedCategoryIndex = 0
    private var theme: KeyboardThemeTokens = .light
    private var catButtons: [GlassButton] = []
    private let backButton = GlassButton()
    private let collectionView: UICollectionView
    private let rightRail = SymbolRightRailView()

    public override convenience init(frame: CGRect) {
        self.init(frame: frame, emoji: false)
    }

    init(frame: CGRect, emoji: Bool) {
        categories = emoji ? LayoutDefinitions.emojiCategories : LayoutDefinitions.symbolCategories
        itemFont = .systemFont(ofSize: emoji ? 23 : 16.5)
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        self.collectionView = SnapGridCollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)

        collectionView.backgroundColor = .clear
        collectionView.delaysContentTouches = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(GridTextCell.self, forCellWithReuseIdentifier: GridTextCell.reuseID)
        addSubview(collectionView)

        backButton.setTitle("返回", for: .normal)
        backButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
        backButton.setInstantTapHandler { [weak self] in
            guard let self else { return }
            self.rightRail.triggerModifierFeedback()
            self.delegate?.drawerDidClose()
        }
        addSubview(backButton)

        for (idx, cat) in categories.enumerated() {
            let btn = GlassButton()
            btn.setTitle(cat.name, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
            btn.setInstantTapHandler { [weak self] in
                guard let self else { return }
                self.rightRail.triggerModifierFeedback()
                self.selectedCategoryIndex = idx
                self.refreshAppearance()
                self.collectionView.reloadData()
                self.collectionView.setContentOffset(.zero, animated: false)
            }
            addSubview(btn)
            catButtons.append(btn)
        }

        addSubview(rightRail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue { rightRail.cancelActiveTouches() }
        }
    }

    public func syncTouchSettings(haptics: Bool, sound: Bool, trackpad: Bool, hasFullAccess: Bool = false) {
        rightRail.hapticsEnabled = haptics
        rightRail.soundEnabled = sound
        rightRail.trackpadEnabled = trackpad
        rightRail.hasFullAccess = hasFullAccess
    }

    public func apply(theme: KeyboardThemeTokens, isComposing: Bool = false) {
        let wasSeamless = self.theme.isSeamlessGrid
        self.theme = theme
        let isSeamless = theme.isSeamlessGrid

        if let flow = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            if flow.minimumInteritemSpacing != 0 || flow.minimumLineSpacing != 0 {
                flow.minimumInteritemSpacing = 0
                flow.minimumLineSpacing = 0
                flow.invalidateLayout()
            }
        }
        collectionView.backgroundColor = isSeamless ? UIColor(theme.keyBackground) : .clear

        refreshAppearance()
        rightRail.apply(theme: theme, isComposing: isComposing)
        collectionView.reloadData()
        if wasSeamless != isSeamless { setNeedsLayout() }
    }

    private func refreshAppearance() {
        let isSeamless = theme.isSeamlessGrid
        let catRadius: CGFloat = isSeamless ? 0 : CGFloat(theme.drawerCornerRadius)
        let backRadius: CGFloat = isSeamless ? 0 : CGFloat(theme.t9CornerRadius)
        let edges: SeamlessGridEdges = isSeamless ? [.right, .bottom] : []
        for (idx, btn) in catButtons.enumerated() {
            let active = idx == selectedCategoryIndex
            btn.applyGlass(style: active ? .accent : .function, theme: theme, cornerRadius: catRadius, gridEdges: edges)
        }
        backButton.applyGlass(style: .function, theme: theme, cornerRadius: backRadius, gridEdges: edges)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 28, bounds.height > 21 else { return }
        let isSeamless = theme.isSeamlessGrid
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let gap: CGFloat = isSeamless ? 0 : KeyboardGrid.gap
        let grid = KeyboardGrid(size: bounds.size, scale: scale, gap: gap)
        backButton.frame = grid.frame(row: 0, col: 0)
        let halfGap = gap * 0.5
        backButton.hitTestEdgeInsets = UIEdgeInsets(top: -4, left: -8, bottom: -halfGap, right: -halfGap)
        let categories = grid.frame(row: 1, col: 0, rowSpan: 3)
        let pitch = (categories.height + gap) / CGFloat(max(1, catButtons.count))
        for (i, btn) in catButtons.enumerated() {
            let y = categories.minY + CGFloat(i) * pitch
            let h = (isSeamless && i == catButtons.count - 1) ? (categories.maxY - y) : (pitch - gap)
            btn.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: y, width: categories.width, height: h),
                scale: scale)
            btn.hitTestEdgeInsets = UIEdgeInsets(
                top: -halfGap,
                left: -8,
                bottom: i == catButtons.count - 1 ? -12 : -halfGap,
                right: -halfGap
            )
        }

        rightRail.frame = grid.frame(row: 0, col: 4, rowSpan: 4)
        let center = grid.frame(row: 0, col: 1, rowSpan: 4, colSpan: 3)
        let expandedCenter = isSeamless ? center : center.insetBy(dx: -halfGap, dy: -halfGap)
        if collectionView.frame != expandedCenter {
            collectionView.frame = expandedCenter
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if point.x >= collectionView.frame.maxX {
            let railPoint = rightRail.convert(point, from: self)
            if rightRail.keyID(at: railPoint) != nil {
                return rightRail
            }
        }
        if point.x <= collectionView.frame.minX {
            for button in [backButton] + catButtons {
                let local = button.convert(point, from: self)
                if button.point(inside: local, with: event) {
                    return button
                }
            }
        }
        if collectionView.frame.width > 0, collectionView.frame.height > 0 {
            let clamped = CGPoint(
                x: min(max(point.x, collectionView.frame.minX), max(collectionView.frame.minX, collectionView.frame.maxX - 0.5)),
                y: min(max(point.y, collectionView.frame.minY), max(collectionView.frame.minY, collectionView.frame.maxY - 0.5))
            )
            return collectionView.hitTest(collectionView.convert(clamped, from: self), with: event)
        }
        return nil
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        categories[selectedCategoryIndex].symbols.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GridTextCell.reuseID, for: indexPath) as? GridTextCell else {
            return UICollectionViewCell()
        }
        cell.configure(
            text: categories[selectedCategoryIndex].symbols[indexPath.item],
            font: itemFont,
            theme: theme,
            cellInset: theme.isSeamlessGrid ? 0 : KeyboardGrid.gap * 0.5
        )
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let isSeamless = theme.isSeamlessGrid
        let gap: CGFloat = isSeamless ? 0 : KeyboardGrid.gap
        let contentSize = isSeamless
            ? collectionView.bounds.size
            : CGSize(width: max(0, collectionView.bounds.width - gap), height: max(0, collectionView.bounds.height - gap))
        let grid = KeyboardGrid(size: contentSize, scale: traitCollection.displayScale, gap: gap)
        let width = collectionView.bounds.width / 4
        return CGSize(width: max(1, width), height: max(1, grid.rowHeight + gap))
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let sym = categories[selectedCategoryIndex].symbols[indexPath.item]
        delegate?.drawerDidInsertText(sym)
    }
}

// MARK: - Text List Right Rail (Delete / Clear or Space / Return / Back)

@MainActor
private final class TextListRightRailView: BaseTouchKeyboardView {
    var onClear: (() -> Void)?
    var onClose: (() -> Void)?

    private let deleteID = "list.del"
    private let midID = "list.mid"
    private let returnID = "list.ret"
    private let backID = "list.back"

    private var isClipboard: Bool = false
    private var hasItems: Bool = false
    private var isComposing: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        for id in [deleteID, midID, returnID, backID] {
            let cap = KeyCapView(id: id)
            addSubview(cap)
            keyViews[id] = cap
        }
        refreshKeys()
    }

    func apply(theme: KeyboardThemeTokens, isClipboard: Bool, hasItems: Bool, isComposing: Bool) {
        let themeChanged = self.currentTheme != theme
        self.currentTheme = theme
        self.isClipboard = isClipboard
        self.hasItems = hasItems
        self.isComposing = isComposing
        refreshKeys()
        if themeChanged { setNeedsLayout() }
    }

    private func refreshKeys() {
        let radius = CGFloat(currentTheme.t9CornerRadius)
        keyViews[deleteID]?.configure(
            title: nil,
            sfSymbolName: "delete.left",
            pressedSfSymbolName: "delete.left.fill",
            symbolPointSize: 19,
            symbolWeight: .regular,
            cornerRadius: radius,
            isFunction: true,
            theme: currentTheme
        )
        keyViews[midID]?.configure(
            title: isClipboard ? "清空" : "空格",
            fontSize: 14,
            cornerRadius: radius,
            isFunction: true,
            theme: currentTheme
        )
        keyViews[midID]?.alpha = (isClipboard && !hasItems) ? 0.42 : 1.0
        keyViews[returnID]?.configure(
            title: nil,
            sfSymbolName: "return",
            symbolPointSize: 19.5,
            symbolWeight: .medium,
            cornerRadius: radius,
            isFunction: true,
            isAccent: isComposing,
            theme: currentTheme
        )
        keyViews[backID]?.configure(
            title: "返回",
            fontSize: 14,
            cornerRadius: radius,
            isFunction: true,
            theme: currentTheme
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isSeamless = currentTheme.isSeamlessGrid
        let gap: CGFloat = isSeamless ? 0 : KeyboardGrid.gap
        let w = bounds.width
        let h = bounds.height
        guard w > 10, h > 20 else { return }

        let scale = resolvedScale
        let rowH = (h - gap * 3) / 4
        let ids = [deleteID, midID, returnID, backID]

        hitRects.removeAll(keepingCapacity: true)
        for (i, id) in ids.enumerated() {
            let y = CGFloat(i) * (rowH + gap)
            let cellH = (isSeamless && i == ids.count - 1) ? (h - y) : rowH
            let rect = KeyboardThemeResolver.pixelAlign(
                CGRect(x: 0, y: y, width: w, height: cellH),
                scale: scale
            )
            if let cap = keyViews[id] {
                cap.setLayoutFrame(rect)
                cap.seamlessGridEdges = isSeamless ? [.bottom] : []
            }
            hitRects.append(KeyHitRect(id: id, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        }
    }

    override func gestureKind(for keyID: String) -> KeyGestureKind {
        if keyID == deleteID { return .delete }
        if keyID == midID && !isClipboard { return .space }
        return .custom
    }

    override func executePrimaryAction(for keyID: String) {
        switch keyID {
        case deleteID: actionDelegate?.layoutDidDeleteSingle()
        case midID:
            if isClipboard {
                if hasItems { onClear?() }
            } else {
                actionDelegate?.layoutDidTapSpace()
            }
        case returnID: actionDelegate?.layoutDidTapReturn()
        case backID: onClose?()
        default: break
        }
    }
}

// MARK: - Local Phrase / Clipboard Drawer (Plan C: Compact Grouped Glass List + Right Action Rail)

@MainActor
public final class TextListDrawerView: UIView, UITableViewDataSource, UITableViewDelegate {
    public weak var delegate: KeyboardDrawerDelegate?
    public var actionDelegate: KeyboardLayoutActionDelegate? {
        get { rightRail.actionDelegate }
        set { rightRail.actionDelegate = newValue }
    }

    private var items: [String] = []
    private var snapshot: [Clip] = []
    private var tokens = Set<AnyCancellable>()
    private let notice = UILabel()
    private var emptyMessage: String = ""
    private var isClipboard: Bool = false
    private var isComposing: Bool = false
    private var theme: KeyboardThemeTokens = .light

    private let cardGlass = GlassSurfaceView()
    private let listClipView = UIView()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let rightRail = TextListRightRailView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(cardGlass)

        listClipView.backgroundColor = .clear
        listClipView.clipsToBounds = true
        listClipView.layer.cornerCurve = .continuous
        addSubview(listClipView)

        tableView.backgroundColor = .clear
        tableView.delaysContentTouches = false
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.contentInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ListRowCell.self, forCellReuseIdentifier: ListRowCell.reuseID)
        listClipView.addSubview(tableView)

        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 13.5)
        emptyLabel.numberOfLines = 2
        listClipView.addSubview(emptyLabel)

        rightRail.onClear = { [weak self] in self?.delegate?.drawerDidClearClipboard() }
        rightRail.onClose = { [weak self] in self?.delegate?.drawerDidClose() }
        addSubview(rightRail)
        notice.backgroundColor = .secondarySystemBackground
        notice.textColor = .label
        notice.font = .systemFont(ofSize: 12, weight: .medium)
        notice.textAlignment = .center
        notice.isHidden = true
        addSubview(notice)
        ClipboardHub.shared.$items.receive(on: RunLoop.main).sink { [weak self] rows in
            guard let self, isClipboard else { return }
            snapshot = rows
            items = rows.map(\.label)
            emptyLabel.isHidden = !rows.isEmpty
            tableView.isHidden = rows.isEmpty
            rightRail.apply(theme:theme, isClipboard:true, hasItems:!rows.isEmpty, isComposing:isComposing)
            tableView.reloadData()
        }.store(in:&tokens)
        ClipboardHub.shared.$message.dropFirst().receive(on: RunLoop.main).sink { [weak self] value in
            guard let self, isClipboard, !isHidden else { return }
            notice.text = value
            notice.isHidden = value.isEmpty
            DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self] in
                if self?.notice.text == value { self?.notice.isHidden = true }
            }
        }.store(in:&tokens)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public func syncTouchSettings(haptics: Bool, sound: Bool, trackpad: Bool, hasFullAccess: Bool = false) {
        rightRail.hapticsEnabled = haptics
        rightRail.soundEnabled = sound
        rightRail.trackpadEnabled = trackpad
        rightRail.hasFullAccess = hasFullAccess
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let rightSplitX = (listClipView.frame.maxX + rightRail.frame.minX) * 0.5
        if point.x >= rightSplitX {
            let railPoint = rightRail.convert(point, from: self)
            if rightRail.keyID(at: railPoint) != nil {
                return rightRail
            }
        }
        if !tableView.isHidden, listClipView.frame.width > 0, listClipView.frame.height > 0 {
            let clamped = CGPoint(
                x: min(max(point.x, listClipView.frame.minX), max(listClipView.frame.minX, listClipView.frame.maxX - 0.5)),
                y: min(max(point.y, listClipView.frame.minY), max(listClipView.frame.minY, listClipView.frame.maxY - 0.5))
            )
            return tableView.hitTest(tableView.convert(clamped, from: self), with: event)
        }
        return nil
    }

    public func update(
        items: [String],
        emptyMessage: String,
        isClipboard: Bool,
        isComposing: Bool = false,
        theme: KeyboardThemeTokens
    ) {
        let wasSeamless = self.theme.isSeamlessGrid
        snapshot = isClipboard ? ClipboardHub.shared.items : []
        let items = isClipboard ? snapshot.map(\.label) : items
        self.items = items
        notice.isHidden = true
        self.emptyMessage = emptyMessage
        self.isClipboard = isClipboard
        self.isComposing = isComposing
        self.theme = theme

        let isSeamless = theme.isSeamlessGrid
        let radius: CGFloat = isSeamless ? 0 : min(15, CGFloat(theme.drawerCornerRadius) + 3)
        cardGlass.apply(
            style: .primary,
            theme: theme,
            cornerRadius: radius,
            gridEdges: isSeamless ? [.right, .bottom] : []
        )
        listClipView.layer.cornerRadius = radius

        emptyLabel.text = emptyMessage
        emptyLabel.textColor = UIColor(theme.secondaryText)
        emptyLabel.isHidden = !items.isEmpty
        tableView.isHidden = items.isEmpty

        rightRail.apply(theme: theme, isClipboard: isClipboard, hasItems: !items.isEmpty, isComposing: isComposing)
        tableView.reloadData()
        if wasSeamless != isSeamless { setNeedsLayout() }
    }

    public func apply(theme: KeyboardThemeTokens, isComposing: Bool = false) {
        update(items: items, emptyMessage: emptyMessage, isClipboard: isClipboard, isComposing: isComposing, theme: theme)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 28, bounds.height > 21 else { return }

        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let grid = KeyboardGrid(size: bounds.size, scale: scale, gap: theme.isSeamlessGrid ? 0 : KeyboardGrid.gap)
        let cardRect = grid.frame(row: 0, col: 0, rowSpan: 4, colSpan: 4)
        cardGlass.frame = cardRect
        listClipView.frame = cardRect
        notice.frame = CGRect(x:cardRect.minX,y:cardRect.maxY-27,width:cardRect.width,height:27)
        tableView.frame = listClipView.bounds
        emptyLabel.frame = listClipView.bounds.insetBy(dx: 16, dy: 0)

        rightRail.frame = grid.frame(row: 0, col: 4, rowSpan: 4)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 42 }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isClipboard && snapshot.indices.contains(indexPath.row) {
            let row = snapshot[indexPath.row]
            let cell = tableView.dequeueReusableCell(withIdentifier:"clip") ?? UITableViewCell(style:.default,reuseIdentifier:"clip")
            cell.backgroundColor = .clear
            var config = cell.defaultContentConfiguration()
            config.text = String(row.label.prefix(120))
            config.textProperties.numberOfLines = 1
            config.textProperties.font = .systemFont(ofSize:15)
            config.textProperties.color = .label
            if row.image, let data = ClipboardHub.shared.thumbnail(row.id) { config.image = UIImage(data:data) }
            else if row.pinned { config.image = UIImage(systemName:"pin.fill") }
            config.imageProperties.maximumSize = .init(width:42,height:29)
            config.directionalLayoutMargins = .init(top:1,leading:10,bottom:1,trailing:6)
            cell.contentConfiguration = config
            if indexPath.row == snapshot.count-1 && ClipboardHub.shared.more {
                DispatchQueue.main.async { ClipboardHub.shared.moreItems() }
            }
            return cell
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: ListRowCell.reuseID, for: indexPath) as? ListRowCell else {
            return UITableViewCell()
        }
        cell.configure(
            text: items[indexPath.row],
            showDivider: indexPath.row < items.count - 1,
            theme: theme
        )
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if isClipboard, snapshot.indices.contains(indexPath.row), snapshot[indexPath.row].image {
            ClipboardHub.shared.copy(snapshot[indexPath.row])
        } else if items.indices.contains(indexPath.row) {
            delegate?.drawerDidInsertText(items[indexPath.row])
        }
    }
    public func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path:IndexPath) -> UISwipeActionsConfiguration? {
        guard isClipboard, snapshot.indices.contains(path.row), rightRail.hasFullAccess else { return nil }
        let row = snapshot[path.row]
        let delete = UIContextualAction(style:.destructive,title:"本机删除") { _,_,done in ClipboardHub.shared.remove(row); done(true) }
        let pin = UIContextualAction(style:.normal,title:row.pinned ? "取消置顶":"置顶") { _,_,done in ClipboardHub.shared.togglePin(row); done(true) }
        var actions = [delete,pin]
        if row.image { actions.append(UIContextualAction(style:.normal,title:"复制预览") { _,_,done in ClipboardHub.shared.copyPreview(row); done(true) }) }
        let config = UISwipeActionsConfiguration(actions:actions)
        config.performsFirstActionWithFullSwipe = false
        return config
    }
}

// MARK: - Quick Settings Drawer (Plan B: Grouped Card + Mini Switches + Vertical Height Slider)

@MainActor
public final class QuickSettingsDrawerView: UIView {
    public weak var delegate: KeyboardDrawerDelegate?
    public var hasFullAccess: Bool = false

    private let preferences: PreferencesStore
    private let haptic = HapticController()
    private var theme: KeyboardThemeTokens = .light

    private let cardGlass = GlassSurfaceView()
    private let soundRow = QuickSettingsRowControl()
    private let hapticRow = QuickSettingsRowControl()
    private let dividers: [UIView] = [UIView()]

    private let styleSegmented = QuickStyleSegmentedControl()
    private let doneButton = GlassButton()
    private let heightSlider = QuickVerticalHeightSlider()

    public init(preferences: PreferencesStore) {
        self.preferences = preferences
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            haptic.attach(to: self)
            haptic.prepare()
        }
    }

    private func setup() {
        addSubview(cardGlass)

        configureRow(soundRow) { [weak self] in
            guard let self else { return }
            self.preferences.enableKeySound.toggle()
            if self.preferences.enableKeySound {
                self.haptic.triggerKeyTap(
                    hapticsEnabled: false,
                    soundEnabled: true,
                    kind: .modifier,
                    hasFullAccess: self.hasFullAccess
                )
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        configureRow(hapticRow) { [weak self] in
            guard let self else { return }
            self.preferences.enableHaptics.toggle()
            if self.preferences.enableHaptics {
                self.haptic.triggerKeyTap(
                    hapticsEnabled: true,
                    soundEnabled: false,
                    kind: .modifier,
                    hasFullAccess: self.hasFullAccess
                )
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }

        for div in dividers {
            div.isUserInteractionEnabled = false
            addSubview(div)
        }

        styleSegmented.onSelect = { [weak self] style in
            guard let self, self.preferences.visualStyle != style else { return }
            self.preferences.visualStyle = style
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(styleSegmented)

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        doneButton.setInstantTapHandler { [weak self] in self?.delegate?.drawerDidClose() }
        addSubview(doneButton)

        heightSlider.onHeightChanged = { [weak self] newHeight in
            guard let self else { return }
            self.preferences.keyboardHeight = newHeight
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(heightSlider)
    }

    private func configureRow(_ row: QuickSettingsRowControl, action: @escaping () -> Void) {
        row.addAction(UIAction { _ in action() }, for: .touchUpInside)
        addSubview(row)
    }

    public func apply(theme: KeyboardThemeTokens) {
        let wasSeamless = self.theme.isSeamlessGrid
        self.theme = theme
        refresh()
        if wasSeamless != theme.isSeamlessGrid {
            setNeedsLayout()
        }
    }

    private func refresh() {
        let isSeamless = theme.isSeamlessGrid
        cardGlass.apply(
            style: .primary,
            theme: theme,
            cornerRadius: isSeamless ? 0 : 15,
            gridEdges: isSeamless ? [.right, .bottom] : []
        )

        soundRow.configure(title: "按键音", symbol: "speaker.wave.2", offSymbol: "speaker.slash", isOn: preferences.enableKeySound, isLeading: true, theme: theme)
        hapticRow.configure(title: "触感反馈", symbol: "iphone.radiowaves.left.and.right", offSymbol: "iphone.radiowaves.left.and.right", isOn: preferences.enableHaptics, isLeading: false, theme: theme)

        let divColor = isSeamless
            ? UIColor(theme.hairlineDivider)
            : UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.12 : 0.08)
        for div in dividers {
            div.backgroundColor = divColor
        }

        styleSegmented.configure(selected: preferences.visualStyle, theme: theme)
        doneButton.applyGlass(
            style: .function,
            theme: theme,
            cornerRadius: isSeamless ? 0 : 17,
            gridEdges: isSeamless ? [.right, .bottom] : []
        )
        heightSlider.configure(height: preferences.keyboardHeight, theme: theme)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 40, h > 40 else { return }

        let isSeamless = theme.isSeamlessGrid
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairline = isSeamless ? (scale >= 3.0 ? 2.0 / scale : 1.0 / scale) : (1.0 / scale)
        let padX: CGFloat = isSeamless ? 0 : 2
        let gap: CGFloat = isSeamless ? 0 : 8
        let sliderW: CGFloat = isSeamless ? 64 : 60
        let leftW = max(120, w - padX * 2 - sliderW - gap)
        let footerH: CGFloat = isSeamless ? 46 : 34
        let cardH = max(100, h - footerH - gap)

        // Left: Grouped Settings Card
        let cardRect = KeyboardThemeResolver.pixelAlign(CGRect(x: padX, y: 0, width: leftW, height: cardH), scale: scale)
        cardGlass.frame = cardRect

        let rows = [soundRow, hapticRow]
        let tileW = cardRect.width / CGFloat(rows.count)
        for (i, row) in rows.enumerated() {
            let x = cardRect.minX + CGFloat(i) * tileW
            let wTile = (i == rows.count - 1) ? (cardRect.maxX - x) : tileW
            row.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: x, y: cardRect.minY, width: wTile, height: cardRect.height),
                scale: scale
            )
            if i < dividers.count {
                let divX = KeyboardThemeResolver.pixelAlign(x + wTile, scale: scale)
                if isSeamless {
                    dividers[i].frame = CGRect(x: divX, y: cardRect.minY, width: hairline, height: cardRect.height)
                } else {
                    dividers[i].frame = CGRect(x: divX, y: cardRect.minY + 14, width: hairline, height: max(0, cardRect.height - 28))
                }
            }
        }

        // Left Bottom: Style Segmented + Done
        let footerY = cardRect.maxY + gap
        let footerActualH = isSeamless ? (h - footerY) : footerH
        let doneW: CGFloat = isSeamless ? 68 : 60
        let footerGap: CGFloat = isSeamless ? 0 : 6
        let segW = max(90, leftW - doneW - footerGap)
        styleSegmented.frame = KeyboardThemeResolver.pixelAlign(CGRect(x: padX, y: footerY, width: segW, height: footerActualH), scale: scale)
        doneButton.frame = KeyboardThemeResolver.pixelAlign(CGRect(x: padX + leftW - doneW, y: footerY, width: doneW, height: footerActualH), scale: scale)
        doneButton.hitTestEdgeInsets = UIEdgeInsets(top: -(gap * 0.5), left: -(footerGap * 0.5), bottom: -12, right: -(gap * 0.5))

        // Right: Vertical Height Slider
        let sliderH = isSeamless ? h : (cardH + gap + footerH)
        heightSlider.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: w - padX - sliderW, y: 0, width: sliderW, height: sliderH),
            scale: scale
        )
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let sliderSplitX = (cardGlass.frame.maxX + heightSlider.frame.minX) * 0.5
        if point.x >= sliderSplitX {
            let clamped = CGPoint(
                x: min(max(point.x, heightSlider.frame.minX), max(heightSlider.frame.minX, heightSlider.frame.maxX - 0.5)),
                y: min(max(point.y, heightSlider.frame.minY), max(heightSlider.frame.minY, heightSlider.frame.maxY - 0.5))
            )
            return heightSlider.hitTest(heightSlider.convert(clamped, from: self), with: event)
        }
        let footerSplitY = (cardGlass.frame.maxY + styleSegmented.frame.minY) * 0.5
        if point.y < footerSplitY {
            let rowSplitX = (soundRow.frame.maxX + hapticRow.frame.minX) * 0.5
            return point.x < rowSplitX ? soundRow : hapticRow
        }
        let doneSplitX = (styleSegmented.frame.maxX + doneButton.frame.minX) * 0.5
        if point.x >= doneSplitX {
            return doneButton
        }
        let clamped = CGPoint(
            x: min(max(point.x, styleSegmented.frame.minX), max(styleSegmented.frame.minX, styleSegmented.frame.maxX - 0.5)),
            y: min(max(point.y, styleSegmented.frame.minY), max(styleSegmented.frame.minY, styleSegmented.frame.maxY - 0.5))
        )
        return styleSegmented.hitTest(styleSegmented.convert(clamped, from: self), with: event)
    }
}

/// Clean 2-column toggle tile for quick settings (icon + title + subtle corner status dot).
@MainActor
private final class QuickSettingsRowControl: UIControl {
    private let fillView = UIView()
    private let statusDot = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    private var isOn: Bool = false
    private var isLeading: Bool = true
    private var currentTheme: KeyboardThemeTokens = .light

    private static let iconConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted {
                updateFill()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        fillView.isUserInteractionEnabled = false
        fillView.layer.cornerCurve = .continuous
        addSubview(fillView)

        statusDot.isUserInteractionEnabled = false
        statusDot.layer.cornerRadius = 3
        addSubview(statusDot)

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .center
        addSubview(iconView)

        titleLabel.isUserInteractionEnabled = false
        titleLabel.textAlignment = .center
        addSubview(titleLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        fillView.frame = bounds
        statusDot.frame = CGRect(x: bounds.width - 18, y: 12, width: 6, height: 6)

        let iconH: CGFloat = 24
        let labelH: CGFloat = 18
        let spacing: CGFloat = 8
        let totalH = iconH + spacing + labelH
        let topY = (bounds.height - totalH) * 0.5
        iconView.frame = CGRect(x: 0, y: topY, width: bounds.width, height: iconH)
        titleLabel.frame = CGRect(x: 6, y: topY + iconH + spacing, width: max(0, bounds.width - 12), height: labelH)
    }

    private func updateFill() {
        if isHighlighted {
            fillView.backgroundColor = currentTheme.isSeamlessGrid
                ? UIColor(currentTheme.keyPressedBackground)
                : UIColor(currentTheme.primaryText).withAlphaComponent(currentTheme.isDark ? 0.12 : 0.06)
        } else if isOn {
            fillView.backgroundColor = UIColor(currentTheme.accentBackground)
                .withAlphaComponent(currentTheme.isDark ? 0.18 : 0.08)
        } else {
            fillView.backgroundColor = .clear
        }
    }

    func configure(
        title: String,
        symbol: String,
        offSymbol: String,
        isOn: Bool,
        isLeading: Bool,
        theme: KeyboardThemeTokens
    ) {
        self.isOn = isOn
        self.isLeading = isLeading
        self.currentTheme = theme

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 13.5, weight: isOn ? .semibold : .regular)
        titleLabel.textColor = isOn ? UIColor(theme.primaryText) : UIColor(theme.secondaryText)

        let iconName = isOn ? symbol : offSymbol
        iconView.image = UIImage(systemName: iconName, withConfiguration: Self.iconConfig)
        iconView.tintColor = isOn ? UIColor(theme.accentBackground) : UIColor(theme.secondaryText)

        statusDot.isHidden = !isOn
        statusDot.backgroundColor = UIColor(theme.accentBackground)

        if theme.isSeamlessGrid {
            fillView.layer.cornerRadius = 0
        } else {
            fillView.layer.cornerRadius = 15
            fillView.layer.maskedCorners = isLeading
                ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
                : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        }
        updateFill()
    }
}

/// iOS Control Center style vertical liquid-glass height slider with drag + tap step support.
@MainActor
private final class QuickVerticalHeightSlider: UIView {
    var onHeightChanged: ((Double) -> Void)?

    private let glassView = GlassSurfaceView()
    private let clipContainer = UIView()
    private let fillView = UIView()
    private let plusButton = UIButton(type: .system)
    private let minusButton = UIButton(type: .system)
    private let iconView = UIImageView()
    private let valueLabel = UILabel()

    private var currentHeight: Double = PreferencesStore.defaultKeyboardHeight
    private var currentTheme: KeyboardThemeTokens = .light
    private let cornerRadius: CGFloat = 16

    private static let stepConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
    private static let arrowConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addSubview(glassView)

        clipContainer.isUserInteractionEnabled = false
        clipContainer.clipsToBounds = true
        clipContainer.layer.cornerRadius = cornerRadius
        clipContainer.layer.cornerCurve = .continuous
        addSubview(clipContainer)

        fillView.isUserInteractionEnabled = false
        clipContainer.addSubview(fillView)

        plusButton.setImage(UIImage(systemName: "plus", withConfiguration: Self.stepConfig), for: .normal)
        plusButton.addAction(UIAction { [weak self] _ in
            self?.step(by: PreferencesStore.keyboardHeightStep)
        }, for: .touchUpInside)
        addSubview(plusButton)

        minusButton.setImage(UIImage(systemName: "minus", withConfiguration: Self.stepConfig), for: .normal)
        minusButton.addAction(UIAction { [weak self] _ in
            self?.step(by: -PreferencesStore.keyboardHeightStep)
        }, for: .touchUpInside)
        addSubview(minusButton)

        iconView.isUserInteractionEnabled = false
        iconView.image = UIImage(systemName: "arrow.up.and.down", withConfiguration: Self.arrowConfig)
        iconView.contentMode = .scaleAspectFit
        addSubview(iconView)

        valueLabel.isUserInteractionEnabled = false
        valueLabel.textAlignment = .center
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        addSubview(valueLabel)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func step(by delta: Double) {
        applyNewHeight(currentHeight + delta)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let loc = gesture.location(in: self)
        let usableH = max(1, bounds.height - 24)
        let ratio = 1.0 - Double(max(0, min(usableH, loc.y - 12)) / usableH)
        let minH = PreferencesStore.minKeyboardHeight
        let maxH = PreferencesStore.maxKeyboardHeight
        let raw = minH + ratio * (maxH - minH)
        let step = PreferencesStore.keyboardHeightStep
        let snapped = (raw / step).rounded() * step
        applyNewHeight(snapped)
    }

    private func applyNewHeight(_ raw: Double) {
        let clamped = min(PreferencesStore.maxKeyboardHeight, max(PreferencesStore.minKeyboardHeight, raw))
        guard clamped != currentHeight else { return }
        currentHeight = clamped
        updateUI(animated: true)
        onHeightChanged?(clamped)
    }

    func configure(height: Double, theme: KeyboardThemeTokens) {
        self.currentHeight = height
        self.currentTheme = theme
        let isSeamless = theme.isSeamlessGrid
        let r: CGFloat = isSeamless ? 0 : cornerRadius
        clipContainer.layer.cornerRadius = r
        glassView.apply(
            style: isSeamless ? .function : .primary,
            theme: theme,
            cornerRadius: r,
            gridEdges: isSeamless ? [.bottom] : []
        )
        fillView.backgroundColor = UIColor(theme.accentBackground).withAlphaComponent(theme.isDark ? 0.34 : 0.22)
        iconView.tintColor = UIColor(theme.secondaryText)
        valueLabel.textColor = UIColor(theme.primaryText)
        updateUI(animated: false)
    }

    private func updateUI(animated: Bool) {
        valueLabel.text = "\(Int(currentHeight.rounded()))"
        let canInc = currentHeight < PreferencesStore.maxKeyboardHeight
        let canDec = currentHeight > PreferencesStore.minKeyboardHeight
        plusButton.isEnabled = canInc
        minusButton.isEnabled = canDec
        plusButton.alpha = canInc ? 1.0 : 0.35
        minusButton.alpha = canDec ? 1.0 : 0.35
        plusButton.tintColor = UIColor(currentTheme.primaryText)
        minusButton.tintColor = UIColor(currentTheme.primaryText)

        if animated {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut]) {
                self.layoutFill()
            }
        } else {
            layoutFill()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glassView.frame = bounds
        clipContainer.frame = bounds
        layoutFill()

        let btnH = min(56, max(40, bounds.height * 0.34))
        plusButton.frame = CGRect(x: 0, y: 0, width: bounds.width, height: btnH)
        minusButton.frame = CGRect(x: 0, y: bounds.height - btnH, width: bounds.width, height: btnH)

        let centerY = bounds.midY
        iconView.frame = CGRect(x: (bounds.width - 16) * 0.5, y: centerY - 17, width: 16, height: 15)
        valueLabel.frame = CGRect(x: 2, y: centerY + 1, width: bounds.width - 4, height: 16)
    }

    private func layoutFill() {
        let minH = PreferencesStore.minKeyboardHeight
        let maxH = PreferencesStore.maxKeyboardHeight
        let pct = CGFloat((currentHeight - minH) / max(1, maxH - minH))
        let fillH = bounds.height * (0.18 + 0.82 * pct)
        fillView.frame = CGRect(x: 0, y: bounds.height - fillH, width: bounds.width, height: fillH)
    }
}

/// Compact two-option glass capsule segmented control for visual style switching.
@MainActor
private final class QuickStyleSegmentedControl: UIView {
    var onSelect: ((KeyboardVisualStyle) -> Void)?

    private let glassView = GlassSurfaceView()
    private let indicatorView = UIView()
    private let styles = KeyboardVisualStyle.allCases
    private var styleButtons: [KeyboardVisualStyle: UIButton] = [:]

    private var selectedStyle: KeyboardVisualStyle = .nativePrecision
    private var currentTheme: KeyboardThemeTokens = .light

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addSubview(glassView)

        indicatorView.isUserInteractionEnabled = false
        indicatorView.layer.cornerCurve = .continuous
        indicatorView.layer.shadowColor = UIColor.black.cgColor
        indicatorView.layer.shadowOpacity = 0.10
        indicatorView.layer.shadowRadius = 2.5
        indicatorView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(indicatorView)

        for style in styles {
            let button = UIButton(type: .system)
            button.setTitle(style.shortName, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
            button.addAction(UIAction { [weak self] _ in
                self?.select(style, animated: true)
            }, for: .touchUpInside)
            addSubview(button)
            styleButtons[style] = button
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func select(_ style: KeyboardVisualStyle, animated: Bool) {
        selectedStyle = style
        updateAppearance()
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                self.layoutIndicator()
            }
        } else {
            layoutIndicator()
        }
        onSelect?(style)
    }

    func configure(selected: KeyboardVisualStyle, theme: KeyboardThemeTokens) {
        self.selectedStyle = selected
        self.currentTheme = theme
        updateAppearance()
        layoutIndicator()
    }

    private func updateAppearance() {
        let isSeamless = currentTheme.isSeamlessGrid
        if isSeamless {
            glassView.apply(style: .function, theme: currentTheme, cornerRadius: 0, gridEdges: [.right, .bottom])
            indicatorView.backgroundColor = UIColor(currentTheme.accentBackground)
            indicatorView.layer.shadowOpacity = 0
        } else {
            let radius = max(14, bounds.height * 0.5)
            glassView.apply(style: .function, theme: currentTheme, cornerRadius: radius)
            indicatorView.backgroundColor = currentTheme.isDark
                ? UIColor.white.withAlphaComponent(0.22)
                : UIColor.white.withAlphaComponent(0.95)
            indicatorView.layer.shadowOpacity = 0.10
        }

        let activeColor = isSeamless ? UIColor(currentTheme.accentBackground) : UIColor(currentTheme.primaryText)
        let inactiveColor = UIColor(currentTheme.secondaryText)
        for style in styles {
            styleButtons[style]?.setTitleColor(selectedStyle == style ? activeColor : inactiveColor, for: .normal)
            styleButtons[style]?.titleLabel?.font = .systemFont(
                ofSize: isSeamless ? 13 : 12.5,
                weight: selectedStyle == style ? .semibold : .medium
            )
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isSeamless = currentTheme.isSeamlessGrid
        glassView.frame = bounds
        if isSeamless {
            glassView.apply(style: .function, theme: currentTheme, cornerRadius: 0, gridEdges: [.right, .bottom])
        } else {
            let radius = bounds.height * 0.5
            glassView.apply(style: .function, theme: currentTheme, cornerRadius: radius)
        }

        let inset: CGFloat = isSeamless ? 0 : 3
        let count = CGFloat(max(1, styles.count))
        let segW = max(0, (bounds.width - inset * 2) / count)
        for (idx, style) in styles.enumerated() {
            styleButtons[style]?.frame = CGRect(x: inset + CGFloat(idx) * segW, y: 0, width: segW, height: bounds.height)
        }
        layoutIndicator()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        if let first = styles.first, let btn = styleButtons[first], point.x < btn.frame.minX {
            return btn
        }
        if let last = styles.last, let btn = styleButtons[last], point.x >= btn.frame.maxX {
            return btn
        }
        return hit
    }

    private func layoutIndicator() {
        let isSeamless = currentTheme.isSeamlessGrid
        let inset: CGFloat = isSeamless ? 0 : 3
        let count = CGFloat(max(1, styles.count))
        let segW = max(0, (bounds.width - inset * 2) / count)
        let innerH = max(0, bounds.height - inset * 2)
        let idx = CGFloat(styles.firstIndex(of: selectedStyle) ?? 0)
        if isSeamless {
            let barH: CGFloat = 2
            let hInset: CGFloat = 12
            let w = max(14, segW - hInset * 2)
            indicatorView.frame = CGRect(
                x: idx * segW + (segW - w) * 0.5,
                y: bounds.height - barH,
                width: w,
                height: barH
            )
            indicatorView.layer.cornerRadius = 1
        } else {
            indicatorView.frame = CGRect(x: inset + idx * segW, y: inset, width: segW, height: innerH)
            indicatorView.layer.cornerRadius = innerH * 0.5
        }
    }
}

// MARK: - Reusable Cells

/// Grid collection view that stops deceleration on tap and snaps inter-cell gap taps to the nearest visible cell.
@MainActor
private final class SnapGridCollectionView: UICollectionView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDecelerating, event?.type == .touches, bounds.contains(point) {
            if #available(iOS 17.4, *) {
                stopScrollingAndZooming()
            } else {
                setContentOffset(contentOffset, animated: false)
            }
        }
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        var bestCell: UICollectionViewCell?
        var bestDistSq: CGFloat = 14 * 14
        for cell in visibleCells where !cell.isHidden {
            let f = cell.frame
            let cx = min(max(point.x, f.minX), f.maxX)
            let cy = min(max(point.y, f.minY), f.maxY)
            let dx = point.x - cx
            let dy = point.y - cy
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestCell = cell
            }
        }
        return bestCell ?? hit
    }
}

@MainActor
private final class GridTextCell: UICollectionViewCell {
    static let reuseID = "GridTextCell"
    private let glassView = GlassSurfaceView()
    private let label = UILabel()
    private var currentTheme: KeyboardThemeTokens = .light
    private var cellInset: CGFloat = 0

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted, currentTheme.isSeamlessGrid {
                glassView.apply(
                    style: isHighlighted ? .pressed : .primary,
                    theme: currentTheme,
                    cornerRadius: 0,
                    gridEdges: [.right, .bottom]
                )
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(glassView)
        label.textAlignment = .center
        contentView.addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let keyBounds = contentView.bounds.insetBy(dx: cellInset, dy: cellInset)
        glassView.frame = keyBounds
        label.frame = keyBounds.insetBy(dx: 3, dy: 2)
    }

    func configure(text: String, font: UIFont, theme: KeyboardThemeTokens, cellInset: CGFloat = 0) {
        self.currentTheme = theme
        if self.cellInset != cellInset {
            self.cellInset = cellInset
            setNeedsLayout()
        }
        label.text = text
        label.font = font
        label.textColor = UIColor(theme.primaryText)
        let isSeamless = theme.isSeamlessGrid
        glassView.apply(
            style: (isSeamless && isHighlighted) ? .pressed : .primary,
            theme: theme,
            cornerRadius: isSeamless ? 0 : CGFloat(theme.drawerCornerRadius),
            gridEdges: isSeamless ? [.right, .bottom] : []
        )
    }
}

@MainActor
private final class ListRowCell: UITableViewCell {
    static let reuseID = "ListRowCell"
    private let highlightView = UIView()
    private let label = UILabel()
    private let divider = UIView()
    private var currentTheme: KeyboardThemeTokens = .light

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        highlightView.isUserInteractionEnabled = false
        highlightView.alpha = 0
        contentView.addSubview(highlightView)

        label.font = .systemFont(ofSize: 13.5, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)

        divider.isUserInteractionEnabled = false
        contentView.addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let alpha: CGFloat = highlighted ? 1 : 0
        if animated {
            UIView.animate(withDuration: 0.12) { self.highlightView.alpha = alpha }
        } else {
            highlightView.alpha = alpha
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairline = 1.0 / scale
        highlightView.frame = contentView.bounds
        label.frame = contentView.bounds.insetBy(dx: 12, dy: 0)
        divider.frame = CGRect(x: 12, y: contentView.bounds.height - hairline, width: max(0, contentView.bounds.width - 24), height: hairline)
    }

    func configure(text: String, showDivider: Bool, theme: KeyboardThemeTokens) {
        self.currentTheme = theme
        label.text = text
        label.textColor = UIColor(theme.primaryText)
        divider.isHidden = !showDivider
        if theme.isSeamlessGrid {
            divider.backgroundColor = UIColor(theme.hairlineDivider)
            highlightView.backgroundColor = UIColor(theme.keyPressedBackground)
        } else {
            divider.backgroundColor = UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.11 : 0.08)
            highlightView.backgroundColor = UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.10 : 0.06)
        }
    }
}
