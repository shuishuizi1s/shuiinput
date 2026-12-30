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
    func drawerDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect)
    func drawerDidSelectT9Syllable(_ candidate: T9SyllableCandidate)
    func drawerDidRequestMoreCandidates(currentCount: Int) -> [Candidate]
    func drawerDidClearClipboard()
    func drawerDidClose()
    func drawerDidUpdatePreferences()
    func drawerDidRequestOpenAppSettings()
}

public extension KeyboardDrawerDelegate {
    func drawerDidLongPressCandidate(_ candidate: Candidate, sourceRect: CGRect) {}
}

// MARK: - Multi-Row Candidate Drawer

@MainActor
public final class CandidateDrawerView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    public weak var delegate: KeyboardDrawerDelegate?

    var acceptsSuggestions: Bool {
        !collectionView.isTracking && !collectionView.isDecelerating && collectionView.contentOffset.y <= 0
    }

    var displayedCandidates: [Candidate] { candidates }

    var visibleCandidateCount: Int {
        guard !candidates.isEmpty else { return 0 }
        if let visibleMax = collectionView.indexPathsForVisibleItems.map(\.item).max() {
            return min(candidates.count, visibleMax + 1)
        }
        return candidates.count
    }

    private var candidateFontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize)
    private var candidateFont: UIFont { UIFont.systemFont(ofSize: candidateFontSize, weight: .regular) }
    private var candidates: [Candidate] = []
    private var pinnedTexts: Set<String> = []
    private var pinyinCandidates: [T9SyllableCandidate] = []
    private var theme: KeyboardThemeTokens = .light
    private let pinyinSidebar = T9PinyinSidebarView()
    private let gridLayout = CandidateGridFlowLayout()
    private let collectionView: UICollectionView
    private let haptic = HapticController.shared
    public var hapticsEnabled: Bool = true
    public var hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength
    public var soundEnabled: Bool = false
    public var soundVolume: Double = PreferencesStore.defaultKeySoundVolume
    public var hasFullAccess: Bool = false

    public override init(frame: CGRect) {
        gridLayout.minimumInteritemSpacing = 0
        gridLayout.minimumLineSpacing = 0
        self.collectionView = SnapGridCollectionView(frame: .zero, collectionViewLayout: gridLayout)
        super.init(frame: frame)

        pinyinSidebar.isHidden = true
        pinyinSidebar.onSelectSyllable = { [weak self] candidate in
            guard let self else { return }
            self.haptic.triggerKeyTap(
                hapticsEnabled: self.hapticsEnabled,
                hapticStrength: self.hapticStrength,
                soundEnabled: self.soundEnabled,
                soundVolume: self.soundVolume,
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
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleCandidateLongPress(_:)))
        longPress.minimumPressDuration = 0.36
        collectionView.addGestureRecognizer(longPress)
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
        theme: KeyboardThemeTokens,
        candidateFontSize: CGFloat = CGFloat(PreferencesStore.defaultCandidateFontSize),
        pinnedTexts: Set<String> = []
    ) {
        let sidebarVisibilityChanged = (self.pinyinCandidates.isEmpty != pinyinCandidates.isEmpty)
        let wasSeamless = self.theme.isSeamlessGrid
        let fontSizeChanged = abs(self.candidateFontSize - candidateFontSize) > 0.01
        self.candidates = candidates
        self.pinnedTexts = pinnedTexts
        self.pinyinCandidates = pinyinCandidates
        self.theme = theme
        self.candidateFontSize = candidateFontSize

        let targetCols = shouldShowPinyinSidebar ? 4 : 5
        if gridLayout.baseColumnCount != targetCols || gridLayout.minimumInteritemSpacing != 0 || gridLayout.minimumLineSpacing != 0 {
            gridLayout.baseColumnCount = targetCols
            gridLayout.minimumInteritemSpacing = 0
            gridLayout.minimumLineSpacing = 0
            gridLayout.invalidateLayout()
        }

        pinyinSidebar.isHidden = !shouldShowPinyinSidebar
        if shouldShowPinyinSidebar {
            pinyinSidebar.update(candidates: pinyinCandidates, theme: theme)
        }
        if sidebarVisibilityChanged || wasSeamless != theme.isSeamlessGrid || fontSizeChanged {
            setNeedsLayout()
            collectionView.collectionViewLayout.invalidateLayout()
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
        let item = candidates[indexPath.item]
        cell.configure(
            text: item.text,
            font: candidateFont,
            theme: theme,
            cellInset: theme.isSeamlessGrid ? 0 : 3,
            isPinned: pinnedTexts.contains(item.text),
            isAtRightEdge: gridLayout.isAtRightEdge(indexPath: indexPath)
        )
        return cell
    }

    @objc private func handleCandidateLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: collectionView)
        guard let indexPath = collectionView.indexPathForItem(at: point),
              candidates.indices.contains(indexPath.item),
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        let rectInDrawer = convert(cell.bounds, from: cell)
        delegate?.drawerDidLongPressCandidate(candidates[indexPath.item], sourceRect: rectInDrawer)
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let cols: CGFloat = shouldShowPinyinSidebar ? 4 : 5
        let w = floor(collectionView.bounds.width / cols)
        let text = candidates[indexPath.item].text as NSString
        let width = ceil(text.size(withAttributes: [.font: candidateFont]).width) + 18
        let rowH = max(44, ceil(candidateFontSize * 2.15))
        return CGSize(width: min(collectionView.bounds.width, max(w, width)), height: rowH)
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard candidates.indices.contains(indexPath.item) else { return }
        delegate?.drawerDidSelectCandidate(at: candidates[indexPath.item].index)
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offsetY = scrollView.contentOffset.y
        let contentH = scrollView.contentSize.height
        if contentH > 0 && offsetY + scrollView.bounds.height > contentH - 44 {
            // Virtual suggestions do not consume Rime indices.
            // A corrected candidate can move from the end of the page to the front.
            let maxIndex = candidates.lazy.map(\.index).max() ?? -1
            let offset = maxIndex >= 0 ? (maxIndex + 1) : candidates.count
            if let more = delegate?.drawerDidRequestMoreCandidates(currentCount: offset), !more.isEmpty {
                var existing = pinnedTexts
                for item in candidates { existing.insert(item.text) }
                let deduped = more.filter { !existing.contains($0.text) }
                if !deduped.isEmpty {
                    candidates.append(contentsOf: deduped)
                    collectionView.reloadData()
                }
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
    private var returnKeyType: UIReturnKeyType = .default
    private var isEnglish: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        for cell in cells {
            let cap = KeyCapView(id: cell.id)
            addSubview(cap)
            keyViews[cell.id] = cap
        }
        refreshKeys()
    }

    public func apply(
        theme: KeyboardThemeTokens,
        isComposing: Bool = false,
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false
    ) {
        let themeChanged = self.currentTheme != theme
        guard themeChanged || self.isComposing != isComposing
                || self.returnKeyType != returnKeyType
                || self.isEnglish != isEnglish else { return }
        self.currentTheme = theme
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.isEnglish = isEnglish
        refreshKeys()
        if themeChanged { setNeedsLayout() }
    }

    private func refreshKeys() {
        let radius = CGFloat(currentTheme.t9CornerRadius)
        for cell in cells {
            guard let cap = keyViews[cell.id] else { continue }
            var displayTitle = cell.title
            var sfSymbolName = cell.sfSymbolName
            var fontSize: CGFloat = 20
            var fontWeight: UIFont.Weight = .regular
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
                symbolWeight = .medium
            case .returnKey:
                let appearance = ReturnKeyAppearance.resolve(
                    returnKeyType: returnKeyType,
                    isComposing: isComposing,
                    isEnglish: isEnglish
                )
                displayTitle = appearance.title
                sfSymbolName = appearance.sfSymbolName
                fontSize = appearance.fontSize
                fontWeight = appearance.fontWeight
                isAccent = appearance.isAccent
                symbolSize = 21
                symbolWeight = .medium
                cap.accessibilityLabel = appearance.accessibilityLabel
            case .insert(let s) where cell.isFunctionStyle:
                // Use typographically crisp mathematical minus sign visually while inserting "-"
                if s == "-" { displayTitle = "−" }
                fontSize = (s == ".") ? 19.5 : 17.5
            default:
                fontSize = 20
            }

            cap.configure(
                title: displayTitle,
                sfSymbolName: sfSymbolName,
                pressedSfSymbolName: pressedSymbol,
                symbolPointSize: symbolSize,
                symbolWeight: symbolWeight,
                fontSize: fontSize,
                fontWeight: fontWeight,
                cornerRadius: radius,
                isFunction: cell.isFunctionStyle,
                isAccent: isAccent,
                matchesLetters: !cell.isFunctionStyle,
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
        case .delete:
            if let actionDelegate { actionDelegate.layoutDidDeleteSingle() }
            else { delegate?.drawerDidDeleteSingle() }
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
    private var returnKeyType: UIReturnKeyType = .default
    private var isEnglish: Bool = false

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        for id in [deleteID, spaceID, returnID] {
            let cap = KeyCapView(id: id)
            addSubview(cap)
            keyViews[id] = cap
        }
        refreshKeys()
    }

    func apply(
        theme: KeyboardThemeTokens,
        isComposing: Bool,
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false
    ) {
        let themeChanged = self.currentTheme != theme
        guard themeChanged || self.isComposing != isComposing
                || self.returnKeyType != returnKeyType
                || self.isEnglish != isEnglish else { return }
        self.currentTheme = theme
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.isEnglish = isEnglish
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
            symbolWeight: .medium,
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
        let appearance = ReturnKeyAppearance.resolve(
            returnKeyType: returnKeyType,
            isComposing: isComposing,
            isEnglish: isEnglish
        )
        keyViews[returnID]?.configure(
            title: appearance.title,
            sfSymbolName: appearance.sfSymbolName,
            symbolPointSize: 21,
            symbolWeight: .medium,
            fontSize: appearance.fontSize,
            fontWeight: appearance.fontWeight,
            cornerRadius: radius,
            isFunction: true,
            isAccent: appearance.isAccent,
            theme: currentTheme
        )
        keyViews[returnID]?.accessibilityLabel = appearance.accessibilityLabel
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
            hapticStrength: hapticStrength,
            soundEnabled: soundEnabled,
            soundVolume: soundVolume,
            kind: .modifier,
            hasFullAccess: hasFullAccess
        )
    }
}

// MARK: - Symbol Drawer

@MainActor
public final class SymbolDrawerView: UIView {
    public weak var delegate: KeyboardDrawerDelegate?
    public var actionDelegate: KeyboardLayoutActionDelegate? {
        get { rightRail.actionDelegate }
        set { rightRail.actionDelegate = newValue }
    }

    private let categories: [SymbolCategory]
    private var selectedCategoryIndex = 0
    private var hasAppliedTheme = false
    private var theme: KeyboardThemeTokens = .light
    private var catButtons: [SymbolCategoryKey] = []
    private lazy var backButton = SymbolCategoryKey(
        title: "返回",
        fontSize: 15,
        fontWeight: .regular,
        usesPrimaryCornerRadius: true
    ) { [weak self] in
        guard let self else { return }
        self.rightRail.triggerModifierFeedback()
        self.delegate?.drawerDidClose()
    }
    private let rightRail: SymbolRightRailView
    var keyLayout: BaseTouchKeyboardView { rightRail }
    private let emoji: Bool
    var symbolCandidates: UIView { symbolGrid }
    private lazy var symbolGrid = SymbolGridView(emoji: emoji) { [weak self] symbol in
        guard let self, !self.isHidden else { return }
        self.delegate?.drawerDidInsertText(symbol)
    }

    public override convenience init(frame: CGRect) {
        self.init(frame: frame, emoji: false)
    }

    init(frame: CGRect, emoji: Bool) {
        self.emoji = emoji
        self.rightRail = SymbolRightRailView()
        categories = emoji ? LayoutDefinitions.emojiCategories : LayoutDefinitions.symbolCategories
        super.init(frame: frame)
        addSubview(symbolGrid)
        symbolGrid.scrollToStart(replacing: categories[0].symbols)

        addSubview(backButton)

        for (idx, cat) in categories.enumerated() {
            let btn = SymbolCategoryKey(title: cat.name) { [weak self] in
                self?.selectCategory(at: idx)
            }
            btn.isSelected = idx == 0
            addSubview(btn)
            catButtons.append(btn)
        }
        addSubview(rightRail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue {
                rightRail.cancelActiveTouches()
                symbolGrid.cancelPresses()
            }
        }
    }

    public func syncTouchSettings(
        haptics: Bool,
        hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength,
        sound: Bool,
        soundVolume: Double = PreferencesStore.defaultKeySoundVolume,
        trackpad: Bool,
        hasFullAccess: Bool = false
    ) {
        rightRail.hapticsEnabled = haptics
        rightRail.hapticStrength = hapticStrength
        rightRail.soundEnabled = sound
        rightRail.soundVolume = soundVolume
        rightRail.trackpadEnabled = trackpad
        rightRail.hasFullAccess = hasFullAccess
    }

    public func apply(
        theme: KeyboardThemeTokens,
        isComposing: Bool = false,
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false
    ) {
        rightRail.apply(
            theme: theme,
            isComposing: isComposing,
            returnKeyType: returnKeyType,
            isEnglish: isEnglish
        )
        guard !hasAppliedTheme || self.theme != theme else { return }
        hasAppliedTheme = true
        self.theme = theme
        symbolGrid.apply(theme: theme)
        // One fixed face behind the recycled cells preserves their 1% touch fill.
        symbolCandidates.backgroundColor = theme.isSeamlessGrid ? theme.gridFace : .clear
        for button in catButtons { button.apply(theme: theme) }
        backButton.apply(theme: theme)
        setNeedsLayout()
    }

    private func selectCategory(at index: Int) {
        if selectedCategoryIndex != index {
            catButtons[selectedCategoryIndex].isSelected = false
            selectedCategoryIndex = index
            catButtons[index].isSelected = true
            symbolGrid.scrollToStart(replacing: categories[index].symbols)
        } else {
            symbolGrid.scrollToStart()
        }
        rightRail.triggerModifierFeedback()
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
        symbolGrid.frame = expandedCenter
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(KeyboardGrid.sharedEdgePoint(point), with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if point.x >= symbolGrid.frame.maxX {
            let railPoint = rightRail.convert(point, from: self)
            if let target = rightRail.touchTarget(at: railPoint) { return target }
        }
        if point.x <= symbolGrid.frame.minX {
            for button in [backButton as UIView] + catButtons {
                let local = button.convert(point, from: self)
                if button.point(inside: local, with: event) {
                    return button
                }
            }
        }
        if symbolGrid.frame.width > 0, symbolGrid.frame.height > 0 {
            let clamped = CGPoint(
                x: min(max(point.x, symbolGrid.frame.minX), max(symbolGrid.frame.minX, symbolGrid.frame.maxX - 0.5)),
                y: min(max(point.y, symbolGrid.frame.minY), max(symbolGrid.frame.minY, symbolGrid.frame.maxY - 0.5))
            )
            return symbolGrid.hitTest(symbolGrid.convert(clamped, from: self), with: event)
        }
        return nil
    }
}

// MARK: - Text List Right Rail (Delete / Clear or Space / Return / Back)

@MainActor
final class TextListRightRailView: BaseTouchKeyboardView {
    var onClear: (() -> Void)?
    var onClose: (() -> Void)?

    private let deleteID = "list.del"
    private let midID = "list.mid"
    private let returnID = "list.ret"
    private let backID = "list.back"

    private var isClipboard: Bool = false
    private var hasItems: Bool = false
    private var isComposing: Bool = false
    private var returnKeyType: UIReturnKeyType = .default
    private var isEnglish: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        for id in [deleteID, midID, returnID, backID] {
            let cap = KeyCapView(id: id)
            addSubview(cap)
            keyViews[id] = cap
        }
        refreshKeys()
    }

    func apply(
        theme: KeyboardThemeTokens,
        isClipboard: Bool,
        hasItems: Bool,
        isComposing: Bool,
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false
    ) {
        let themeChanged = self.currentTheme != theme
        guard themeChanged || self.isClipboard != isClipboard || self.hasItems != hasItems
                || self.isComposing != isComposing
                || self.returnKeyType != returnKeyType
                || self.isEnglish != isEnglish else { return }
        if self.isClipboard != isClipboard || self.hasItems != hasItems { cancelActiveTouches() }
        self.currentTheme = theme
        self.isClipboard = isClipboard
        self.hasItems = hasItems
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.isEnglish = isEnglish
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
            symbolWeight: .medium,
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
        let appearance = ReturnKeyAppearance.resolve(
            returnKeyType: returnKeyType,
            isComposing: isComposing,
            isEnglish: isEnglish,
            compact: true
        )
        keyViews[returnID]?.configure(
            title: appearance.title,
            sfSymbolName: appearance.sfSymbolName,
            symbolPointSize: 19.5,
            symbolWeight: .medium,
            fontSize: appearance.fontSize,
            fontWeight: appearance.fontWeight,
            cornerRadius: radius,
            isFunction: true,
            isAccent: appearance.isAccent,
            theme: currentTheme
        )
        keyViews[returnID]?.accessibilityLabel = appearance.accessibilityLabel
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

    override func requiresReleaseInside(_ keyID: String) -> Bool {
        isClipboard && keyID == midID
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
    private var returnKeyType: UIReturnKeyType = .default
    private var isEnglish: Bool = false
    private var theme: KeyboardThemeTokens = .light

    private let cardGlass = GlassSurfaceView(usesLiveGlass: false)
    private let listClipView = UIView()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let rightRail = TextListRightRailView()
    var keyLayout: BaseTouchKeyboardView { rightRail }
    var contentSurface: UIView { cardGlass }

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
        notice.font = .systemFont(ofSize: 12, weight: .medium)
        notice.textAlignment = .center
        notice.layer.cornerCurve = .continuous
        notice.layer.masksToBounds = true
        notice.isHidden = true
        addSubview(notice)
        ClipboardHub.shared.$items.receive(on: RunLoop.main).sink { [weak self] rows in
            guard let self, isClipboard, !isHidden, snapshot != rows else { return }
            rightRail.cancelActiveTouches()
            snapshot = rows
            items = rows.map(\.label)
            emptyLabel.isHidden = !rows.isEmpty
            tableView.isHidden = rows.isEmpty
            rightRail.apply(
                theme: theme,
                isClipboard: true,
                hasItems: !rows.isEmpty,
                isComposing: isComposing,
                returnKeyType: returnKeyType,
                isEnglish: isEnglish
            )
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

    public override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue { rightRail.cancelActiveTouches() }
        }
    }

    public func syncTouchSettings(
        haptics: Bool,
        hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength,
        sound: Bool,
        soundVolume: Double = PreferencesStore.defaultKeySoundVolume,
        trackpad: Bool,
        hasFullAccess: Bool = false
    ) {
        rightRail.hapticsEnabled = haptics
        rightRail.hapticStrength = hapticStrength
        rightRail.soundEnabled = sound
        rightRail.soundVolume = soundVolume
        rightRail.trackpadEnabled = trackpad
        rightRail.hasFullAccess = hasFullAccess
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(KeyboardGrid.sharedEdgePoint(point), with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let rightSplitX = (listClipView.frame.maxX + rightRail.frame.minX) * 0.5
        if point.x >= rightSplitX {
            let railPoint = rightRail.convert(point, from: self)
            if let target = rightRail.touchTarget(at: railPoint) { return target }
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
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false,
        theme: KeyboardThemeTokens
    ) {
        let wasSeamless = self.theme.isSeamlessGrid
        let rows = isClipboard ? ClipboardHub.shared.items : []
        let items = isClipboard ? rows.map(\.label) : items
        let contentChanged = self.isClipboard != isClipboard || self.items != items || snapshot != rows
        let needsReload = contentChanged || self.theme != theme
        if contentChanged {
            rightRail.cancelActiveTouches()
            tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        }
        snapshot = rows
        self.items = items
        notice.isHidden = true
        self.emptyMessage = emptyMessage
        self.isClipboard = isClipboard
        self.isComposing = isComposing
        self.returnKeyType = returnKeyType
        self.isEnglish = isEnglish
        self.theme = theme

        let isSeamless = theme.isSeamlessGrid
        let radius: CGFloat = isSeamless ? 0 : min(15, CGFloat(theme.drawerCornerRadius) + 3)
        // One fixed face behind the table preserves each row cell's 1% touch fill.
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

        notice.backgroundColor = theme.isDark
            ? UIColor(white: 0.22, alpha: 0.96)
            : UIColor(white: 0.14, alpha: 0.90)
        notice.textColor = .white

        rightRail.apply(
            theme: theme,
            isClipboard: isClipboard,
            hasItems: !items.isEmpty,
            isComposing: isComposing,
            returnKeyType: returnKeyType,
            isEnglish: isEnglish
        )
        if needsReload { tableView.reloadData() }
        if wasSeamless != isSeamless { setNeedsLayout() }
    }

    public func apply(
        theme: KeyboardThemeTokens,
        isComposing: Bool = false,
        returnKeyType: UIReturnKeyType = .default,
        isEnglish: Bool = false
    ) {
        guard self.theme != theme || self.isComposing != isComposing
                || self.returnKeyType != returnKeyType
                || self.isEnglish != isEnglish else { return }
        update(
            items: items,
            emptyMessage: emptyMessage,
            isClipboard: isClipboard,
            isComposing: isComposing,
            returnKeyType: returnKeyType,
            isEnglish: isEnglish,
            theme: theme
        )
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 28, bounds.height > 21 else { return }

        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let grid = KeyboardGrid(size: bounds.size, scale: scale, gap: theme.isSeamlessGrid ? 0 : KeyboardGrid.gap)
        let cardRect = grid.frame(row: 0, col: 0, rowSpan: 4, colSpan: 4)
        cardGlass.frame = cardRect
        listClipView.frame = cardRect
        let noticeInset: CGFloat = 10
        let noticeH: CGFloat = 28
        notice.frame = CGRect(
            x: cardRect.minX + noticeInset,
            y: cardRect.maxY - noticeH - 8,
            width: max(0, cardRect.width - noticeInset * 2),
            height: noticeH
        )
        notice.layer.cornerRadius = noticeH * 0.5
        tableView.frame = listClipView.bounds
        emptyLabel.frame = listClipView.bounds.insetBy(dx: 16, dy: 0)

        rightRail.frame = grid.frame(row: 0, col: 4, rowSpan: 4)
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 42 }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: ListRowCell.reuseID, for: indexPath) as? ListRowCell else {
            return UITableViewCell()
        }
        if isClipboard && snapshot.indices.contains(indexPath.row) {
            let row = snapshot[indexPath.row]
            let thumb: UIImage? = row.image ? ClipboardHub.shared.thumbnail(row.id).flatMap(UIImage.init(data:)) : nil
            cell.configure(
                text: String(row.label.prefix(120)),
                showDivider: indexPath.row < snapshot.count - 1,
                isPinned: row.pinned,
                thumbnail: thumb,
                theme: theme
            )
            if indexPath.row == snapshot.count - 1 && ClipboardHub.shared.more {
                DispatchQueue.main.async { ClipboardHub.shared.moreItems() }
            }
            return cell
        }
        cell.configure(
            text: items[indexPath.row],
            showDivider: indexPath.row < items.count - 1,
            isPinned: false,
            thumbnail: nil,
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

// MARK: - Quick Settings Drawer (Compact Action Pills + 2x2 Liquid Capsule Sliders)

@MainActor
public final class QuickSettingsDrawerView: UIView {
    public weak var delegate: KeyboardDrawerDelegate?
    public var hasFullAccess: Bool = false

    private let preferences: PreferencesStore
    private let haptic = HapticController.shared
    private var theme: KeyboardThemeTokens = .light

    private let surfaceView = UIView()
    private let headerDivider = CALayer()
    private let modeButtons: [(mode: InputMode, button: QuickModeTabButton)] = InputMode.allCases.map {
        ($0, QuickModeTabButton())
    }
    private let doneButton = UIButton(type: .custom)

    private let styleButton = QuickActionPillButton()
    private let transitionButton = QuickActionPillButton()
    private let appSettingsButton = QuickActionPillButton()

    private let soundSlider = QuickCapsuleSlider(
        symbolName: "speaker.wave.2",
        title: "声音",
        minValue: 0,
        maxValue: 10,
        stepValue: 1,
        valueFormatter: { value in
            let step = Int(value.rounded())
            return step <= 0 ? "无" : "\(step * 10)%"
        }
    )
    private let hapticSlider = QuickCapsuleSlider(
        symbolName: "iphone.radiowaves.left.and.right",
        title: "触感",
        minValue: 0,
        maxValue: 4,
        stepValue: 1,
        valueFormatter: { value in
            let level = Int(value.rounded())
            return level <= 0 ? "无" : HapticStrength.clamped(level).title
        }
    )
    private let fontSizeSlider = QuickCapsuleSlider(
        symbolName: "textformat.size",
        title: "字号",
        minValue: PreferencesStore.minCandidateFontSize,
        maxValue: PreferencesStore.maxCandidateFontSize,
        stepValue: PreferencesStore.candidateFontSizeStep
    )
    private let heightSlider = QuickCapsuleSlider(
        symbolName: "arrow.up.and.down",
        title: "高度",
        minValue: PreferencesStore.minKeyboardHeight,
        maxValue: PreferencesStore.maxKeyboardHeight,
        stepValue: PreferencesStore.keyboardHeightStep,
        valueFormatter: { value in
            abs(value - PreferencesStore.defaultKeyboardHeight) < 0.5
                ? "默认"
                : "\(Int(value.rounded()))"
        }
    )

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
            haptic.prepare(strength: preferences.hapticStrength)
        }
    }

    private func setup() {
        surfaceView.isUserInteractionEnabled = false
        surfaceView.layer.cornerCurve = .continuous
        addSubview(surfaceView)
        layer.addSublayer(headerDivider)

        for (mode, button) in modeButtons {
            button.accessibilityIdentifier = "quickSettings.mode.\(mode.rawValue)"
            button.installKeyboardPress { [weak self, weak button] in
                guard let self else { return }
                if self.preferences.toggleModeEnabled(mode) {
                    self.triggerFeedback()
                    self.refresh()
                    self.delegate?.drawerDidUpdatePreferences()
                } else {
                    button?.nudge()
                }
            }
            addSubview(button)
        }

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        doneButton.accessibilityIdentifier = "quickSettings.done"
        doneButton.installKeyboardPress { [weak self] in
            self?.delegate?.drawerDidClose()
        }
        addSubview(doneButton)

        styleButton.accessibilityIdentifier = "quickSettings.style.toggle"
        styleButton.installKeyboardPress { [weak self] in
            guard let self else { return }
            self.preferences.visualStyle = self.preferences.visualStyle.nextStyle
            self.triggerFeedback()
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(styleButton)

        transitionButton.accessibilityIdentifier = "quickSettings.transition.cycle"
        transitionButton.installKeyboardPress { [weak self] in
            guard let self else { return }
            self.preferences.panelTransitionStyle = self.preferences.panelTransitionStyle.nextStyle
            self.triggerFeedback()
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(transitionButton)

        appSettingsButton.accessibilityIdentifier = "quickSettings.openAppSettings"
        appSettingsButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.triggerFeedback()
            self.delegate?.drawerDidClose()
            self.delegate?.drawerDidRequestOpenAppSettings()
        }, for: .touchUpInside)
        addSubview(appSettingsButton)

        soundSlider.accessibilityIdentifier = "quickSettings.sound"
        soundSlider.onIconTap = { [weak self] in
            guard let self else { return }
            self.preferences.enableKeySound.toggle()
            if self.preferences.enableKeySound {
                self.haptic.triggerSound(
                    volume: self.preferences.keySoundVolume,
                    kind: .character,
                    hasFullAccess: self.hasFullAccess
                )
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        soundSlider.onValueChanged = { [weak self] raw in
            guard let self else { return }
            let step = Int(raw.rounded())
            if step <= 0 {
                self.preferences.enableKeySound = false
            } else {
                self.preferences.enableKeySound = true
                self.preferences.keySoundVolume = Double(step) / 10.0
                self.haptic.triggerSound(
                    volume: self.preferences.keySoundVolume,
                    kind: .character,
                    hasFullAccess: self.hasFullAccess
                )
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(soundSlider)

        hapticSlider.accessibilityIdentifier = "quickSettings.haptic"
        hapticSlider.onIconTap = { [weak self] in
            guard let self else { return }
            self.preferences.enableHaptics.toggle()
            if self.preferences.enableHaptics {
                self.haptic.triggerImpact(strength: self.preferences.hapticStrength)
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        hapticSlider.onValueChanged = { [weak self] raw in
            guard let self else { return }
            let level = Int(raw.rounded())
            if level <= 0 {
                self.preferences.enableHaptics = false
            } else {
                let strength = HapticStrength.clamped(level)
                self.preferences.enableHaptics = true
                self.preferences.hapticStrength = strength
                self.haptic.triggerImpact(strength: strength)
            }
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(hapticSlider)

        fontSizeSlider.accessibilityIdentifier = "quickSettings.fontSize"
        fontSizeSlider.onValueChanged = { [weak self] newSize in
            guard let self else { return }
            self.preferences.candidateFontSize = newSize
            self.triggerFeedback()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(fontSizeSlider)

        heightSlider.accessibilityIdentifier = "quickSettings.height"
        heightSlider.onIconTap = { [weak self] in
            guard let self else { return }
            self.preferences.keyboardHeight = PreferencesStore.defaultKeyboardHeight
            self.triggerFeedback()
            self.refresh()
            self.delegate?.drawerDidUpdatePreferences()
        }
        heightSlider.onValueChanged = { [weak self] newHeight in
            guard let self else { return }
            self.preferences.keyboardHeight = newHeight
            self.triggerFeedback()
            self.delegate?.drawerDidUpdatePreferences()
        }
        addSubview(heightSlider)
    }

    private func triggerFeedback() {
        haptic.triggerKeyTap(
            hapticsEnabled: preferences.enableHaptics,
            hapticStrength: preferences.hapticStrength,
            soundEnabled: preferences.enableKeySound,
            soundVolume: preferences.keySoundVolume,
            kind: .modifier,
            hasFullAccess: hasFullAccess
        )
    }

    public func apply(theme: KeyboardThemeTokens) {
        let wasSeamless = self.theme.isSeamlessGrid
        self.theme = theme
        refresh()
        if wasSeamless != theme.isSeamlessGrid {
            setNeedsLayout()
        }
    }

    private static func modeTitle(for mode: InputMode) -> String {
        switch mode {
        case .t9: return "九宫格"
        case .pinyin26: return "全拼"
        case .english: return "英文"
        case .wubi86: return "五笔"
        }
    }

    private func refresh() {
        let isSeamless = theme.isSeamlessGrid
        let isDark = theme.isDark
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let hairlineW = 1.0 / scale

        if isSeamless {
            surfaceView.backgroundColor = UIColor(theme.keyBackground)
            surfaceView.layer.cornerRadius = 0
            surfaceView.layer.borderWidth = 0
            surfaceView.layer.shadowOpacity = 0
        } else {
            surfaceView.backgroundColor = isDark
                ? UIColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 0.96)
                : UIColor(white: 1.0, alpha: 0.97)
            surfaceView.layer.cornerRadius = 15
            surfaceView.layer.borderWidth = hairlineW
            surfaceView.layer.borderColor = (isDark
                ? UIColor.white.withAlphaComponent(0.12)
                : UIColor(theme.keyBorder).withAlphaComponent(0.09)).cgColor
            surfaceView.layer.shadowColor = UIColor.black.cgColor
            surfaceView.layer.shadowOpacity = isDark ? 0.32 : 0.08
            surfaceView.layer.shadowRadius = 6
            surfaceView.layer.shadowOffset = CGSize(width: 0, height: 2)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        headerDivider.backgroundColor = UIColor(theme.hairlineDivider).cgColor
        CATransaction.commit()

        let enabledSet = Set(preferences.enabledModes)
        for (mode, button) in modeButtons {
            button.configure(
                title: Self.modeTitle(for: mode),
                isOn: enabledSet.contains(mode),
                theme: theme
            )
        }

        doneButton.backgroundColor = theme.controlUnderlay
        doneButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .semibold)
        doneButton.setTitleColor(UIColor(theme.accentBackground), for: .normal)

        let isStyleSeamless = preferences.visualStyle == .seamlessGrid
        styleButton.configure(
            symbol: isStyleSeamless ? "squareshape.split.2x2" : "square.grid.2x2",
            title: preferences.visualStyle.displayName,
            theme: theme
        )
        transitionButton.configure(
            symbol: preferences.panelTransitionStyle == .none ? "bolt.slash" : "sparkles",
            title: preferences.panelTransitionStyle.shortTitle,
            theme: theme
        )
        appSettingsButton.configure(
            symbol: "gearshape",
            title: "更多设置",
            theme: theme
        )

        let soundStep = preferences.enableKeySound
            ? max(1, min(10, Int((preferences.keySoundVolume * 10.0).rounded())))
            : 0
        soundSlider.configure(
            value: Double(soundStep),
            symbolName: preferences.enableKeySound ? "speaker.wave.2" : "speaker.slash",
            isMuted: !preferences.enableKeySound,
            theme: theme
        )

        let hapticLevel = preferences.enableHaptics ? preferences.hapticStrength.rawValue : 0
        hapticSlider.configure(
            value: Double(hapticLevel),
            isMuted: !preferences.enableHaptics,
            theme: theme
        )

        fontSizeSlider.configure(value: preferences.candidateFontSize, theme: theme)
        heightSlider.configure(value: preferences.keyboardHeight, theme: theme)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 40, h > 40 else { return }

        let isSeamless = theme.isSeamlessGrid
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        let insetX: CGFloat = isSeamless ? 0 : 2
        let panelRect = KeyboardThemeResolver.pixelAlign(
            CGRect(x: insetX, y: 0, width: w - insetX * 2, height: h),
            scale: scale
        )
        surfaceView.frame = panelRect

        let padX: CGFloat = 16
        let contentX = panelRect.minX + padX
        let contentW = max(120, panelRect.width - padX * 2)

        // Row 1: Top mode capsule tabs + Accent Done
        let topH: CGFloat = min(40, max(32, h * 0.19))
        let doneW: CGFloat = 46
        doneButton.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: panelRect.maxX - padX - doneW, y: panelRect.minY + 4, width: doneW, height: topH - 6),
            scale: scale
        )

        let modesAvailW = max(120, doneButton.frame.minX - contentX - 8)
        let modeGap: CGFloat = 4
        let modeSlotW = min(56, (modesAvailW - modeGap * CGFloat(max(0, modeButtons.count - 1))) / CGFloat(max(1, modeButtons.count)))
        let tabH: CGFloat = min(28, max(24, topH - 10))
        let tabY = panelRect.minY + (topH - tabH) * 0.5
        for (i, item) in modeButtons.enumerated() {
            let x = contentX + CGFloat(i) * (modeSlotW + modeGap)
            item.button.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: x, y: tabY, width: modeSlotW, height: tabH),
                scale: scale
            )
        }

        let px = 1.0 / scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        headerDivider.frame = CGRect(
            x: contentX,
            y: KeyboardThemeResolver.pixelAlign(panelRect.minY + topH, scale: scale),
            width: contentW,
            height: px
        )
        CATransaction.commit()

        // Remaining body: 1 compact action row + 2x2 capsule sliders
        let colGap: CGFloat = 10
        let colW = max(80, (contentW - colGap) * 0.5)
        let bodyTop = panelRect.minY + topH + 6
        let bottomPad: CGFloat = min(14, max(8, h * 0.055))
        let availH = max(112, panelRect.maxY - bottomPad - bodyTop)
        let rowGap: CGFloat = min(10, max(7, availH * 0.065))
        let actionH: CGFloat = min(36, max(30, (availH - rowGap * 2) * 0.30))
        let sliderH: CGFloat = min(38, max(32, (availH - rowGap * 2 - actionH) * 0.5))
        let stackH = actionH + rowGap + sliderH + rowGap + sliderH
        let stackY = bodyTop + max(0, (availH - stackH) * 0.5)

        // Row 2: Style + Transition + More Settings action pills
        let actionGap: CGFloat = 8
        let actionW = max(72, (contentW - actionGap * 2) / 3.0)
        styleButton.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX, y: stackY, width: actionW, height: actionH),
            scale: scale
        )
        transitionButton.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX + actionW + actionGap, y: stackY, width: actionW, height: actionH),
            scale: scale
        )
        appSettingsButton.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX + (actionW + actionGap) * 2, y: stackY, width: actionW, height: actionH),
            scale: scale
        )

        // Row 3: Sound & Haptic capsule sliders
        let row3Y = stackY + actionH + rowGap
        soundSlider.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX, y: row3Y, width: colW, height: sliderH),
            scale: scale
        )
        hapticSlider.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX + colW + colGap, y: row3Y, width: colW, height: sliderH),
            scale: scale
        )

        // Row 4: Font Size & Keyboard Height capsule sliders
        let row4Y = row3Y + sliderH + rowGap
        fontSizeSlider.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX, y: row4Y, width: colW, height: sliderH),
            scale: scale
        )
        heightSlider.frame = KeyboardThemeResolver.pixelAlign(
            CGRect(x: contentX + colW + colGap, y: row4Y, width: colW, height: sliderH),
            scale: scale
        )
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, bounds.contains(point) else { return hit }
        return edgeHitTest(point, with: event) ?? hit
    }

    func edgeHitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if point.y <= doneButton.frame.maxY + 4 {
            if point.x >= doneButton.frame.minX - 10 { return doneButton }
            return modeButtons.map(\.button).min { abs($0.center.x - point.x) < abs($1.center.x - point.x) }
        }
        let splitX = (soundSlider.frame.maxX + hapticSlider.frame.minX) * 0.5
        let isLeft = point.x < splitX
        if point.y < (styleButton.frame.maxY + soundSlider.frame.minY) * 0.5 {
            return [styleButton, transitionButton, appSettingsButton].min {
                abs($0.center.x - point.x) < abs($1.center.x - point.x)
            }
        }
        if point.y < (soundSlider.frame.maxY + fontSizeSlider.frame.minY) * 0.5 {
            return isLeft ? soundSlider : hapticSlider
        }
        return isLeft ? fontSizeSlider : heightSlider
    }
}

/// Compact tinted capsule mode toggle button.
@MainActor
private final class QuickModeTabButton: UIControl {
    private let pillView = UIView()
    private let titleLabel = UILabel()

    override var isHighlighted: Bool {
        didSet {
            pillView.alpha = isHighlighted ? 0.65 : 1.0
            titleLabel.alpha = isHighlighted ? 0.65 : 1.0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true

        pillView.isUserInteractionEnabled = false
        pillView.layer.cornerCurve = .continuous
        addSubview(pillView)

        titleLabel.isUserInteractionEnabled = false
        titleLabel.textAlignment = .center
        addSubview(titleLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        pillView.frame = bounds
        pillView.layer.cornerRadius = bounds.height * 0.5
        titleLabel.frame = bounds
    }

    func nudge() {
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0, -3, 3, -2, 2, 0]
        anim.duration = 0.22
        layer.add(anim, forKey: "nudge")
    }

    func configure(title: String, isOn: Bool, theme: KeyboardThemeTokens) {
        backgroundColor = theme.controlUnderlay
        let accent = UIColor(theme.accentBackground)
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 12.5, weight: isOn ? .semibold : .regular)
        titleLabel.textColor = isOn
            ? accent
            : UIColor(theme.secondaryText).withAlphaComponent(0.68)
        pillView.backgroundColor = isOn
            ? accent.withAlphaComponent(theme.isDark ? 0.22 : 0.12)
            : .clear
        accessibilityLabel = title
        accessibilityTraits = isOn ? [.button, .selected] : [.button]
        setNeedsLayout()
    }
}

/// Compact capsule action button matching the liquid capsule slider row.
@MainActor
private final class QuickActionPillButton: UIControl {
    private let pillView = UIView()
    private let stackView = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            UIView.animate(withDuration: 0.12) {
                self.pillView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
                self.pillView.alpha = self.isHighlighted ? 0.72 : 1.0
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true

        pillView.isUserInteractionEnabled = false
        pillView.layer.cornerCurve = .continuous
        addSubview(pillView)

        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 6
        stackView.isUserInteractionEnabled = false
        pillView.addSubview(stackView)

        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        stackView.addArrangedSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.isUserInteractionEnabled = false
        stackView.addArrangedSubview(titleLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        pillView.frame = bounds
        pillView.layer.cornerRadius = bounds.height * 0.5
        let size = stackView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        stackView.frame = CGRect(
            x: (bounds.width - size.width) * 0.5,
            y: (bounds.height - size.height) * 0.5,
            width: size.width,
            height: size.height
        )
    }

    func configure(symbol: String, title: String, theme: KeyboardThemeTokens) {
        backgroundColor = theme.controlUnderlay
        let isDark = theme.isDark
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        pillView.backgroundColor = isDark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor(red: 0.949, green: 0.957, blue: 0.969, alpha: 1.0)
        pillView.layer.borderWidth = 1.0 / scale
        pillView.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.11)
            : UIColor(theme.keyBorder).withAlphaComponent(0.08)).cgColor
        iconView.image = UIImage(systemName: symbol, withConfiguration: Self.symbolConfig)
        iconView.tintColor = UIColor(theme.primaryText)
        titleLabel.text = title
        titleLabel.textColor = UIColor(theme.primaryText)
        accessibilityLabel = title
        accessibilityTraits = [.button]
        setNeedsLayout()
    }
}

/// Liquid-fill horizontal capsule slider: drag anywhere to adjust smoothly, tap left icon to toggle mute (when supported),
/// or tap left/right half to step by 1 unit.
@MainActor
private final class QuickCapsuleSlider: UIView {
    var onValueChanged: ((Double) -> Void)?
    var onIconTap: (() -> Void)?

    private let minValue: Double
    private let maxValue: Double
    private let stepValue: Double
    private let valueFormatter: (Double) -> String
    private var currentValue: Double
    private var isMuted: Bool = false

    private let clipView = UIView()
    private let baseIconView = UIImageView()
    private let baseTitleLabel = UILabel()
    private let baseValueLabel = UILabel()

    private let fillView = UIView()
    private let fillIconView = UIImageView()
    private let fillTitleLabel = UILabel()
    private let fillValueLabel = UILabel()

    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)

    init(
        symbolName: String,
        title: String,
        minValue: Double,
        maxValue: Double,
        stepValue: Double,
        valueFormatter: @escaping (Double) -> String = { "\(Int($0.rounded()))" }
    ) {
        self.minValue = minValue
        self.maxValue = maxValue
        self.stepValue = stepValue
        self.valueFormatter = valueFormatter
        self.currentValue = minValue
        super.init(frame: .zero)

        isAccessibilityElement = true
        accessibilityLabel = title

        clipView.isUserInteractionEnabled = false
        clipView.clipsToBounds = true
        clipView.layer.cornerCurve = .continuous
        addSubview(clipView)

        let image = UIImage(systemName: symbolName, withConfiguration: Self.symbolConfig)
        for icon in [baseIconView, fillIconView] {
            icon.isUserInteractionEnabled = false
            icon.image = image
            icon.contentMode = .scaleAspectFit
        }
        for label in [baseTitleLabel, fillTitleLabel] {
            label.isUserInteractionEnabled = false
            label.text = title
            label.font = .systemFont(ofSize: 12, weight: .medium)
        }
        for label in [baseValueLabel, fillValueLabel] {
            label.isUserInteractionEnabled = false
            label.textAlignment = .right
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        }

        clipView.addSubview(baseIconView)
        clipView.addSubview(baseTitleLabel)
        clipView.addSubview(baseValueLabel)

        fillView.isUserInteractionEnabled = false
        fillView.clipsToBounds = true
        fillView.layer.cornerCurve = .continuous
        clipView.addSubview(fillView)
        fillView.addSubview(fillIconView)
        fillView.addSubview(fillTitleLabel)
        fillView.addSubview(fillValueLabel)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let x = gesture.location(in: self).x
        let usableW = max(1, bounds.width - 16)
        let ratio = Double(max(0, min(usableW, x - 8)) / usableW)
        let raw = minValue + ratio * (maxValue - minValue)
        let snapped = (raw / stepValue).rounded() * stepValue
        apply(snapped, animated: false)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: self).x
        if onIconTap != nil && x < 36 {
            onIconTap?()
            return
        }
        let delta = x < bounds.midX ? -stepValue : stepValue
        apply(currentValue + delta, animated: true)
    }

    private func apply(_ raw: Double, animated: Bool) {
        let clamped = min(maxValue, max(minValue, raw))
        guard clamped != currentValue else { return }
        currentValue = clamped
        let text = valueFormatter(clamped)
        baseValueLabel.text = text
        fillValueLabel.text = text
        accessibilityValue = text
        if animated {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut]) {
                self.layoutFill()
            }
        } else {
            layoutFill()
        }
        onValueChanged?(clamped)
    }

    func configure(
        value: Double,
        symbolName: String? = nil,
        isMuted: Bool = false,
        theme: KeyboardThemeTokens
    ) {
        backgroundColor = theme.controlUnderlay
        currentValue = min(maxValue, max(minValue, value))
        self.isMuted = isMuted
        let isDark = theme.isDark
        let accent = UIColor(theme.accentBackground)
        let accentInk = UIColor(theme.accentText)

        if let symbolName {
            let image = UIImage(systemName: symbolName, withConfiguration: Self.symbolConfig)
            baseIconView.image = image
            fillIconView.image = image
        }

        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        clipView.backgroundColor = isDark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor(red: 0.949, green: 0.957, blue: 0.969, alpha: 1.0)
        clipView.layer.borderWidth = 1.0 / scale
        clipView.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.11)
            : UIColor(theme.keyBorder).withAlphaComponent(0.08)).cgColor

        let mutedText = UIColor(theme.secondaryText).withAlphaComponent(0.62)
        baseIconView.tintColor = isMuted ? mutedText : accent
        baseTitleLabel.textColor = isMuted ? mutedText : UIColor(theme.secondaryText)
        baseValueLabel.textColor = isMuted ? mutedText : UIColor(theme.primaryText)

        fillView.backgroundColor = accent
        fillIconView.tintColor = accentInk
        fillTitleLabel.textColor = accentInk
        fillValueLabel.textColor = accentInk

        let text = valueFormatter(currentValue)
        baseValueLabel.text = text
        fillValueLabel.text = text
        accessibilityValue = text
        layoutFill()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let w = bounds.width
        clipView.frame = bounds
        clipView.layer.cornerRadius = h * 0.5

        let padX: CGFloat = 11
        let fillInset: CGFloat = 2
        let iconFrame = CGRect(x: padX, y: (h - 14) * 0.5, width: 14, height: 14)
        let valueFrame = CGRect(x: w - padX - 38, y: 0, width: 38, height: h)
        let titleX = iconFrame.maxX + 5
        let titleFrame = CGRect(x: titleX, y: 0, width: max(0, valueFrame.minX - titleX - 4), height: h)

        baseIconView.frame = iconFrame
        baseTitleLabel.frame = titleFrame
        baseValueLabel.frame = valueFrame

        // Offset fill-layer labels by -fillInset so they align pixel-for-pixel with base labels.
        fillIconView.frame = iconFrame.offsetBy(dx: -fillInset, dy: -fillInset)
        fillTitleLabel.frame = titleFrame.offsetBy(dx: -fillInset, dy: -fillInset)
        fillValueLabel.frame = valueFrame.offsetBy(dx: -fillInset, dy: -fillInset)
        layoutFill()
    }

    private func layoutFill() {
        let inset: CGFloat = 2
        let innerH = max(0, bounds.height - inset * 2)
        if isMuted {
            fillView.frame = CGRect(x: inset, y: inset, width: 0, height: innerH)
            fillView.layer.cornerRadius = innerH * 0.5
            return
        }
        let pct = CGFloat((currentValue - minValue) / max(1, maxValue - minValue))
        let maxInnerW = max(0, bounds.width - inset * 2)
        let fillW = max(innerH, maxInnerW * (0.14 + 0.86 * pct))
        fillView.frame = CGRect(x: inset, y: inset, width: min(maxInnerW, fillW), height: innerH)
        fillView.layer.cornerRadius = innerH * 0.5
    }
}

// MARK: - Candidate Grid Layout

@MainActor
private final class CandidateGridLayoutAttributes: UICollectionViewLayoutAttributes {
    var isAtRightEdge: Bool = false

    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone) as! CandidateGridLayoutAttributes
        copy.isAtRightEdge = isAtRightEdge
        return copy
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? CandidateGridLayoutAttributes else { return false }
        return isAtRightEdge == other.isAtRightEdge && super.isEqual(object)
    }
}

/// Row-packed grid layout for variable-width candidates.
/// Eliminates UICollectionViewFlowLayout's inter-item justification gaps so seamless
/// table borders stay continuous across mixed-width rows and snap cleanly to display pixels.
@MainActor
private final class CandidateGridFlowLayout: UICollectionViewFlowLayout {
    var baseColumnCount: Int = 5
    private var cachedAttributes: [CandidateGridLayoutAttributes] = []
    private var cachedContentSize: CGSize = .zero

    override class var layoutAttributesClass: AnyClass {
        CandidateGridLayoutAttributes.self
    }

    func isAtRightEdge(indexPath: IndexPath) -> Bool {
        guard indexPath.section == 0, cachedAttributes.indices.contains(indexPath.item) else {
            return false
        }
        return cachedAttributes[indexPath.item].isAtRightEdge
    }

    override func prepare() {
        super.prepare()
        cachedAttributes.removeAll(keepingCapacity: true)
        cachedContentSize = .zero

        guard let collectionView else { return }
        let containerWidth = collectionView.bounds.width
        let itemCount = collectionView.numberOfItems(inSection: 0)
        guard containerWidth > 0, itemCount > 0 else { return }

        let scale = collectionView.traitCollection.displayScale > 0 ? collectionView.traitCollection.displayScale : 3.0
        let flowDelegate = collectionView.delegate as? UICollectionViewDelegateFlowLayout
        let baseColWidth = containerWidth / CGFloat(max(1, baseColumnCount))

        struct RowItem {
            let index: Int
            let minWidth: CGFloat
            let height: CGFloat
        }

        var y: CGFloat = 0
        var row: [RowItem] = []
        var rowWidthSum: CGFloat = 0

        func flushRow(stretchToFullWidth: Bool) {
            guard !row.isEmpty else { return }
            let rowHeight = row.reduce(CGFloat(0)) { max($0, $1.height) }
            let extraPerItem = stretchToFullWidth
                ? max(0, containerWidth - rowWidthSum) / CGFloat(row.count)
                : 0

            var cursor: CGFloat = 0
            var snappedLeft: CGFloat = 0
            for (position, item) in row.enumerated() {
                let isLastInRow = (position == row.count - 1)
                cursor += item.minWidth + extraPerItem
                let snappedRight: CGFloat
                if isLastInRow && stretchToFullWidth {
                    snappedRight = containerWidth
                } else {
                    snappedRight = min(containerWidth, round(cursor * scale) / scale)
                }
                let indexPath = IndexPath(item: item.index, section: 0)
                let attrs = CandidateGridLayoutAttributes(forCellWith: indexPath)
                attrs.frame = CGRect(
                    x: snappedLeft,
                    y: y,
                    width: max(0, snappedRight - snappedLeft),
                    height: rowHeight
                )
                attrs.isAtRightEdge = isLastInRow && (snappedRight >= containerWidth - 0.5)
                cachedAttributes.append(attrs)
                snappedLeft = snappedRight
            }

            y += rowHeight
            row.removeAll(keepingCapacity: true)
            rowWidthSum = 0
        }

        for index in 0..<itemCount {
            let indexPath = IndexPath(item: index, section: 0)
            let preferred = flowDelegate?.collectionView?(collectionView, layout: self, sizeForItemAt: indexPath) ?? itemSize
            let width = min(containerWidth, max(1, preferred.width))
            let height = max(1, preferred.height)

            if !row.isEmpty && rowWidthSum + width > containerWidth + 0.01 {
                flushRow(stretchToFullWidth: true)
            }
            row.append(RowItem(index: index, minWidth: width, height: height))
            rowWidthSum += width
        }

        // Stretch the trailing row when no standard column could still fit in the leftover space.
        let stretchLastRow = (containerWidth - rowWidthSum) < (baseColWidth - 0.5)
        flushRow(stretchToFullWidth: stretchLastRow)
        cachedContentSize = CGSize(width: containerWidth, height: y)
    }

    override var collectionViewContentSize: CGSize {
        cachedContentSize
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        cachedAttributes.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, cachedAttributes.indices.contains(indexPath.item) else {
            return nil
        }
        return cachedAttributes[indexPath.item]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return abs(newBounds.width - collectionView.bounds.width) > 0.01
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
    private let glassView = GlassSurfaceView(usesLiveGlass: false)
    private let label = UILabel()
    private let pinBadge = UIImageView()
    private var currentTheme: KeyboardThemeTokens = .light
    private var cellInset: CGFloat = 0
    private var isAtRightEdge: Bool = false
    private static let pinSymbolConfig = UIImage.SymbolConfiguration(pointSize: 8.5, weight: .semibold)

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted, currentTheme.isSeamlessGrid {
                glassView.setFlatPressed(isHighlighted)
            }
        }
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        if let attrs = layoutAttributes as? CandidateGridLayoutAttributes,
           isAtRightEdge != attrs.isAtRightEdge {
            isAtRightEdge = attrs.isAtRightEdge
            applyGlassStyle()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(glassView)
        label.textAlignment = .center
        contentView.addSubview(label)
        pinBadge.image = UIImage(systemName: "pin.fill", withConfiguration: Self.pinSymbolConfig)
        pinBadge.contentMode = .scaleAspectFit
        pinBadge.isHidden = true
        pinBadge.isUserInteractionEnabled = false
        contentView.addSubview(pinBadge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let keyBounds = contentView.bounds.insetBy(dx: cellInset, dy: cellInset)
        glassView.frame = keyBounds
        label.frame = keyBounds.insetBy(dx: 3, dy: 2)
        let badgeSize: CGFloat = 9
        pinBadge.frame = CGRect(
            x: max(keyBounds.minX, keyBounds.maxX - badgeSize - 4),
            y: keyBounds.minY + 4,
            width: badgeSize,
            height: badgeSize
        )
    }

    func configure(
        text: String,
        font: UIFont,
        theme: KeyboardThemeTokens,
        cellInset: CGFloat = 0,
        isPinned: Bool = false,
        isAtRightEdge: Bool = false
    ) {
        self.currentTheme = theme
        self.isAtRightEdge = isAtRightEdge
        if self.cellInset != cellInset {
            self.cellInset = cellInset
            setNeedsLayout()
        }
        label.text = text
        label.font = font
        label.textColor = UIColor(theme.primaryText)
        pinBadge.isHidden = !isPinned
        pinBadge.tintColor = UIColor(theme.accentBackground)
        applyGlassStyle()
    }

    private func applyGlassStyle() {
        let isSeamless = currentTheme.isSeamlessGrid
        var edges: SeamlessGridEdges = []
        if isSeamless {
            edges.insert(.bottom)
            if !isAtRightEdge {
                edges.insert(.right)
            }
        }
        glassView.apply(
            style: isSeamless ? .function : .primary,
            theme: currentTheme,
            cornerRadius: isSeamless ? 0 : CGFloat(currentTheme.drawerCornerRadius),
            gridEdges: edges,
            isPressed: isSeamless && isHighlighted
        )
    }
}

@MainActor
private final class ListRowCell: UITableViewCell {
    static let reuseID = "ListRowCell"
    private let highlightView = UIView()
    private let thumbView = UIImageView()
    private let pinBadgeView = UIView()
    private let pinIconView = UIImageView()
    private let label = UILabel()
    private let divider = UIView()
    private var currentTheme: KeyboardThemeTokens = .light
    private var showsThumbnail = false
    private var showsPinBadge = false
    private static let pinSymbolConfig = UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        highlightView.isUserInteractionEnabled = false
        highlightView.alpha = 0
        contentView.addSubview(highlightView)

        thumbView.contentMode = .scaleAspectFill
        thumbView.clipsToBounds = true
        thumbView.layer.cornerRadius = 5
        thumbView.layer.cornerCurve = .continuous
        thumbView.isHidden = true
        contentView.addSubview(thumbView)

        pinBadgeView.layer.cornerRadius = 5
        pinBadgeView.layer.cornerCurve = .continuous
        pinBadgeView.isHidden = true
        pinBadgeView.isUserInteractionEnabled = false
        contentView.addSubview(pinBadgeView)

        pinIconView.image = UIImage(systemName: "pin.fill", withConfiguration: Self.pinSymbolConfig)
        pinIconView.contentMode = .center
        pinIconView.isUserInteractionEnabled = false
        pinBadgeView.addSubview(pinIconView)

        label.font = .systemFont(ofSize: 14, weight: .regular)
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
        let h = contentView.bounds.height
        let w = contentView.bounds.width
        highlightView.frame = contentView.bounds

        var textX: CGFloat = 12
        if showsThumbnail {
            let thumbW: CGFloat = 36
            let thumbH: CGFloat = 26
            thumbView.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: textX, y: (h - thumbH) * 0.5, width: thumbW, height: thumbH),
                scale: scale
            )
            textX = thumbView.frame.maxX + 8
        } else if showsPinBadge {
            let badgeSize: CGFloat = 18
            pinBadgeView.frame = KeyboardThemeResolver.pixelAlign(
                CGRect(x: textX, y: (h - badgeSize) * 0.5, width: badgeSize, height: badgeSize),
                scale: scale
            )
            pinIconView.frame = pinBadgeView.bounds
            textX = pinBadgeView.frame.maxX + 8
        }

        label.frame = CGRect(x: textX, y: 0, width: max(0, w - textX - 12), height: h)
        divider.frame = CGRect(x: 12, y: h - hairline, width: max(0, w - 24), height: hairline)
    }

    func configure(
        text: String,
        showDivider: Bool,
        isPinned: Bool = false,
        thumbnail: UIImage? = nil,
        theme: KeyboardThemeTokens
    ) {
        self.currentTheme = theme
        backgroundColor = theme.controlUnderlay
        label.text = text
        label.textColor = UIColor(theme.primaryText)

        showsThumbnail = (thumbnail != nil)
        showsPinBadge = !showsThumbnail && isPinned
        thumbView.image = thumbnail
        thumbView.isHidden = !showsThumbnail
        pinBadgeView.isHidden = !showsPinBadge
        if showsPinBadge {
            let accent = UIColor(theme.accentBackground)
            pinBadgeView.backgroundColor = accent.withAlphaComponent(theme.isDark ? 0.22 : 0.13)
            pinIconView.tintColor = accent
        }

        divider.isHidden = !showDivider
        if theme.isSeamlessGrid {
            divider.backgroundColor = UIColor(theme.hairlineDivider)
            highlightView.backgroundColor = UIColor(theme.keyPressedBackground)
        } else {
            divider.backgroundColor = UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.10 : 0.07)
            highlightView.backgroundColor = UIColor(theme.primaryText).withAlphaComponent(theme.isDark ? 0.10 : 0.05)
        }
        setNeedsLayout()
    }
}
