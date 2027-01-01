import AppKit
import SwiftUI
import SwiftliliKit

/// 视频网格（首页 / 热门 / 收藏 / 历史 / 搜索 / UP 主主页共用）。
///
/// 为什么不是 SwiftUI 的 `LazyVGrid`：
/// - 窗口或侧栏动画期间，SwiftUI 网格每帧重排整个视图图，卡片文字会错位重叠；
/// - 悬停要为每张卡片挂 `onHover`，滚动时每帧重做命中判断（旧实现为此写了整套"滚动时拿掉追踪"的补丁）。
///
/// 这里：`NSCollectionView` 复用卡片、纯 AppKit 卡片视图、**整个网格只有一个悬停追踪**。
struct GridAction {
    let title: String
    let icon: MenuIcon
    let handler: @MainActor () -> Void
}

/// 按页面记住列表滚动位置：详情页会把列表视图整个销毁，返回时按 key 恢复。
@MainActor
enum ScrollPositionStore {
    private static var offsets: [String: CGFloat] = [:]
    static func save(_ y: CGFloat, for key: String) { offsets[key] = y }
    static func offset(for key: String) -> CGFloat? { offsets[key] }
}

struct VideoGrid: NSViewRepresentable {
    enum Style { case cards, rows }
    var style: Style = .cards
    var videos: [Video]
    var context: VideoCardLibraryContext = .standard
    /// 网格上方、跟着一起滚动的页头（页面自己的控件）。高度由内容决定。
    var header: AnyView?
    /// 高度取决于宽度的页头（按给定宽度生成）。与 `header` 二选一。
    var widthHeader: ((CGFloat) -> AnyView)?
    /// 默认打开视频；直播列表等传入自己的打开方式。
    var onOpen: ((Video) -> Void)?
    /// 默认是视频的右键菜单；传入则完全替换。
    var menu: ((Video) -> [GridAction])?
    var onNearEnd: () -> Void = {}
    var onRemoved: (Video) -> Void = { _ in }
    /// 非空则记住 / 恢复滚动位置（离开页面再回来时回到原处）。
    var restoreKey: String?
    /// 翻页加载中：在末尾追加一排骨架卡片。
    var isLoadingMore = false
    /// 固定页头（`PinnedHeaderPage`）的高度：内容停在它下面，滚动时从它后面经过。
    var pinnedHeader: CGFloat = 0
    var onScrolled: ((Bool) -> Void)?
    static let skeletonPrefix = "__skeleton-"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let container = NSView()
        container.addSubview(coordinator.scrollView)
        coordinator.scrollView.frame = container.bounds
        coordinator.scrollView.autoresizingMask = [.width, .height]
        coordinator.container = container
        coordinator.update(self)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(self)
    }

    // MARK: -

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()
        let collectionView = VideoGridCollectionView()
        weak var container: NSView?
        private var dataSource: NSCollectionViewDiffableDataSource<Int, String>!
        private var videosByID: [String: Video] = [:]
        private var ids: [String] = []
        private var skeletonCount = 0
        private var parent = VideoGrid(videos: [])
        private var hovered: IndexPath?
        private var lastNearEndCount = -1
        private let toast = ToastView()
        private var headerHost: NSHostingView<AnyView>?
        private var headerHeight: CGFloat = 0
        private var pendingRestore: CGFloat?

        override init() {
            super.init()
            collectionView.collectionViewLayout = VideoGridLayout()
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(VideoGridItem.self, forItemWithIdentifier: Self.itemID)
            collectionView.register(VideoRowItem.self, forItemWithIdentifier: Self.rowID)
            dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, indexPath, id in
                let rows = self?.parent.style == .rows
                let item = view.makeItem(withIdentifier: rows ? Self.rowID : Self.itemID, for: indexPath)
                if id.hasPrefix(VideoGrid.skeletonPrefix) { (item as? VideoCellItem)?.configureSkeleton() }
                else if let video = self?.videosByID[id], let cell = item as? VideoCellItem { cell.configureCell(video) }
                return item
            }
            collectionView.onHover = { [weak self] in self?.setHovered($0) }
            collectionView.onClick = { [weak self] in self?.open($0) }
            collectionView.creatorHit = { [weak self] path, point in
                guard let self else { return false }
                // 不感兴趣的卡片：只有「撤销」能点，其余地方不打开视频。
                if let video = self.video(at: path), video.disliked != nil {
                    if let card = self.collectionView.item(at: path)?.view as? VideoCardView,
                       card.isOverUndo(card.convert(point, from: self.collectionView)) { self.setDislike(nil, for: video) }
                    return true
                }
                guard let owner = self.video(at: path)?.ownerID,
                      let card = self.collectionView.item(at: path)?.view as? VideoCardView else { return false }
                guard card.isOverCreatorName(card.convert(point, from: self.collectionView)) else { return false }
                AppState.shared.openUser(owner)
                return true
            }
            collectionView.menuProvider = { [weak self] in self?.menu(for: $0) }

            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            // macOS 26+：交给系统管内边距，系统才会把它当作工具栏下面的主滚动视图，启用滚动边缘效果。
            // 更早的系统由 `VideoGridScrollView` 手动避开工具栏。
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            // 窗口 / 侧栏动画里 clip view 的宽度逐帧变化：每次都核对布局用的宽度，不一致就重排，
            // 避免布局停在比最终宽度窄一点的某一帧上。
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted),
                name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded),
                name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
            NotificationCenter.default.addObserver(
                self, selector: #selector(clipFrameChanged),
                name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            NotificationCenter.default.addObserver(
                self, selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }

        static let itemID = NSUserInterfaceItemIdentifier("VideoGridItem")
        static let rowID = NSUserInterfaceItemIdentifier("VideoRowItem")

        func update(_ new: VideoGrid) {
            if parent.restoreKey == nil, let key = new.restoreKey {
                pendingRestore = ScrollPositionStore.offset(for: key)
            }
            parent = new
            scrollView.pinnedHeader = new.pinnedHeader
            scrollView.onScrolled = new.onScrolled
            (collectionView.collectionViewLayout as? VideoGridLayout)?.rowMode = (new.style == .rows)
            updateHeader(new.header ?? new.widthHeader?(scrollView.contentView.bounds.width))
            var seen = Set<String>()
            let unique = new.videos.filter { seen.insert($0.id).inserted }
            let previous = videosByID
            videosByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
            // 同一个视频的内容变了（历史进度）：屏幕上的卡片原地更新。
            for path in collectionView.indexPathsForVisibleItems() {
                guard let id = dataSource.itemIdentifier(for: path), let video = videosByID[id], previous[id] != video else { continue }
                (collectionView.item(at: path) as? VideoCellItem)?.configureCell(video)
            }
            let newIDs = unique.map(\.id)
            // 翻页中：末尾补一排骨架卡片（列数与布局一致），不计入 `ids`，所以不影响"是否整体替换"的判断。
            var newSkeleton = 0
            if new.isLoadingMore, !newIDs.isEmpty, new.style == .cards {
                let width = scrollView.contentView.bounds.width
                let available = max(width - VideoGridMetrics.horizontalInset * 2, 1)
                let gap = VideoGridMetrics.spacing
                newSkeleton = max(1, Int(((available + gap) / (VideoGridMetrics.minItemWidth + gap)).rounded(.down)))
            }
            if new.style == .cards {
                (collectionView.collectionViewLayout as? VideoGridLayout)?.textInfo =
                    unique.map { VideoCardTextInfo($0) } + Array(repeating: nil, count: newSkeleton)
            }
            guard newIDs != ids || newSkeleton != skeletonCount else { return }
            skeletonCount = newSkeleton
            let displayIDs = newIDs + (0..<newSkeleton).map { "\(VideoGrid.skeletonPrefix)\($0)" }
            let replaced = (pendingRestore != nil && !newIDs.isEmpty) || !newIDs.starts(with: ids)      // 刷新 / 切换数据源：回到顶部
            // 静默刷新只是把看过的挪到前面、旧条目一个不少：停在原来的位置。
            let merged = pendingRestore == nil && !ids.isEmpty && Set(newIDs).isSuperset(of: ids)
            ids = newIDs
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(displayIDs)
            if replaced {
                // 换了数据源：整体刷新，回到顶部（有待恢复的位置时改为恢复）。
                dataSource.apply(snapshot, animatingDifferences: false)
                if let y = pendingRestore, !newIDs.isEmpty {
                    pendingRestore = nil
                    collectionView.layoutSubtreeIfNeeded()
                    scrollView.restore(offset: y)
                } else if !merged {
                    scrollView.scrollToTop()
                }
            } else {
                // 只是在末尾追加（滚动到底触发加载更多）：必须走**增量插入**。
                // `animatingDifferences: false` 在 AppKit 里等价于整个 `reloadData`：屏幕上所有卡片被丢弃重建，
                // 封面先清空再异步回填（闪一下），文字在重建中途错位重叠。用时长为 0 的动画组做增量更新，
                // 已有的卡片原封不动，只新增末尾的卡片。
                #if DEBUG
                let t0 = CACurrentMediaTime()
                #endif
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    dataSource.apply(snapshot, animatingDifferences: true)
                }
                #if DEBUG
                let line = String(format: "apply n=%d %.1fms\n", displayIDs.count, (CACurrentMediaTime() - t0) * 1000)
                if let h = FileHandle(forWritingAtPath: "/tmp/applytime.txt") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() } else { try? line.write(toFile: "/tmp/applytime.txt", atomically: true, encoding: .utf8) }
                #endif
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
            // 页头在独立的 NSHostingView 里，拿不到外层的 environment，这里显式注入。
            let wrapped = wrap(header)
            if let host = headerHost { host.rootView = wrapped } else {
                let host = NSHostingView(rootView: wrapped)
                collectionView.addSubview(host)
                headerHost = host
                collectionView.headerView = host
            }
            measureHeader()
        }

        private func wrap(_ header: AnyView) -> AnyView {
            AnyView(header.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
        }

        func measureHeader() {
            guard let host = headerHost else { return }
            let width = scrollView.contentView.bounds.width
            guard width > 0 else { return }
            if let build = parent.widthHeader { host.rootView = wrap(build(width)) }
            host.frame = NSRect(x: 0, y: 0, width: width, height: max(headerHeight, 1))
            let height = ceil(host.fittingSize.height)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            setHeaderHeight(height)
        }

        private func setHeaderHeight(_ height: CGFloat) {
            guard height != headerHeight else { return }
            headerHeight = height
            (collectionView.collectionViewLayout as? VideoGridLayout)?.headerHeight = height
        }

        // MARK: Scrolling

        @objc private func clipFrameChanged() {
            measureHeader()
            (collectionView.collectionViewLayout as? VideoGridLayout)?.invalidateIfWidthChanged()
        }

        @objc private func boundsChanged() {
            if let key = parent.restoreKey, pendingRestore == nil, scrollView.restoreTarget == nil, scrollView.window != nil, !ids.isEmpty {
                ScrollPositionStore.save(scrollView.contentView.bounds.origin.y, for: key)
            }
            // 滚动时鼠标没动，但卡片在鼠标底下换了：按当前指针位置重算悬停。
            collectionView.refreshHover()
            checkNearEnd()
        }

        private func checkNearEnd() {
            let visible = scrollView.contentView.bounds
            let total = collectionView.collectionViewLayout?.collectionViewContentSize.height ?? 0
            guard total > 0, visible.maxY > total - visible.height * 1.5,
                  lastNearEndCount != ids.count else { return }
            // 一次触控板手势（含惯性）最多触发一页：用力甩一下会冲过好几页的距离，每追加一页又进入"快到底"的范围，
            // 不限制就会一口气连翻好几页。惯性停下（`didEndLiveScroll`）后再复查，仍在底部才继续。
            if isLiveScrolling, triggeredInGesture { return }
            // 快速滚动：上一页刚追加完就又在底部附近，会连着触发好几页。两次分页之间至少隔 `nearEndCooldown`，
            // 冷却结束后再复查一次（还在底部就继续加载）。
            let wait = Self.nearEndCooldown - Date().timeIntervalSince(lastNearEndAt)
            if wait > 0 {
                if !nearEndRecheckPending {
                    nearEndRecheckPending = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                        self?.nearEndRecheckPending = false
                        self?.checkNearEnd()
                    }
                }
                return
            }
            lastNearEndCount = ids.count
            lastNearEndAt = Date()
            if isLiveScrolling { triggeredInGesture = true }
            parent.onNearEnd()
        }

        private static var nearEndCooldown: TimeInterval { 0.4 }
        private var lastNearEndAt = Date.distantPast
        private var isLiveScrolling = false
        private var triggeredInGesture = false
        @objc private func liveScrollStarted() { isLiveScrolling = true; triggeredInGesture = false }
        @objc private func liveScrollEnded() { isLiveScrolling = false; triggeredInGesture = false; lastNearEndCount = -1; checkNearEnd() }
        private var nearEndRecheckPending = false

        // MARK: Hover / click

        private func setHovered(_ indexPath: IndexPath?) {
            guard indexPath != hovered else { return }
            let settings = SettingsStore.shared
            let allowed = !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
            if let old = hovered, let item = collectionView.item(at: old) as? VideoCellItem {
                item.setCellHovered(false)
            }
            hovered = indexPath
            if allowed, let new = indexPath, let item = collectionView.item(at: new) as? VideoCellItem {
                item.setCellHovered(true)
            }
        }

        private func video(at indexPath: IndexPath) -> Video? {
            guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
            return videosByID[id]
        }

        private func open(_ indexPath: IndexPath) {
            guard let video = video(at: indexPath) else { return }
            if let onOpen = parent.onOpen { onOpen(video) } else { AppState.shared.open(video) }
        }

        // MARK: Context menu

        private func menu(for indexPath: IndexPath) -> NSMenu? {
            guard let video = video(at: indexPath) else { return nil }
            let menu = NSMenu()
            func add(_ title: String, _ icon: MenuIcon, _ handler: @escaping @MainActor () -> Void) {
                menu.addItem(ClosureMenuItem(title: title, icon: icon, handler: handler))
            }
            if let custom = parent.menu {
                for action in custom(video) { add(action.title, action.icon, action.handler) }
                return menu
            }
            if video.disliked != nil {
                add("撤销不感兴趣", .undo) { [self] in setDislike(nil, for: video) }
                return menu
            }
            add("打开", video.isLive ? .live : .open) { AppState.shared.open(video) }
            // 放在最后、单独一组。
            func addDelete() {
                guard parent.context == .history, let key = video.historyKey else { return }
                menu.addItem(.separator())
                add("删除记录", .delete) { [self] in run(removing: video) { try await VideoActions.deleteHistory(key: key) } }
            }
            if video.isLive {
                if let owner = video.ownerID { add("打开主播主页", .user) { AppState.shared.openUser(owner) } }
                addDelete()
                return menu
            }
            if parent.context == .watchLater {
                add("移出稍后再看", .removeWatchLater) { [self] in run(removing: video) { try await VideoActions.removeFromWatchLater(bvid: video.bvid) } }
            } else {
                add("添加到稍后再看", .watchLater) { [self] in run { try await VideoActions.addToWatchLater(bvid: video.bvid) } }
            }
            if case let .favorites(folderID) = parent.context {
                if let resource = video.favoriteResource {
                    let move = NSMenuItem(title: "移动到", action: nil, keyEquivalent: "")
                    move.setIcon(.folder)
                    let targets = NSMenu()
                    func moveTo(_ folder: FavoriteFolder) {
                        run(removing: video) { try await VideoActions.moveFavorite(resource: resource, from: folderID, to: folder) }
                    }
                    for folder in LibraryViewModel.store(for: .favorites).folders where folder.id != folderID {
                        targets.addItem(ClosureMenuItem(title: folder.title, icon: folder.isPrivate ? .privateFolder : .folder) { moveTo(folder) })
                    }
                    targets.addItem(.separator())
                    targets.addItem(ClosureMenuItem(title: "新建收藏夹…", icon: .newFolder) { FavoriteSheets.edit(nil, created: moveTo) })
                    move.submenu = targets
                    menu.addItem(move)
                }
                add("收藏到…", .favorite) { FavoriteSheets.pick(bvid: video.bvid) }
                add("取消收藏", .unfavorite) { [self] in run(removing: video) { try await VideoActions.removeFromFavorites(bvid: video.bvid, resource: video.favoriteResource, folderID: folderID) } }
            } else {
                add("收藏到…", .favorite) { FavoriteSheets.pick(bvid: video.bvid) }
            }
            menu.addItem(.separator())
            add("复制视频链接", .link) { [self] in show(VideoActions.copyLink(bvid: video.bvid)) }
            if let owner = video.ownerID { add("打开 UP 主", .user) { AppState.shared.openUser(owner) } }
            addDelete()
            if video.feedback != nil {
                menu.addItem(.separator())
                let parent = NSMenuItem(title: "不感兴趣", action: nil, keyEquivalent: "")
                parent.setIcon(.dislike)
                let reasons = NSMenu()
                for reason in DislikeReason.allCases {
                    reasons.addItem(ClosureMenuItem(title: reason.title, icon: reason.icon) { [self] in setDislike(reason, for: video) })
                }
                parent.submenu = reasons
                menu.addItem(parent)
            }
            return menu
        }

        private func setDislike(_ reason: DislikeReason?, for video: Video) {
            Task { [weak self] in
                do { try await DiscoveryViewModel.recommendedStore.setDislike(reason, for: video.id) }
                catch { self?.show(error.localizedDescription) }
            }
        }

        private func run(removing video: Video? = nil, _ action: @escaping () async throws -> String) {
            Task { [weak self] in
                do {
                    let message = try await action()
                    self?.show(message)
                    if let video { self?.parent.onRemoved(video) }
                } catch {
                    self?.show(error.localizedDescription)
                }
            }
        }

        private func show(_ text: String) {
            guard let container else { return }
            toast.show(text, in: container)
        }
    }
}

@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    init(title: String, icon: MenuIcon? = nil, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let icon { setIcon(icon) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

// MARK: - AppKit pieces

/// 内容区顶部要避开工具栏：把窗口给的安全区顶边设成滚动内容的上内边距，
/// 内容仍可滚到工具栏下面（工具栏的材质会模糊它）。
class VideoGridScrollView: NSScrollView {
    private var appliedTop: CGFloat = -1
    /// 刚恢复过滚动位置：别让首次布局把它又拉回顶部。
    private var keepsOffset = false

    /// 内容是否已经滚到顶部内缩区域下面（页头据此决定要不要铺毛玻璃）。
    var onScrolled: ((Bool) -> Void)? { didSet { reportScrolled(force: true) } }
    private var isScrolled = false

    /// 固定页头的高度，并进顶部安全区：内边距、滚动条、回到顶部都跟着让开。
    var pinnedHeader: CGFloat = 0 {
        didSet {
            guard pinnedHeader != oldValue else { return }
            let atTop = contentView.bounds.origin.y <= -contentInsets.top + 1
            additionalSafeAreaInsets.top = pinnedHeader
            needsLayout = true
            guard atTop, !keepsOffset else { return }
            layoutSubtreeIfNeeded()
            scrollToTop()
        }
    }

    func isUnderPinnedHeader(_ point: NSPoint) -> Bool {
        pinnedHeader > 0 && convert(bounds, to: nil).maxY - point.y < contentInsets.top
    }

    /// 页头空白处的点击不能落到从它后面经过的内容上。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isUnderPinnedHeader(superview?.convert(point, to: nil) ?? point) ? self : hit
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        reportScrolled()
    }

    private func reportScrolled(force: Bool = false) {
        let value = contentView.bounds.origin.y > -contentInsets.top + 1
        guard force || value != isScrolled else { return }
        isScrolled = value
        // 可能发生在 SwiftUI 更新过程中，推迟一拍再写状态。
        DispatchQueue.main.async { [weak self] in self?.onScrolled?(value) }
    }

    override func layout() {
        super.layout()
        // 重建的列表一拿到尺寸就当场回到原位置，赶在第一帧画出来之前；等定时重试会先闪一下页首。
        defer { applyRestore() }
        if #available(macOS 26.0, *) { return }
        let top = safeAreaInsets.top
        guard top != appliedTop else { return }
        let first = appliedTop < 0
        let atTop = first || contentView.bounds.origin.y <= -max(appliedTop, 0) + 1
        appliedTop = top
        contentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
        scrollerInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
        if atTop && !keepsOffset { scrollToTop() }
    }

    /// 正在等内容撑到足够高再恢复滚动位置（刚重建的列表还没排版，直接滚会被夹回顶部）。
    private(set) var restoreTarget: CGFloat?
    private var restoreAttempts = 0

    func restore(offset: CGFloat) {
        keepsOffset = true
        restoreTarget = offset
        restoreAttempts = 0
        tryRestore()
    }

    private func tryRestore() {
        applyRestore()
        guard restoreTarget != nil else { return }
        restoreAttempts += 1
        if restoreAttempts > 40 { restoreTarget = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.tryRestore() }
    }

    private func applyRestore() {
        guard let y = restoreTarget, bounds.width > 0 else { return }
        documentView?.layoutSubtreeIfNeeded()
        let docHeight = documentView?.frame.height ?? 0
        guard docHeight >= y + contentView.bounds.height - 1 else { return }
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
        if abs(contentView.bounds.origin.y - y) < 1 { restoreTarget = nil }
    }

    var showsBackToTop: Bool { true }
    private var backToTop: BackToTopButton?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, showsBackToTop, backToTop == nil { backToTop = BackToTopButton(scrollView: self) }
    }

    /// 限制触控板单个滚动事件的位移。用力甩的时候系统会给出单帧上千像素的位移（实测约 1600px/帧），
    /// 一整页（约 6 行）一两帧就飞过去了，新加载的内容还没看清就滚到了页尾。每帧最多滚过半屏的 30%。
    override func scrollWheel(with event: NSEvent) {
        let cap = max(contentView.bounds.height * 0.3, 240)
        if event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaY) > cap,
           let cg = event.cgEvent?.copy() {
            let limited = event.scrollingDeltaY > 0 ? cap : -cap
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(limited))
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(limited))
            if let clamped = NSEvent(cgEvent: cg) { super.scrollWheel(with: clamped); return }
        }
        super.scrollWheel(with: event)
    }

    func scrollToTop() {
        contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
        reflectScrolledClipView(contentView)
    }
}

final class VideoGridCollectionView: NSCollectionView {
    var onHover: ((IndexPath?) -> Void)?
    var onClick: ((IndexPath) -> Void)?
    /// 点击落在卡片上的 UP 主名字时返回 true（并已处理）：这时不再打开视频。
    var creatorHit: ((IndexPath, NSPoint) -> Bool)?
    var menuProvider: ((IndexPath) -> NSMenu?)?
    /// 页头：里面的控件自己管指针样式。
    weak var headerView: NSView?
    private var showsHand = false
    private var pressed: IndexPath?
    private weak var hoveredCreatorCard: VideoCardView?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    private func indexPath(for event: NSEvent) -> IndexPath? {
        indexPath(at: convert(event.locationInWindow, from: nil))
    }

    /// `indexPathForItem(at:)` 在超出可见宽度的横向流式布局里会一直返回 nil（悬停和点击都失效），
    /// 查不到时按屏幕上实际摆着的卡片判断。
    private func indexPath(at point: NSPoint) -> IndexPath? {
        if let path = indexPathForItem(at: point) { return path }
        return visibleItems().first { !$0.view.isHidden && $0.view.frame.contains(point) }.flatMap { self.indexPath(for: $0) }
    }

    /// 滚动或布局变化后按指针当前位置重算悬停。
    func refreshHover() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = visibleRect.contains(point) && !isPointerCovered(window.mouseLocationOutsideOfEventStream)
        let path = inside ? indexPath(at: point) : nil
        onHover?(path)
    }

    override func mouseMoved(with event: NSEvent) {
        if isPointerCovered(event.locationInWindow) {
            clearHover()
            if showsHand { NSCursor.arrow.set(); showsHand = false }
            return
        }
        let path = indexPath(for: event)
        onHover?(path)
        // 指针在页头里时不碰它：这里和页头控件都会收到移动事件，设回箭头会盖掉控件刚设的手型。刚从卡片移进来时还原一次。
        let inHeader = headerView?.frame.contains(convert(event.locationInWindow, from: nil)) ?? false
        var clickable = path != nil
        if let path, let card = item(at: path)?.view as? VideoCardView, card.disliked != nil {
            clickable = card.isOverUndo(card.convert(event.locationInWindow, from: nil))
        }
        if !inHeader || showsHand { (clickable ? NSCursor.pointingHand : NSCursor.arrow).set() }
        showsHand = clickable
        var card: VideoCardView?
        if let path { card = item(at: path)?.view as? VideoCardView }
        let over = card?.isOverCreatorName(card!.convert(event.locationInWindow, from: nil)) ?? false
        if hoveredCreatorCard !== card { hoveredCreatorCard?.setCreatorHovered(false) }
        card?.setCreatorHovered(over)
        hoveredCreatorCard = over ? card : nil
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    private func clearHover() {
        onHover?(nil)
        hoveredCreatorCard?.setCreatorHovered(false); hoveredCreatorCard = nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = indexPath(for: event)
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, pressed == indexPath(for: event) else { return }
        if creatorHit?(pressed, convert(event.locationInWindow, from: nil)) == true { return }
        onClick?(pressed)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPath(for: event) else { return nil }
        return menuProvider?(path)
    }

    override var acceptsFirstResponder: Bool { true }
}
