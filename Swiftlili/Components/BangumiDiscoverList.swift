import AppKit
import Combine
import SwiftUI
import SwiftliliKit

struct BangumiShelfData {
    var title: String
    var cards: [BangumiCard]
    var showsRank = false
    var trailing: (title: String, action: () -> Void)?
    /// 非空时这一排是分集卡，`cards` 忽略。
    var episodes: [BangumiEpisode] = []
    var onEpisode: (BangumiEpisode) -> Void = { _ in }
}

/// 主视觉上的触控板横扫：滚动视图把事件交给主视觉的托管视图，再转给 SwiftUI。
final class HeroSwipe {
    let events = PassthroughSubject<(dx: CGFloat, ended: Bool), Never>()
}

/// 番剧发现页和详情页：顶部大图区 + 几排横向卡片。
///
/// 不用 SwiftUI 的 `ScrollView`：上百张海报每滚一帧都要重算，会掉帧。这里整页是一个 `NSScrollView`，
/// 每排海报是一个复用单元格的横向 `NSCollectionView`；滚动只是平移图层。
struct BangumiDiscoverList: NSViewRepresentable {
    var hero: AnyView
    var heroHeight: CGFloat
    /// 顶部区域需要接收横扫时（轮播图）才给。
    var swipes: HeroSwipe? = nil
    var shelves: [BangumiShelfData]
    /// 滚过这个距离后页头固定。
    var pinOffset: CGFloat
    var onPinned: (Bool) -> Void
    var onOpen: (BangumiCard) -> Void

    func makeNSView(context: Context) -> DiscoverScrollView { DiscoverScrollView() }
    func updateNSView(_ view: DiscoverScrollView, context: Context) { view.update(self) }
}

private let spacing: CGFloat = 30

final class DiscoverScrollView: NSScrollView {
    private let content = FlippedView()
    private let heroHost = HeroHostingView(rootView: AnyView(EmptyView()))
    private var shelfViews: [PosterShelfView] = []
    private var heroHeight: CGFloat = 0
    private var pinOffset: CGFloat = 0
    private var onPinned: (Bool) -> Void = { _ in }
    private var pinned = false
    private var backToTop: BackToTopButton?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        // 主视觉要顶到窗口上沿，不让系统按工具栏内缩。
        automaticallyAdjustsContentInsets = false
        content.addSubview(heroHost)
        documentView = content
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, backToTop == nil { backToTop = BackToTopButton(scrollView: self) }
    }

    func update(_ new: BangumiDiscoverList) {
        heroHeight = new.heroHeight
        heroHost.swipes = new.swipes
        pinOffset = new.pinOffset
        onPinned = new.onPinned
        heroHost.rootView = AnyView(new.hero.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
        let shelves = new.shelves.filter { !$0.cards.isEmpty || !$0.episodes.isEmpty }
        while shelfViews.count < shelves.count {
            let view = PosterShelfView()
            content.addSubview(view)
            shelfViews.append(view)
        }
        while shelfViews.count > shelves.count { shelfViews.removeLast().removeFromSuperview() }
        for (view, data) in zip(shelfViews, shelves) { view.update(data, onOpen: new.onOpen) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = contentView.bounds.width
        placeHero()
        var y = heroHeight + spacing
        for view in shelfViews {
            view.frame = NSRect(x: 0, y: y, width: width, height: view.height)
            y += view.height - 12
        }
        content.frame = NSRect(x: 0, y: 0, width: width, height: max(y, contentView.bounds.height))
    }

    /// 顶部回弹时把通栏画面向上拉长填满露出的部分（只有这段时间主视觉需要重排）。
    private func placeHero() {
        let stretch = max(-contentView.bounds.minY, 0)
        let frame = NSRect(x: 0, y: -stretch, width: contentView.bounds.width, height: heroHeight + stretch)
        guard heroHost.frame != frame else { return }
        heroHost.frame = frame
        heroHost.layoutSubtreeIfNeeded()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        placeHero()
        shelfViews.forEach { $0.refreshHover() }
        let value = clipView.bounds.minY > pinOffset
        guard value != pinned else { return }
        pinned = value
        DispatchQueue.main.async { [weak self] in self?.onPinned(value) }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 在滚动内容里托管主视觉：不要再按工具栏的安全区内缩。
///
/// 横扫在响应链里整段接收、不往上传。用事件监听器旁听是不行的：滚动视图一旦接手手势，
/// 后续事件（包括「抬手」）不再经过监听器，画面会停在半路。
private final class HeroHostingView: NSHostingView<AnyView> {
    var swipes: HeroSwipe?
    private var horizontal = false
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard swipes != nil, event.hasPreciseScrollingDeltas, !event.phase.isEmpty || !event.momentumPhase.isEmpty else {
            nextResponder?.scrollWheel(with: event)
            return
        }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        guard horizontal else { nextResponder?.scrollWheel(with: event); return }
        // 惯性阶段直接吞掉：翻页在抬手时就决定了。
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swipes?.events.send((0, true))
        } else {
            swipes?.events.send((event.scrollingDeltaX, false))
        }
    }
}

/// 横扫归自己，竖滚交给整页。
private final class ShelfScrollView: NSScrollView {
    private var horizontal = false
    /// 系统设成「始终显示滚动条」或复用布局时也不要冒出横向滚动条。
    override var hasHorizontalScroller: Bool { get { false } set {} }
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        if horizontal { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }
}

private final class PosterShelfView: NSView {
    private static let cardHeight = ceil(BangumiLayout.posterWidth * 1.5) + BangumiPosterLayout.textBlockHeight
    private var itemSize = NSSize(width: BangumiLayout.posterWidth, height: PosterShelfView.cardHeight)
    /// 悬停时卡片放大约 5pt、带投影（下移 6、模糊半径 10，实际能扩散到半径的两倍多）。
    /// 上下要按扩散范围留够，否则被滚动区域裁出一条直边。
    private static let shadowTop: CGFloat = 30
    private static let shadowBottom: CGFloat = 42
    /// 标题行 + 间距 = 卡片顶边的位置。
    private static let cardTop: CGFloat = 34
    var height: CGFloat { Self.cardTop + itemSize.height + Self.shadowBottom }
    private var episodes: [Int64: BangumiEpisode] = [:]
    private var onEpisode: (BangumiEpisode) -> Void = { _ in }

    private let title = NSTextField(labelWithString: "")
    private let more = NSButton()
    private let scroll = ShelfScrollView()
    private let collection = VideoGridCollectionView()
    private let back = NSHostingView(rootView: AnyView(EmptyView()))
    private let forward = NSHostingView(rootView: AnyView(EmptyView()))
    private var dataSource: NSCollectionViewDiffableDataSource<Int, Int64>!
    private var cards: [Int64: BangumiCard] = [:]
    private var order: [Int64] = []
    private var showsRank = false
    private var onOpen: (BangumiCard) -> Void = { _ in }
    private var trailingAction: () -> Void = {}
    private var hovered: IndexPath?
    private var pointerInside = false

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 19, weight: .bold)
        title.setAccessibilityRole(.staticText)
        more.isBordered = false
        more.imagePosition = .imageTrailing
        more.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        more.contentTintColor = .secondaryLabelColor
        more.target = self
        more.action = #selector(openMore)

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = itemSize
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: Self.shadowTop, left: BangumiLayout.inset, bottom: Self.shadowBottom, right: BangumiLayout.inset)
        collection.collectionViewLayout = layout
        collection.isSelectable = false
        collection.backgroundColors = [.clear]
        collection.register(BangumiPosterItem.self, forItemWithIdentifier: BangumiPosterGrid.Coordinator.itemID)
        collection.register(BangumiEpisodeItem.self, forItemWithIdentifier: BangumiEpisodeItem.id)
        dataSource = NSCollectionViewDiffableDataSource(collectionView: collection) { [weak self] view, path, id in
            if let episode = self?.episodes[id] {
                let item = view.makeItem(withIdentifier: BangumiEpisodeItem.id, for: path) as? BangumiEpisodeItem
                item?.card.configure(episode)
                return item ?? NSCollectionViewItem()
            }
            let item = view.makeItem(withIdentifier: BangumiPosterGrid.Coordinator.itemID, for: path) as? BangumiPosterItem
            if let self, let card = self.cards[id] { item?.card.configure(with: card, showsRank: self.showsRank) }
            return item ?? NSCollectionViewItem()
        }
        collection.onHover = { [weak self] in self?.setHovered($0) }
        collection.onClick = { [weak self] in
            guard let self, let id = self.dataSource.itemIdentifier(for: $0) else { return }
            if let episode = self.episodes[id] { self.onEpisode(episode) }
            else if let card = self.cards[id] { self.onOpen(card) }
        }
        collection.menuProvider = { [weak self] in self?.menu(at: $0) }

        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        back.rootView = AnyView(BangumiArrowButton(symbol: "chevron.left", label: "向左翻") { [weak self] in self?.page(-1) })
        forward.rootView = AnyView(BangumiArrowButton(symbol: "chevron.right", label: "向右翻") { [weak self] in self?.page(1) })
        // 滚动区域上下比卡片大（给投影留位置），放在最下层，不挡标题行的按钮。
        [scroll, title, more, back, forward].forEach(addSubview)
        back.isHidden = true
        forward.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    func update(_ data: BangumiShelfData, onOpen: @escaping (BangumiCard) -> Void) {
        self.onOpen = onOpen
        title.stringValue = data.title
        showsRank = data.showsRank
        more.isHidden = data.trailing == nil
        trailingAction = data.trailing?.action ?? {}
        more.attributedTitle = NSAttributedString(string: (data.trailing?.title ?? "") + " ", attributes: [
            .font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        var seen = Set<Int64>()
        let unique = data.cards.filter { seen.insert($0.seasonID).inserted }
        let previous = cards
        cards = Dictionary(uniqueKeysWithValues: unique.map { ($0.seasonID, $0) })
        for path in collection.indexPathsForVisibleItems() {
            guard let id = dataSource.itemIdentifier(for: path), let card = cards[id], previous[id] != card else { continue }
            (collection.item(at: path) as? BangumiPosterItem)?.card.configure(with: card, showsRank: showsRank)
        }
        onEpisode = data.onEpisode
        episodes = Dictionary(data.episodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let size = data.episodes.isEmpty ? NSSize(width: BangumiLayout.posterWidth, height: Self.cardHeight)
            : NSSize(width: BangumiEpisodeCardView.width, height: BangumiEpisodeCardView.height)
        if size != itemSize {
            itemSize = size
            (collection.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize = size
        }
        var seenEpisodes = Set<Int64>()
        let ids = data.episodes.isEmpty ? unique.map(\.seasonID) : data.episodes.map(\.id).filter { seenEpisodes.insert($0).inserted }
        if ids != order {
            order = ids
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        title.sizeToFit()
        title.frame = NSRect(x: BangumiLayout.inset - 2, y: 0, width: title.frame.width, height: title.frame.height)
        more.sizeToFit()
        more.frame = NSRect(x: bounds.width - BangumiLayout.inset - more.frame.width, y: 4,
                            width: more.frame.width, height: more.frame.height)
        scroll.frame = NSRect(x: 0, y: Self.cardTop - Self.shadowTop, width: bounds.width,
                              height: Self.shadowTop + itemSize.height + Self.shadowBottom)
        let arrowY = Self.cardTop + (episodes.isEmpty ? itemSize.width * 0.75 : itemSize.height * 0.32) - 17
        back.frame = NSRect(x: 8, y: arrowY, width: 34, height: 34)
        forward.frame = NSRect(x: bounds.width - 42, y: arrowY, width: 34, height: 34)
        updateArrows()
    }

    // MARK: 悬停 / 菜单

    func refreshHover() {
        collection.refreshHover()
        guard pointerInside, let window else { return }
        if !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { pointerInside = false; updateArrows() }
    }

    private func setHovered(_ path: IndexPath?) {
        guard path != hovered else { return }
        let settings = SettingsStore.shared
        let allowed = !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
        if let old = hovered {
            (collection.item(at: old) as? BangumiPosterItem)?.card.setHovered(false)
            (collection.item(at: old) as? BangumiEpisodeItem)?.card.setHovered(false)
        }
        hovered = path
        if let path { (collection.item(at: path) as? BangumiEpisodeItem)?.card.setHovered(true) }
        if allowed, let path { (collection.item(at: path) as? BangumiPosterItem)?.card.setHovered(true) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { pointerInside = true; updateArrows() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; updateArrows() }

    private func card(at path: IndexPath) -> BangumiCard? {
        dataSource.itemIdentifier(for: path).flatMap { cards[$0] }
    }

    private func menu(at path: IndexPath) -> NSMenu? {
        guard let card = card(at: path) else { return nil }
        let menu = NSMenu()
        for (index, (name, icon)) in [("打开详情", MenuIcon.details), ("拷贝链接", .link), ("在浏览器中打开", .browser)].enumerated() {
            let item = NSMenuItem(title: name, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.setIcon(icon)
            item.tag = index
            item.representedObject = card.seasonID
            menu.addItem(item)
        }
        return menu
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int64 else { return }
        switch sender.tag {
        case 0: if let card = cards[id] { onOpen(card) }
        case 1: BangumiLink.copy(id)
        default: NSWorkspace.shared.open(BangumiLink.url(id))
        }
    }

    @objc private func openMore() { trailingAction() }

    // MARK: 翻页

    @objc private func scrolled() {
        collection.refreshHover()
        updateArrows()
    }

    private func updateArrows() {
        let x = scroll.contentView.bounds.minX
        let total = collection.collectionViewLayout?.collectionViewContentSize.width ?? 0
        back.isHidden = !(pointerInside && x > 1)
        forward.isHidden = !(pointerInside && x < total - scroll.contentView.bounds.width - 1)
    }

    private func page(_ direction: CGFloat) {
        let width = scroll.contentView.bounds.width
        let total = collection.collectionViewLayout?.collectionViewContentSize.width ?? 0
        let x = min(max(scroll.contentView.bounds.minX + direction * width * 0.85, 0), max(total - width, 0))
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.35
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: x, y: 0))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
                self.updateArrows()
            }
        })
    }
}
