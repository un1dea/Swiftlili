import AppKit
import SwiftUI
import SwiftliliKit

/// 番剧海报网格（索引 / 排行 / 搜索共用）。
///
/// 和视频网格一样不用 `LazyVGrid`：`NSCollectionView` 复用卡片、纯 CALayer 的卡片视图、整个网格只有一个悬停追踪。
/// 网格自己就是滚动容器；页头（切换条、筛选条等）放进 `header`，跟着一起滚动。
struct BangumiPosterGrid: NSViewRepresentable {
    var cards: [BangumiCard]
    var showsRank = false
    /// 末尾追加几张骨架海报（首次加载 / 翻页中）。
    var skeletonCount = 0
    var header: AnyView?
    var onNearEnd: (() -> Void)?
    var onOpen: (BangumiCard) -> Void
    var onScrolled: ((Bool) -> Void)?

    static let skeletonPrefix = "__skeleton-"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let container = NSView()
        container.addSubview(coordinator.scrollView)
        coordinator.scrollView.frame = container.bounds
        coordinator.scrollView.autoresizingMask = [.width, .height]
        coordinator.scrollView.onScrolled = onScrolled
        coordinator.update(self)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.scrollView.onScrolled = onScrolled
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()
        let collectionView = VideoGridCollectionView()
        private var dataSource: NSCollectionViewDiffableDataSource<Int, String>!
        private var cardsByID: [String: BangumiCard] = [:]
        private var ids: [String] = []
        private var skeletonCount = 0
        private var parent = BangumiPosterGrid(cards: [], onOpen: { _ in })
        private var hovered: IndexPath?
        private var lastNearEndCount = -1
        private var headerHost: NSHostingView<AnyView>?
        private var headerHeight: CGFloat = 0
        private var lastNearEndAt = Date.distantPast

        static let itemID = NSUserInterfaceItemIdentifier("BangumiPosterItem")

        override init() {
            super.init()
            collectionView.collectionViewLayout = BangumiPosterLayout()
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(BangumiPosterItem.self, forItemWithIdentifier: Self.itemID)
            dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, indexPath, id in
                let item = view.makeItem(withIdentifier: Self.itemID, for: indexPath) as? BangumiPosterItem
                if id.hasPrefix(BangumiPosterGrid.skeletonPrefix) { item?.card.configureSkeleton() }
                else if let card = self?.cardsByID[id] { item?.card.configure(with: card, showsRank: self?.parent.showsRank ?? false) }
                return item ?? NSCollectionViewItem()
            }
            collectionView.onHover = { [weak self] in self?.setHovered($0) }
            collectionView.onClick = { [weak self] in self?.open($0) }

            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(clipFrameChanged),
                                                   name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                                   name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }

        func update(_ new: BangumiPosterGrid) {
            let showsRankChanged = parent.showsRank != new.showsRank
            parent = new
            updateHeader(new.header)
            var seen = Set<String>()
            let unique = new.cards.filter { seen.insert(String($0.seasonID)).inserted }
            let previous = cardsByID
            cardsByID = Dictionary(uniqueKeysWithValues: unique.map { (String($0.seasonID), $0) })
            for path in collectionView.indexPathsForVisibleItems() {
                guard let id = dataSource.itemIdentifier(for: path), let card = cardsByID[id], previous[id] != card else { continue }
                (collectionView.item(at: path) as? BangumiPosterItem)?.card.configure(with: card, showsRank: new.showsRank)
            }
            let newIDs = unique.map { String($0.seasonID) }
            let newSkeleton = new.skeletonCount
            guard newIDs != ids || newSkeleton != skeletonCount || showsRankChanged else { return }
            let replaced = !newIDs.starts(with: ids) || showsRankChanged     // 换了数据（筛选 / 切榜单）：回到顶部
            skeletonCount = newSkeleton
            ids = newIDs
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIDs + (0..<newSkeleton).map { "\(BangumiPosterGrid.skeletonPrefix)\($0)" })
            if replaced {
                // 切标签 / 换筛选：整体替换。零时长动画组里一次换完，免得旧卡片在新卡片下面多留一两帧（录屏里看到新旧海报叠在一起）；
                // 页头高度也变了（索引的筛选条比排行高），必须先把布局排到位再回顶，否则回顶时按旧高度算，页头会上下蹦一下。
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    dataSource.apply(snapshot, animatingDifferences: false)
                    collectionView.collectionViewLayout?.invalidateLayout()
                    collectionView.layoutSubtreeIfNeeded()
                    // 页头还在屏幕里（人是从页头上的切换条 / 筛选条点的）：一个像素都不动。
                    // 之前这里调 scrollToTop，按「内边距」算出的顶和系统实际停靠的顶差了几个像素，页头先错位再被系统拉回，就是那一下蹦。
                    if scrollView.contentView.bounds.minY > headerHeight { scrollView.scrollToTop() }
                }
            } else {
                // 只是在末尾追加：走增量插入（时长 0 的动画组），已有卡片原封不动，不闪。
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    dataSource.apply(snapshot, animatingDifferences: true)
                }
            }
            lastNearEndCount = -1
            checkNearEnd()
        }

        // MARK: Header

        private func updateHeader(_ header: AnyView?) {
            guard let header else {
                headerHost?.removeFromSuperview(); headerHost = nil
                setHeaderHeight(0)
                return
            }
            // 页头内容会在数据到达后变高（筛选条是接口返回后才出现的）：只在显示时量一次高度会量成「空页头」，
            // 筛选条被后面的海报盖住。让页头自己上报它的实际高度，变了就重排。
            let wrapped = AnyView(
                header
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: HeaderHeightKey.self, value: proxy.size.height)
                    })
                    .onPreferenceChange(HeaderHeightKey.self) { [weak self] height in
                        MainActor.assumeIsolated { self?.headerReported(height) }
                    }
                    .environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
            if let host = headerHost { host.rootView = wrapped } else {
                let host = NSHostingView(rootView: wrapped)
                collectionView.addSubview(host)
                headerHost = host
            }
            measureHeader()
        }

        private func headerReported(_ height: CGFloat) {
            guard let host = headerHost, height > 0, abs(height - headerHeight) > 0.5 else { return }
            host.frame = NSRect(x: 0, y: 0, width: host.frame.width, height: height)
            setHeaderHeight(height)
        }

        private func measureHeader() {
            guard let host = headerHost else { return }
            let width = scrollView.contentView.bounds.width
            guard width > 0 else { return }
            host.frame = NSRect(x: 0, y: 0, width: width, height: max(headerHeight, 1))
            let height = ceil(host.fittingSize.height)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            setHeaderHeight(height)
        }

        private func setHeaderHeight(_ height: CGFloat) {
            guard height != headerHeight else { return }
            headerHeight = height
            (collectionView.collectionViewLayout as? BangumiPosterLayout)?.headerHeight = height
        }

        // MARK: Scrolling

        @objc private func clipFrameChanged() {
            measureHeader()
            (collectionView.collectionViewLayout as? BangumiPosterLayout)?.invalidateIfWidthChanged()
        }

        @objc private func boundsChanged() {
            collectionView.refreshHover()
            checkNearEnd()
        }

        private func checkNearEnd() {
            let visible = scrollView.contentView.bounds
            let total = collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0
            guard parent.onNearEnd != nil, total > 0, visible.maxY > total - visible.height * 1.5,
                  lastNearEndCount != ids.count else { return }
            // 两次分页之间至少隔一会儿，冷却结束再复查（还在底部就继续）。
            let wait = 0.4 - Date().timeIntervalSince(lastNearEndAt)
            if wait > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.checkNearEnd() }
                return
            }
            lastNearEndCount = ids.count
            lastNearEndAt = Date()
            parent.onNearEnd?()
        }

        // MARK: Hover / click

        private func setHovered(_ indexPath: IndexPath?) {
            guard indexPath != hovered else { return }
            let settings = SettingsStore.shared
            let allowed = !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
            if let old = hovered, let item = collectionView.item(at: old) as? BangumiPosterItem { item.card.setHovered(false) }
            hovered = indexPath
            if allowed, let new = indexPath, let item = collectionView.item(at: new) as? BangumiPosterItem { item.card.setHovered(true) }
        }

        private func open(_ indexPath: IndexPath) {
            guard let id = dataSource.itemIdentifier(for: indexPath), let card = cardsByID[id] else { return }
            parent.onOpen(card)
        }
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - 布局

/// 自适应网格：列数由宽度决定（每列至少 148pt），海报把整行铺满，间距恒定。位置每次都由当前宽度直接算出，没有缓存。
final class BangumiPosterLayout: NSCollectionViewLayout {
    static let inset: CGFloat = 24
    static let minWidth: CGFloat = 148
    static let spacing: CGFloat = 16
    static let lineGap: CGFloat = 20
    static let bottomInset: CGFloat = 28
    /// 海报下面的文字区：间距 + 标题 + 副标题。
    static let textBlockHeight: CGFloat = 44

    private var preparedWidth: CGFloat = -1
    private var columns = 1
    private var itemWidth: CGFloat = 1
    private var itemHeight: CGFloat = 1
    private var contentHeight: CGFloat = 0
    private var itemCount = 0
    var headerHeight: CGFloat = 0 { didSet { if headerHeight != oldValue { invalidateLayout() } } }

    private var currentWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let width = currentWidth
        preparedWidth = width
        itemCount = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        let available = max(width - Self.inset * 2, 1)
        columns = max(1, Int(((available + Self.spacing) / (Self.minWidth + Self.spacing)).rounded(.down)))
        itemWidth = max(floor((available - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)), 1)
        itemHeight = ceil(itemWidth * 3 / 2) + Self.textBlockHeight
        let rows = (itemCount + columns - 1) / columns
        contentHeight = headerHeight + Self.bottomInset
            + (rows > 0 ? CGFloat(rows) * itemHeight + CGFloat(rows - 1) * Self.lineGap : 0)
    }

    override var collectionViewContentSize: NSSize { NSSize(width: preparedWidth, height: contentHeight) }

    private func attributes(forItem index: Int) -> NSCollectionViewLayoutAttributes {
        let row = index / columns, column = index % columns
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        a.frame = CGRect(x: Self.inset + CGFloat(column) * (itemWidth + Self.spacing),
                         y: headerHeight + CGFloat(row) * (itemHeight + Self.lineGap),
                         width: itemWidth, height: itemHeight)
        return a
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0 else { return [] }
        let stride = itemHeight + Self.lineGap
        let firstRow = max(0, Int(floor((rect.minY - headerHeight) / stride)))
        let lastRow = Int(floor((rect.maxY - headerHeight) / stride))
        guard lastRow >= firstRow else { return [] }
        let first = firstRow * columns
        let last = min(itemCount - 1, (lastRow + 1) * columns - 1)
        guard first <= last else { return [] }
        return (first...last).map(attributes(forItem:))
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < itemCount else { return nil }
        return attributes(forItem: indexPath.item)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - preparedWidth) > 0.5
    }

    func invalidateIfWidthChanged() {
        if abs(currentWidth - preparedWidth) > 0.5 { invalidateLayout() }
    }
}

// MARK: - 卡片

final class BangumiPosterItem: NSCollectionViewItem {
    var card: BangumiPosterCardView { view as! BangumiPosterCardView }
    override func loadView() { view = BangumiPosterCardView() }
    override func prepareForReuse() {
        super.prepareForReuse()
        card.recycle()
    }
}

/// 海报卡：一个 NSView + 全部 CALayer / CATextLayer。
final class BangumiPosterCardView: NSView {
    private let poster = CALayer()
    private let imageLayer = CALayer()
    private let scrim = CoverScrimLayer(radius: BangumiPosterCardView.radius)
    private let edge = CALayer()
    private let restShadow = CoverShadowLayer(radius: BangumiPosterCardView.radius)
    /// 「会员」类角标是粉色；其它（独家、出品等）取海报自己的深色。
    private let badgeBackground = CoverTagLayer()
    private let badgeText = CATextLayer()
    private let rankText = CATextLayer()
    private let scoreText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let subtitleLayer = CATextLayer()
    private let hoverShadow = CALayer()
    private let skeletonBars = (0..<2).map { _ in CALayer() }

    private var seasonID: Int64?
    private var imageTask: Task<Void, Never>?
    private var configuredAt: CFTimeInterval = 0
    private var isSkeleton = false
    private var showsScrim = false
    private var badge = ""
    private var luma: ImageLuma?
    private(set) var isHovered = false

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let subtitleFont = NSFont.systemFont(ofSize: 11.5)
    private static let badgeFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    private static let scoreFont = roundedFont(13, .bold)
    private static let rankFont = roundedFont(30, .heavy)
    private static let radius: CGFloat = 10

    private static func roundedFont(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let d = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: size) { return f }
        return base
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        hoverShadow.shadowColor = NSColor.black.cgColor
        hoverShadow.shadowOpacity = 0
        hoverShadow.shadowRadius = 10
        hoverShadow.shadowOffset = CGSize(width: 0, height: 6)
        hoverShadow.actions = noImplicitActions
        layer?.addSublayer(hoverShadow)

        layer?.addSublayer(restShadow)

        // 圆角落在图片自己身上，不让容器裁切：带子图层的裁切每帧都要离屏绘制。
        for l in [imageLayer, edge] { l.cornerRadius = Self.radius; l.cornerCurve = .continuous }
        edge.borderWidth = 0.5
        edge.actions = noImplicitActions
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        poster.addSublayer(imageLayer)
        poster.addSublayer(scrim)
        poster.addSublayer(edge)
        layer?.addSublayer(poster)

        for (t, font) in [(badgeText, Self.badgeFont), (rankText, Self.rankFont), (scoreText, Self.scoreFont),
                          (titleLayer, Self.titleFont), (subtitleLayer, Self.subtitleFont)] {
            t.font = font; t.fontSize = font.pointSize
            t.isWrapped = false; t.truncationMode = .end; t.alignmentMode = .left
            t.allowsFontSubpixelQuantization = true
            t.actions = noImplicitActions
        }
        for t in [badgeText, rankText, scoreText] { t.foregroundColor = NSColor.white.cgColor }      // 直接写在海报上
        scoreText.alignmentMode = .right
        for l in [badgeBackground, badgeText, rankText, scoreText, titleLayer, subtitleLayer] { layer?.addSublayer(l) }
        for bar in skeletonBars { bar.cornerRadius = 4; bar.isHidden = true; bar.actions = noImplicitActions; layer?.addSublayer(bar) }
        poster.actions = noImplicitActions
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: Configure

    func configure(with card: BangumiCard, showsRank: Bool) {
        endSkeleton()
        seasonID = card.seasonID
        configuredAt = CACurrentMediaTime()
        let secondary = showsRank && !card.follow.isEmpty ? card.follow : (card.subtitle.isEmpty ? card.follow : card.subtitle)
        let score = card.score.replacingOccurrences(of: "分", with: "")
        let rank = showsRank ? card.rank : nil
        showsScrim = rank != nil || !score.isEmpty
        badge = card.badge

        let cached = card.cover.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 480) }
        setImage(cached, animated: false)
        if cached == nil, card.cover != nil { startPulse() } else { stopPulse() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = card.title
        subtitleLayer.string = secondary
        scoreText.string = score
        rankText.string = rank.map(String.init)
        badgeText.string = badge
        scrim.isHidden = !showsScrim
        badgeText.isHidden = badge.isEmpty
        badgeBackground.isHidden = badge.isEmpty
        updateBadgeColor()
        scoreText.isHidden = score.isEmpty; rankText.isHidden = rank == nil
        CATransaction.commit()
        needsLayout = true

        imageTask?.cancel()
        guard let url = card.cover, cached == nil else { return }
        let id = card.seasonID
        imageTask = Task { [weak self] in
            let loaded = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 480)
            if loaded == nil, !Task.isCancelled { await MainActor.run { [weak self] in if self?.seasonID == id { self?.stopPulse() } } }
            guard let image = loaded, !Task.isCancelled, let self, self.seasonID == id else { return }
            let waited = CACurrentMediaTime() - self.configuredAt
            self.setImage(image, animated: waited > 0.06)
        }
    }

    func configureSkeleton() {
        imageTask?.cancel(); imageTask = nil
        seasonID = nil
        isSkeleton = true
        setImage(nil, animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = nil; subtitleLayer.string = nil
        for l in [scrim, badgeBackground, badgeText, rankText, scoreText] { l.isHidden = true }
        for bar in skeletonBars { bar.isHidden = false }
        CATransaction.commit()
        startPulse(force: true)
        for bar in skeletonBars where !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { bar.add(pulseAnimation(), forKey: "pulse") }
        updateColors()
        needsLayout = true
    }

    private func endSkeleton() {
        guard isSkeleton else { return }
        isSkeleton = false
        for bar in skeletonBars { bar.isHidden = true; bar.removeAnimation(forKey: "pulse") }
        poster.removeAnimation(forKey: "pulse")
    }

    func recycle() {
        endSkeleton()
        imageTask?.cancel(); imageTask = nil
        seasonID = nil
        setHovered(false, animated: false)
        setImage(nil, animated: false)
    }

    private func pulseAnimation() -> CABasicAnimation {
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.45
        pulse.duration = 0.8; pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return pulse
    }

    /// 海报还没出来时和骨架屏一样轻轻呼吸（开了「减少动态效果」就不动）。
    private func startPulse(force: Bool = false) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, poster.animation(forKey: "pulse") == nil else { return }
        poster.add(pulseAnimation(), forKey: "pulse")
    }

    private func stopPulse() {
        guard !isSkeleton else { return }
        poster.removeAnimation(forKey: "pulse")
    }

    private func setImage(_ image: NSImage?, animated: Bool) {
        imageLayer.removeAnimation(forKey: "fade")
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            imageLayer.add(fade, forKey: "fade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        CATransaction.commit()
        luma = image?.luma
        scrim.tint(luma)
        updateBadgeColor()
        updateRestShadow()
        if image != nil { stopPulse() }
    }

    // MARK: Hover

    /// 整张卡片以中心为准放大并浮起（只是图层变换，不参与布局）。
    func setHovered(_ hovered: Bool, animated: Bool = true) {
        guard hovered != isHovered, let layer else { return }
        isHovered = hovered
        let scale: CGFloat = hovered ? 1.04 : 1
        let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width, y: layer.anchorPoint.y * layer.bounds.height)
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        var transform = CATransform3DMakeTranslation((center.x - anchor.x) * (1 - scale), (center.y - anchor.y) * (1 - scale), 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        layer.zPosition = hovered ? 10 : 0
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = layer.presentation()?.transform ?? layer.transform
            a.toValue = transform
            a.duration = 0.22
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(a, forKey: "hover")
            let s = CABasicAnimation(keyPath: "shadowOpacity")
            s.fromValue = hoverShadow.presentation()?.shadowOpacity ?? hoverShadow.shadowOpacity
            s.toValue = hovered ? 0.32 : 0
            s.duration = 0.22
            hoverShadow.add(s, forKey: "shadow")
        }
        layer.transform = transform
        hoverShadow.shadowOpacity = hovered ? 0.32 : 0
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        let posterHeight = ceil(width * 3 / 2)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in [badgeText, rankText, scoreText, titleLayer, subtitleLayer] { t.contentsScale = scale }
        poster.frame = CGRect(x: 0, y: 0, width: width, height: posterHeight)
        hoverShadow.frame = poster.frame
        hoverShadow.shadowPath = CGPath(roundedRect: hoverShadow.bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
        restShadow.place(under: poster.frame)
        imageLayer.frame = poster.bounds; edge.frame = poster.bounds
        let scrimHeight = CoverStyle.scrimHeight + 12
        scrim.frame = CGRect(x: 0, y: posterHeight - scrimHeight, width: width, height: scrimHeight)
        if !badge.isEmpty {
            let w = ceil((badge as NSString).size(withAttributes: [.font: Self.badgeFont]).width)
            badgeBackground.frame = CGRect(x: 6, y: 6, width: w + 12, height: 18)
            badgeText.frame = CGRect(x: 12, y: 8, width: w + 2, height: 15)
        }
        rankText.frame = CGRect(x: 8, y: posterHeight - 40, width: width / 2, height: 38)
        scoreText.frame = CGRect(x: width - 8 - 60, y: posterHeight - 24, width: 60, height: 17)
        titleLayer.frame = CGRect(x: 0, y: posterHeight + 8, width: width, height: 17)
        subtitleLayer.frame = CGRect(x: 0, y: posterHeight + 27, width: width, height: 15)
        if isSkeleton {
            skeletonBars[0].frame = CGRect(x: 0, y: posterHeight + 10, width: width, height: 11)
            skeletonBars[1].frame = CGRect(x: 0, y: posterHeight + 28, width: min(70, width), height: 9)
        }
        CATransaction.commit()
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private var isMemberBadge: Bool { badge.contains("会员") }

    private func updateBadgeColor() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        badgeBackground.backgroundColor = (isMemberBadge ? CoverStyle.accentTag : CoverStyle.tag(luma)).cgColor
        CATransaction.commit()
    }

    /// 深色背景上看不见投影，也不必合成它；图没出来时占位是半透明的，会透出影子。
    private func updateRestShadow() {
        restShadow.isHidden = imageLayer.contents == nil || effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func updateColors() {
        updateBadgeColor()
        updateRestShadow()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageLayer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            for bar in skeletonBars { bar.backgroundColor = NSColor.quaternaryLabelColor.cgColor }
            titleLayer.foregroundColor = NSColor.labelColor.cgColor
            subtitleLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        "\(titleLayer.string as? String ?? "")，\(subtitleLayer.string as? String ?? "")"
    }
}
