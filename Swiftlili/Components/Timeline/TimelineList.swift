import AppKit
import SwiftUI
import SwiftliliKit

/// 时间线列表（动态页、UP 主主页的动态标签共用）。
///
/// 为什么不是 SwiftUI 的 `LazyVStack`：条目高度各不相同（文字行数、图片宫格、视频附件），
/// SwiftUI 的懒加载栈在高度变化 / 滚动时要不断重算布局；这里用 `NSCollectionView`：
/// - 只有可见的几条会创建内容视图（复用）；
/// - 每条的高度在**入队时一次量好并缓存**（卡片里的图片版式都是固定比例，高度只取决于宽度和文字，
///   不依赖图片有没有加载完），布局阶段只是查表相加，滚动时没有任何测量；
/// - 内容仍用 SwiftUI 写（`DynamicCard`），放在 `NSHostingView` 里。
struct TimelineList<Item: Identifiable>: NSViewRepresentable where Item.ID == String {
    var items: [Item]
    /// 阅读列的最大宽度。窗口更宽时列居中。
    var columnWidth: CGFloat = 680
    var horizontalPadding: CGFloat = 24
    /// 列表上方、跟着一起滚动的页头。
    var header: AnyView?
    /// 影响显示的状态（点赞、进行中……）。值变了才会重建那一条的内容。
    var signature: (Item) -> Int = { _ in 0 }
    var content: (Item) -> AnyView
    var onNearEnd: () -> Void = {}
    /// 每一条上下各留多少空白（评论列表自己带内边距，传 0）。
    var rowPadding: CGFloat = 18
    var showsSeparator = true
    /// 要滚动到可见位置的那一条（例如点"回复"后，行内回复框撑高了这一行）。
    var revealID: String?
    /// 非空则记住 / 恢复滚动位置。
    var restoreKey: String?
    /// 翻页加载中：在末尾追加一条骨架卡片。
    var isLoadingMore = false
    /// 固定页头（`PinnedHeaderPage`）的高度，同 `VideoGrid`。
    var pinnedHeader: CGFloat = 0
    var onScrolled: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let c = context.coordinator
        container.addSubview(c.scrollView)
        c.scrollView.frame = container.bounds
        c.scrollView.autoresizingMask = [.width, .height]
        c.update(self)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.update(self) }

    // MARK: -

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()        // 复用：把顶部安全区当作内容内边距
        let collectionView = NSCollectionView()
        private let layout = TimelineLayout()
        private var dataSource: NSCollectionViewDiffableDataSource<Int, String>!
        private var parent: TimelineList!
        private var itemsByID: [String: Item] = [:]
        private var ids: [String] = []
        private var signatures: [String: Int] = [:]
        private var heights: [String: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0
        private let measurer = NSHostingView(rootView: AnyView(EmptyView()))
        private var headerHost: NSHostingView<AnyView>?
        private var headerHeight: CGFloat = 0
        private var lastNearEndCount = -1
        private var resizeWork: DispatchWorkItem?
        private var revealedID: String?
        private var needsFirstUpdate = false
        private var pendingReveal: String?
        private var pendingRestore: CGFloat?
        private var skeletonShown = false

        let itemID = NSUserInterfaceItemIdentifier("TimelineItem")

        override init() {
            super.init()
            layout.heightProvider = { [weak self] index in
                guard let self, index < self.ids.count else { return 200 }
                return self.heights[self.ids[index]] ?? 260
            }
            collectionView.collectionViewLayout = layout
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(TimelineItemView.self, forItemWithIdentifier: itemID)
            dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, indexPath, id in
                let item = view.makeItem(withIdentifier: self?.itemID ?? NSUserInterfaceItemIdentifier("TimelineItem"), for: indexPath) as! TimelineItemView
                if id == timelineSkeletonID {
                    item.host.rootView = AnyView(TimelineSkeletonCard().skeletonShimmer().padding(.vertical, 4))
                } else if let self, let model = self.itemsByID[id] {
                    item.host.rootView = self.wrap(self.parent.content(model))
                }
                return item
            }
            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            // macOS 26+：内边距交给系统；更早的系统由 `VideoGridScrollView` 手动避开工具栏。
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted),
                name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded),
                name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            NotificationCenter.default.addObserver(self, selector: #selector(frameChanged),
                name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }

        private func wrap(_ view: AnyView) -> AnyView {
            AnyView(view.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
        }

        // MARK: Update

        func update(_ new: TimelineList) {
            if parent?.restoreKey == nil, let key = new.restoreKey {
                pendingRestore = ScrollPositionStore.offset(for: key)
            }
            parent = new
            scrollView.pinnedHeader = new.pinnedHeader
            scrollView.onScrolled = new.onScrolled
            // 滚动视图还没有真实宽度（刚创建、还没排版）时不能量高度：按错误宽度量出的高度会让 16:9 的封面
            // 被塞进过矮 / 过高的行，宽度到了再重量时就是"先小后大"。等 `frameChanged` 拿到宽度后立刻重来。
            guard scrollView.contentView.bounds.width > 1 else { needsFirstUpdate = true; return }
            needsFirstUpdate = false
            layout.columnWidth = new.columnWidth
            layout.rowPadding = new.rowPadding
            layout.showsSeparator = new.showsSeparator
            layout.horizontalPadding = new.horizontalPadding
            updateHeader(new.header)

            var seen = Set<String>()
            let unique = new.items.filter { seen.insert($0.id).inserted }
            itemsByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
            let newIDs = unique.map(\.id)

            // 新条目：先量高度（宽度变了则全部重量）。
            let width = contentWidth
            if width != measuredWidth { heights.removeAll(); measuredWidth = width }
            for item in unique where heights[item.id] == nil { heights[item.id] = measure(item, width: width) }
            if new.revealID != revealedID { revealedID = new.revealID; pendingReveal = new.revealID }

            // 同一条但状态变了（点赞等）：重建内容；高度不变（互动栏高度固定）。
            var changed: [String] = []
            for item in unique {
                let sig = new.signature(item)
                if let old = signatures[item.id], old != sig { changed.append(item.id) }
                signatures[item.id] = sig
            }

            let newSkeleton = new.isLoadingMore && !newIDs.isEmpty
            if newIDs != ids || newSkeleton != skeletonShown {
                let idsChanged = newIDs != ids
                let replaced = (pendingRestore != nil && !newIDs.isEmpty) || !newIDs.starts(with: ids)
                ids = newIDs
                skeletonShown = newSkeleton
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIDs + (newSkeleton ? [timelineSkeletonID] : []))
                dataSource.apply(snapshot, animatingDifferences: false)
                layout.invalidateLayout()
                if replaced {
                    if let y = pendingRestore, !newIDs.isEmpty {
                        pendingRestore = nil
                        collectionView.layoutSubtreeIfNeeded()
                        scrollView.restore(offset: y)
                    } else {
                        scrollView.scrollToTop()
                    }
                }
                if idsChanged { lastNearEndCount = -1 }
            }
            // 状态变了的行：内容重建，高度重新量（行内回复框、展开回复这类会改变行高）。
            var heightChanged = false
            for id in changed {
                if let item = itemsByID[id] {
                    let h = measure(item, width: width)
                    if h != heights[id] { heights[id] = h; heightChanged = true }
                }
                refreshVisible(id)
            }
            if heightChanged { layout.invalidateLayout() }
            if let id = pendingReveal { pendingReveal = nil; reveal(id) }
            checkNearEnd()
        }

        private func reveal(_ id: String) {
            guard let index = ids.firstIndex(of: id) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.collectionView.animator().scrollToItems(
                    at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
            }
        }

        private func refreshVisible(_ id: String) {
            guard let index = ids.firstIndex(of: id),
                  let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? TimelineItemView,
                  let model = itemsByID[id] else { return }
            item.host.rootView = wrap(parent.content(model))
        }

        private var contentWidth: CGFloat {
            let clip = scrollView.contentView.bounds.width
            return min(parent.columnWidth, max(clip - parent.horizontalPadding * 2, 100))
        }

        /// 用一个离屏的 NSHostingView 量出这一条在给定宽度下的高度。
        private func measure(_ item: Item, width: CGFloat) -> CGFloat {
            // 必须把内容限定成目标宽度再量：`fittingSize` 用的是"理想尺寸"，不会自己采用 frame 的宽度，
            // 带固定比例的子视图（16:9 封面、正方形图）会因此量出接近 0 的高度。
            measurer.rootView = wrap(AnyView(parent.content(item).frame(width: width)))
            measurer.frame = NSRect(x: 0, y: 0, width: width, height: 100)
            measurer.layoutSubtreeIfNeeded()
            return ceil(measurer.fittingSize.height) + parent.rowPadding * 2 + (parent.showsSeparator ? 1 : 0)
        }

        // MARK: Header

        private func updateHeader(_ header: AnyView?) {
            guard let header else {
                headerHost?.removeFromSuperview(); headerHost = nil
                setHeaderHeight(0); return
            }
            let wrapped = wrap(AnyView(header.frame(width: contentWidth, alignment: .leading)))
            if let host = headerHost { host.rootView = wrapped } else {
                let host = NSHostingView(rootView: wrapped)
                collectionView.addSubview(host)
                headerHost = host
            }
            measureHeader()
        }

        private func measureHeader() {
            guard let host = headerHost else { return }
            let width = contentWidth
            host.rootView = wrap(parent.header.map { AnyView($0.frame(width: width, alignment: .leading)) } ?? AnyView(EmptyView()))
            host.frame = NSRect(x: 0, y: 0, width: width, height: max(headerHeight, 1))
            let height = ceil(host.fittingSize.height)
            host.frame = NSRect(x: (scrollView.contentView.bounds.width - width) / 2, y: 0, width: width, height: height)
            setHeaderHeight(height)
        }

        private func setHeaderHeight(_ h: CGFloat) {
            guard h != headerHeight else { return }
            headerHeight = h
            layout.headerHeight = h
        }

        // MARK: Scrolling / resize

        @objc private func frameChanged() {
            if needsFirstUpdate, scrollView.contentView.bounds.width > 1, parent != nil {
                update(parent)          // 第一次拿到宽度：立刻按真实宽度量并显示，不等防抖
                return
            }
            // 宽度变了：量好的高度全部作废；缩放过程中不逐帧重量，停下 0.12 秒后量一次。
            layout.invalidateLayout()
            resizeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.remeasure() }
            }
            resizeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }

        private func remeasure() {
            guard parent != nil else { return }
            let width = contentWidth
            guard width != measuredWidth else { return }
            measuredWidth = width
            for id in ids { if let item = itemsByID[id] { heights[id] = measure(item, width: width) } }
            measureHeader()
            layout.invalidateLayout()
        }

        @objc private func boundsChanged() {
            if let key = parent?.restoreKey, pendingRestore == nil, scrollView.restoreTarget == nil, scrollView.window != nil, !ids.isEmpty {
                ScrollPositionStore.save(scrollView.contentView.bounds.origin.y, for: key)
            }
            checkNearEnd()
        }

        private func checkNearEnd() {
            let visible = scrollView.contentView.bounds
            let total = layout.collectionViewContentSize.height
            guard total > 0, visible.maxY > total - visible.height * 1.5, lastNearEndCount != ids.count else { return }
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

        private static var nearEndCooldown: TimeInterval { 1.5 }
        private var lastNearEndAt = Date.distantPast
        private var isLiveScrolling = false
        private var triggeredInGesture = false
        @objc private func liveScrollStarted() { isLiveScrolling = true; triggeredInGesture = false }
        @objc private func liveScrollEnded() { isLiveScrolling = false; triggeredInGesture = false; lastNearEndCount = -1; checkNearEnd() }
        private var nearEndRecheckPending = false
    }
}

/// 单列时间线布局：每条高度由外部提供（已缓存），整列在窗口里居中。
final class TimelineLayout: NSCollectionViewLayout {
    var rowPadding: CGFloat = 18 { didSet { if rowPadding != oldValue { invalidateLayout() } } }
    var showsSeparator = true

    var heightProvider: (Int) -> CGFloat = { _ in 200 }
    var columnWidth: CGFloat = 680
    var horizontalPadding: CGFloat = 24
    var headerHeight: CGFloat = 0 { didSet { if headerHeight != oldValue { invalidateLayout() } } }
    var rowSpacing: CGFloat = 0
    /// 列表末尾留给页脚的高度；页脚的位置是 `footerY`。
    var footerHeight: CGFloat = 0 { didSet { if footerHeight != oldValue { invalidateLayout() } } }
    var bottomPadding: CGFloat = 24
    private(set) var footerY: CGFloat = 0
    /// 当前每一行的宽度。
    var rowWidth: CGFloat { min(columnWidth, max(currentWidth - horizontalPadding * 2, 100)) }

    private var frames: [CGRect] = []
    private var contentHeight: CGFloat = 0
    private var preparedWidth: CGFloat = 0

    private var currentWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let width = currentWidth
        preparedWidth = width
        let w = rowWidth
        let x = (width - w) / 2
        let count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        frames.removeAll(keepingCapacity: true)
        var y = headerHeight
        for i in 0..<count {
            let h = heightProvider(i)
            frames.append(CGRect(x: x, y: y, width: w, height: h))
            y += h + (i < count - 1 ? rowSpacing : 0)
        }
        footerY = y
        contentHeight = y + footerHeight + bottomPadding
    }

    override var collectionViewContentSize: NSSize { NSSize(width: preparedWidth, height: contentHeight) }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result: [NSCollectionViewLayoutAttributes] = []
        // 二分找到第一条与 rect 相交的，再顺序往后取。
        var lo = 0, hi = frames.count
        while lo < hi { let mid = (lo + hi) / 2; if frames[mid].maxY < rect.minY { lo = mid + 1 } else { hi = mid } }
        var i = lo
        while i < frames.count, frames[i].minY <= rect.maxY {
            let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: i, section: 0))
            a.frame = frames[i]
            result.append(a)
            i += 1
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < frames.count else { return nil }
        let a = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        a.frame = frames[indexPath.item]
        return a
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - preparedWidth) > 0.5
    }
}

/// 一条时间线内容：一个装着 SwiftUI 内容的 NSHostingView，上下留白，底部一条分隔线。
final class TimelineItemView: NSCollectionViewItem {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let separator = NSBox()

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        separator.boxType = .separator
        root.addSubview(host)
        root.addSubview(separator)
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let layout = collectionView?.collectionViewLayout as? TimelineLayout
        let pad = layout?.rowPadding ?? 18
        let sep: CGFloat = (layout?.showsSeparator ?? true) ? 1 : 0
        separator.isHidden = sep == 0
        host.frame = NSRect(x: 0, y: pad, width: view.bounds.width, height: max(view.bounds.height - pad * 2 - sep, 0))
        separator.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: 1)
    }
}

private let timelineSkeletonID = "__skeleton-0"
