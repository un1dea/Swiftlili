import Combine
import SwiftUI
import UIKit
import SwiftliliKit

/// 视频卡片列表：`UICollectionView`（格子复用 + 固定尺寸 + 封面按需降采样）。
///
/// 之前用 SwiftUI 的 `LazyVGrid`：滚过的卡片视图不会被回收，数量越多布局 / 重绘越重，滚得越深帧率越低；
/// 封面还按原图大小解码。这里每个格子是复用的 UIKit 视图，布局是纯数学（不做自适应测量），滚多深都一样快。
enum VideoCollectionFooter: Equatable {
    case none
    case loading
    case message(String, retryable: Bool)
    case end(String)
}

/// 列表的滚动过程：首页搜索框据此决定收起 / 展开。
enum VideoCollectionScroll {
    /// 手势滚了多少（向下为正），以及离列表顶部多远。
    case moved(by: CGFloat, offset: CGFloat)
    /// 松手前一小段时间里手指最快的速度（pt/s，向下滚为正）。手指离屏前往往已经慢下来，只看最后一刻会把猛滑判成慢滑。
    case released(velocity: CGFloat)
}

/// 列表所在的上下文：决定长按菜单里是「添加」还是「移出」。
enum VideoCollectionContext: Equatable {
    case normal
    case history
    case watchLater
    case favorites(folderID: Int64)
}

/// 视频网格的版面尺寸。
enum VideoGridMetrics {
    static let margin: CGFloat = 14
    static let spacing: CGFloat = 12
    private static let minColumnWidth: CGFloat = 170

    /// iPad 封面放大：按宽度定列数——横屏 4 列，竖屏 3 列；iPhone 按最小列宽自适应。
    static func columns(forWidth width: CGFloat) -> Int {
        UIDevice.current.userInterfaceIdiom == .pad
            ? (width >= 960 ? 4 : (width >= 640 ? 3 : 2))
            : max(2, Int((width - 2 * margin + spacing) / (minColumnWidth + spacing)))
    }

    /// 连续几列封面（含中间的列距）有多宽：首页搜索框用它和封面对齐。
    static func width(ofColumns count: Int, in width: CGFloat) -> CGFloat {
        let columns = CGFloat(columns(forWidth: width))
        let column = (width - 2 * margin - (columns - 1) * spacing) / columns
        return CGFloat(count) * column + CGFloat(count - 1) * spacing
    }
}

/// 首页专用版面：「继续观看」横排 + 「为你推荐」网格中穿插通栏大卡。
struct VideoCollectionHome {
    var continueWatching: [Video] = []
    var onShowHistory: () -> Void = {}
    /// 搜索框收起时顶部渐变跟着缩短。
    var morph: HomeSearchMorph?
    /// 顶部留白里属于大标题行的部分：它随内容滚走，顶部渐变只按搜索框的高度算。
    var titleHeight: CGFloat = 0
}

struct VideoCollection: UIViewRepresentable {
    let videos: [Video]
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = SafeInsets.tabBarClearance(phone: 84, pad: 20)
    var header: AnyView?
    /// 列表头的固定高度；nil = 按内容自适应。头部高度会随滚动重新测量时，固定高度能避免列表被来回推动。
    var headerHeight: CGFloat?
    var footer: VideoCollectionFooter = .none
    var onNearEnd: (Video) -> Void = { _ in }
    var onSelect: (Video) -> Void = { _ in }
    var onRetry: () -> Void = {}
    var onRefresh: (() async -> Void)?
    var context: VideoCollectionContext = .normal
    /// 从列表里移出了一条（稍后再看 / 取消收藏成功后）。
    var onRemoved: (Video) -> Void = { _ in }
    /// 每次滚动都会回调，接收方不要在里面触发整页刷新。
    var onScroll: ((VideoCollectionScroll) -> Void)?
    /// 顶上只有状态栏和玻璃圆钮、没有文字：渐变只盖住状态栏。
    var fadesOnlyStatusBar = false
    /// 顶部用整块毛玻璃代替渐变，值是毛玻璃的下沿。
    var frostedBottom: CGFloat?
    /// nil = 普通网格。
    var home: VideoCollectionHome?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let layout = UICollectionViewCompositionalLayout { [weak coordinator] section, env in
            coordinator?.layoutSection(section, env) ?? NSCollectionLayoutSection(group: .horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)),
                subitems: [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)))]))
        }
        let view = TopAnchoredCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.delegate = coordinator
        coordinator.configure(view)
        if onRefresh != nil {
            let refresh = UIRefreshControl()
            refresh.addTarget(coordinator, action: #selector(Coordinator.didPullToRefresh(_:)), for: .valueChanged)
            view.refreshControl = refresh
        }
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(self, view: view)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        enum Item: Hashable { case header, shelf(String), video(String), hero(String), footer, skeleton(Int) }
        enum Section: Hashable { case header, shelf, grid(Int), hero(Int), footer }

        var parent: VideoCollection!
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
        private var byID: [String: Video] = [:]
        private var order: [String] = []
        private var shelfByID: [String: Video] = [:]
        private var lastInsets: (CGFloat, CGFloat) = (-1, -1)
        /// 正在应用的内容：排版按它算每一排的高度（要赶在数据源换完之前就拿得到）。
        private var planned = NSDiffableDataSourceSnapshot<Section, Item>()
        private weak var collection: UICollectionView?
        private var morphObservation: AnyCancellable?

        // 版面常量（与首页其它控件的页边距一致：14pt）。
        private let margin = VideoGridMetrics.margin
        private let spacing = VideoGridMetrics.spacing
        private let rowSpacing: CGFloat = 20

        func configure(_ view: UICollectionView) {
            collection = view
            NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak view] _ in
                MainActor.assumeIsolated { view?.collectionViewLayout.invalidateLayout(); view?.reloadData() }
            }
            NotificationCenter.default.addObserver(forName: MobileCoverAspect.didChange, object: nil, queue: .main) { [weak view] _ in
                MainActor.assumeIsolated { view?.collectionViewLayout.invalidateLayout(); view?.reloadData() }
            }
            #if DEBUG
            // 调试：`-debugScrollBench` —— 每帧把列表往下滚 14pt，滚 20 秒，统计掉帧（帧间隔 > 1.5 个周期算掉帧）。
            if ProcessInfo.processInfo.arguments.contains("-debugScrollBench") { ScrollBench.start(on: view) }
            #endif
            let videoCell = UICollectionView.CellRegistration<VideoCardCell, String> { [weak self] cell, _, id in
                if let video = self?.byID[id] { cell.configure(video); cell.onUndo = { self?.setDislike(nil, for: video) } }
            }
            let shelfCell = UICollectionView.CellRegistration<VideoCardCell, String> { [weak self] cell, _, id in
                if let video = self?.shelfByID[id] { cell.configure(video) }
            }
            let heroCell = UICollectionView.CellRegistration<VideoCardCell, String> { [weak self] cell, _, id in
                if let video = self?.byID[id] { cell.configure(video, large: true); cell.onUndo = { self?.setDislike(nil, for: video) } }
            }
            let titleView = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] cell, _, indexPath in
                let isShelf = self?.dataSource.sectionIdentifier(for: indexPath.section) == .shelf
                let showAll = self?.parent.home?.onShowHistory
                cell.contentConfiguration = UIHostingConfiguration {
                    HomeSectionTitle(title: isShelf ? "继续观看" : "为你推荐", action: isShelf ? showAll : nil)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }
            let headerCell = UICollectionView.CellRegistration<UnshiftedHostingCell, Int> { [weak self] cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration { self?.parent.header ?? AnyView(EmptyView()) }
                    .margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }
            let skeletonCell = UICollectionView.CellRegistration<SkeletonCardCell, Int> { _, _, _ in }
            let footerCell = UICollectionView.CellRegistration<FooterCell, Int> { [weak self] cell, _, _ in
                guard let self else { return }
                cell.apply(self.parent.footer, retry: { [weak self] in self?.parent.onRetry() })
            }
            dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: view) { view, indexPath, item in
                switch item {
                case .header: return view.dequeueConfiguredReusableCell(using: headerCell, for: indexPath, item: 0)
                case .video(let id): return view.dequeueConfiguredReusableCell(using: videoCell, for: indexPath, item: id)
                case .shelf(let id): return view.dequeueConfiguredReusableCell(using: shelfCell, for: indexPath, item: id)
                case .hero(let id): return view.dequeueConfiguredReusableCell(using: heroCell, for: indexPath, item: id)
                case .footer: return view.dequeueConfiguredReusableCell(using: footerCell, for: indexPath, item: 0)
                case .skeleton(let n): return view.dequeueConfiguredReusableCell(using: skeletonCell, for: indexPath, item: n)
                }
            }
            dataSource.supplementaryViewProvider = { view, _, indexPath in
                view.dequeueConfiguredReusableSupplementary(using: titleView, for: indexPath)
            }
            // 首页的分段依赖列数：宽度变了（旋转 / 折叠展开）要重新分一次。
            (view as? TopAnchoredCollectionView)?.onWidthChange = { [weak self, weak view] in
                guard let self, let view, self.parent?.home != nil else { return }
                DispatchQueue.main.async { self.update(self.parent, view: view) }
            }
        }

        func update(_ new: VideoCollection, view: UICollectionView) {
            parent = new
            // 去重（同一页里出现重复稿件时，diffable 数据源会直接崩）。
            var seen = Set<String>()
            var ids: [String] = []
            var map: [String: Video] = [:]
            for video in new.videos where seen.insert(video.id).inserted { ids.append(video.id); map[video.id] = video }
            let changed = map.filter { id, video in byID[id].map { $0 != video } ?? false }.map(\.key)
            byID = map

            if let morph = new.home?.morph, morphObservation == nil {
                morphObservation = morph.$isCollapsed.dropFirst().sink { [weak view] collapsed in
                    (view as? TopAnchoredCollectionView)?.setFadeShortened(collapsed, animated: true)
                }
            }

            let insets = (new.topInset, new.bottomInset)
            if insets != lastInsets {
                let first = lastInsets.0 < 0
                // 旋转 / 折叠展开后顶部留白变了：本来停在顶部的列表要跟着留在新的顶部，
                // 否则起始位置和换方向前不一致（第一行被搜索框盖住或多出一截空白）。
                let wasAtTop = !first && abs(view.contentOffset.y + view.contentInset.top) < 2
                let shift = view.contentInset.top - insets.0
                lastInsets = insets
                view.contentInset = UIEdgeInsets(top: insets.0, left: 0, bottom: insets.1, right: 0)
                view.verticalScrollIndicatorInsets = view.contentInset
                if !first, shift != 0 { view.contentOffset.y = wasAtTop ? -insets.0 : view.contentOffset.y + shift }
                if let top = view as? TopAnchoredCollectionView {
                    if first { top.anchorsToTopOnFirstLayout = true }
                    if new.frostedBottom == nil { top.setTopFade(controlsBottom: insets.0 - (new.home?.titleHeight ?? 0)) }
                    top.setFadeShortened(new.fadesOnlyStatusBar || new.home?.morph?.isCollapsed == true, animated: false)
                }
            }

            if let bottom = new.frostedBottom { (view as? TopAnchoredCollectionView)?.setTopFrost(bottom: bottom) }

            var shelfMap: [String: Video] = [:]
            var shelfIDs: [String] = []
            for video in new.home?.continueWatching ?? [] where shelfMap[video.id] == nil { shelfMap[video.id] = video; shelfIDs.append(video.id) }
            let shelfChanged = shelfMap.filter { id, video in shelfByID[id].map { $0 != video } ?? false }.map(\.key)
            shelfByID = shelfMap

            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            if new.header != nil {
                snapshot.appendSections([.header])
                snapshot.appendItems([.header], toSection: .header)
            }
            if !shelfIDs.isEmpty {
                snapshot.appendSections([.shelf])
                snapshot.appendItems(shelfIDs.map { .shelf($0) }, toSection: .shelf)
            }
            // 首次加载（还没有任何条目）：用骨架卡片代替页脚转圈。
            var showsSkeleton = ids.isEmpty && new.footer == .loading
            #if DEBUG
            // 调试：`-debugSkeletonCards` 一直显示骨架卡片（看封面比例设置是否生效）。
            let forceSkeleton = ProcessInfo.processInfo.arguments.contains("-debugSkeletonCards")
            if forceSkeleton { showsSkeleton = true }
            #else
            let forceSkeleton = false
            #endif
            var chunk = 0
            var rest = forceSkeleton ? [] : ids[...]
            if new.home != nil {
                // 每段：几行网格 + 一张通栏大卡（4 列及以上放两张并排）。凑不满一段的留在最后的网格里。
                // 和排版用同一个宽度：要扣掉左右安全区（Duo 右侧的状态栏竖列），否则列数算多、网格末行空一半。
                let usable = view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right
                let columns = self.columns(forWidth: usable > 0 ? usable : 390)
                let perGrid = columns * (columns <= 2 ? 3 : 2), perHero = columns >= 4 ? 2 : 1
                while rest.count >= perGrid + perHero {
                    snapshot.appendSections([.grid(chunk), .hero(chunk)])
                    snapshot.appendItems(rest.prefix(perGrid).map { .video($0) }, toSection: .grid(chunk))
                    snapshot.appendItems(rest.dropFirst(perGrid).prefix(perHero).map { .hero($0) }, toSection: .hero(chunk))
                    rest = rest.dropFirst(perGrid + perHero)
                    chunk += 1
                }
            }
            let tail = Section.grid(chunk)
            snapshot.appendSections([tail, .footer])
            if showsSkeleton { snapshot.appendItems((0..<20).map { .skeleton($0) }, toSection: tail) }
            snapshot.appendItems(rest.map { .video($0) }, toSection: tail)
            // 翻页加载：在末尾追加一排骨架卡片，代替页脚转圈（加载完被真实卡片顶替）。
            let showsMoreSkeleton = !ids.isEmpty && new.footer == .loading
            if showsMoreSkeleton { snapshot.appendItems((100..<104).map { .skeleton($0) }, toSection: tail) }
            if new.footer != .none, !showsSkeleton, !showsMoreSkeleton { snapshot.appendItems([.footer], toSection: .footer) }
            order = ids
            // 内容变了才应用；只是页脚 / 头部状态变了也要刷新对应格子。
            // 同一个视频的内容变了（历史进度）也要重新配置，否则静默刷新后封面进度条不动。
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            let stale = Set(changed.flatMap { [Item.video($0), .hero($0)] } + shelfChanged.map { .shelf($0) })
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 == .footer || $0 == .header || (stale.contains($0) && shown.contains($0)) })
            let before = dataSource.snapshot().sectionIdentifiers
            let hadShelf = before.contains(.shelf), hadHeader = before.contains(.header)
            // 标题变了、条目换了，每一排留几行标题要重新算。
            let relayout = !changed.isEmpty || !shelfChanged.isEmpty || planned.itemIdentifiers != snapshot.itemIdentifiers
            planned = snapshot
            dataSource.apply(snapshot, animatingDifferences: false)
            if relayout { view.collectionViewLayout.invalidateLayout() }
            // 「继续观看」「正在直播」是后到的：本来停在顶部就保持在顶部，让它露出来。
            if hadShelf != !shelfIDs.isEmpty || hadHeader != (new.header != nil) {
                view.collectionViewLayout.invalidateLayout()
                if view.contentOffset.y + view.contentInset.top < 2 { view.contentOffset.y = -view.contentInset.top }
            }
        }

        // MARK: 版面

        /// 分页器自己的左右安全区（iPad 和 iPhone Duo 右边是竖排的标签栏）。
        ///
        /// 分页的每一页是并排放着的：第 0 页在屏幕里，系统给它算出标签栏的安全区；第 1、2 页在屏幕外，系统算出来是 0。
        /// 于是离屏页按更宽的宽度排版，滑进来后安全区才生效、整页重排——封面从大变小。
        /// 所以分页里的列表不再读自己这页的安全区，统一用分页器的（对每一页都一样）。
        private func pagerInsets() -> UIEdgeInsets? {
            var responder: UIResponder? = collection
            while let current = responder {
                if let pager = current as? PagerController { return pager.view.safeAreaInsets }
                responder = current.next
            }
            return nil
        }

        private func columns(forWidth width: CGFloat) -> Int { VideoGridMetrics.columns(forWidth: width) }

        /// `gap` = 标题上方额外的留白（标题贴底）。
        private func sectionTitle(gap: CGFloat = 0) -> NSCollectionLayoutBoundarySupplementaryItem {
            let height = ceil(UIFont.preferredFont(forTextStyle: .title3).lineHeight) + 4 + gap
            return NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
        }

        /// 一排的高度由这一排里最长的标题决定：有两行的就整排留两行，全是一行就收紧（与 macOS 一致）。骨架按两行。
        private func rowHeight(_ row: ArraySlice<Item>, width: CGFloat) -> CGFloat {
            let twoLines = row.contains { item in
                switch item {
                case .video(let id), .hero(let id): return byID[id].map { VideoCardCell.needsTwoLines($0.title, width: width) } ?? true
                case .shelf(let id): return shelfByID[id].map { VideoCardCell.needsTwoLines($0.title, width: width) } ?? true
                default: return true
                }
            }
            return VideoCardCell.height(forWidth: width, twoLines: twoLines)
        }

        /// 网格：逐排定高。`leading` 是第一列的左边距。
        private func grid(_ items: [Item], columns: Int, itemWidth: CGFloat, leading: CGFloat) -> NSCollectionLayoutGroup {
            var frames: [CGRect] = []
            var y: CGFloat = 0
            for start in stride(from: 0, to: items.count, by: columns) {
                let row = items[start..<min(start + columns, items.count)]
                let height = rowHeight(row, width: itemWidth)
                for column in 0..<row.count {
                    frames.append(CGRect(x: leading + CGFloat(column) * (itemWidth + spacing), y: y, width: itemWidth, height: height))
                }
                y += height + rowSpacing
            }
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(1, y - rowSpacing)))
            return NSCollectionLayoutGroup.custom(layoutSize: size) { _ in frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) } }
        }

        private func plannedItems(_ section: Section?) -> [Item] {
            guard let section, planned.sectionIdentifiers.contains(section) else { return [] }
            return planned.itemIdentifiers(inSection: section)
        }

        func layoutSection(_ index: Int, _ env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
            // 系统会按这一页自己的安全区（own）缩进每个 section；分页里再补上「分页器的安全区 − 自己的」，
            // 合计恒等于分页器的安全区，页与页之间不再有差别。
            let pager = pagerInsets()
            let own = collection?.safeAreaInsets ?? .zero
            let extraL = pager.map { $0.left - own.left } ?? 0
            let extraR = pager.map { $0.right - own.right } ?? 0
            let width = env.container.effectiveContentSize.width - extraL - extraR
            let section: NSCollectionLayoutSection
            let identifier = dataSource?.sectionIdentifier(for: index)
            let hasShelf = dataSource?.snapshot().sectionIdentifiers.contains(.shelf) ?? false
            switch identifier {
            case .grid(let n)?, .hero(let n)?:
                let isHero: Bool
                if case .hero? = identifier { isHero = true } else { isHero = false }
                let columns = isHero ? (self.columns(forWidth: width) >= 4 ? 2 : 1) : self.columns(forWidth: width)
                let itemW = (width - 2 * margin - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                let items = plannedItems(identifier)
                if items.isEmpty {
                    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1))
                    section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
                } else {
                    section = NSCollectionLayoutSection(group: grid(items, columns: columns, itemWidth: itemW, leading: margin + extraL))
                    section.interGroupSpacing = rowSpacing
                }
                // 顶部控件到第一行封面的距离 = 行与行之间的距离（rowSpacing），所有页面一致。
                section.contentInsets = .init(top: rowSpacing, leading: 0, bottom: parent.home == nil ? 8 : 0, trailing: 0)
                let hasHeader = dataSource?.snapshot().sectionIdentifiers.contains(.header) ?? false
                if hasShelf || (parent.home != nil && hasHeader), !isHero, n == 0 {
                    let title = sectionTitle()
                    title.contentInsets = .init(top: 0, leading: margin + extraL, bottom: 0, trailing: margin + extraR)
                    section.boundarySupplementaryItems = [title]
                    section.supplementaryContentInsetsReference = .none
                    section.contentInsets.top = 12
                }
            case .shelf?:
                let itemW: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 240 : 230
                let height = rowHeight(plannedItems(identifier)[...], width: itemW)
                let size = NSCollectionLayoutSize(widthDimension: .absolute(itemW), heightDimension: .absolute(height))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = spacing
                section.orthogonalScrollingBehavior = .continuous
                section.contentInsets = .init(top: 12, leading: margin + extraL, bottom: 20, trailing: margin + extraR)
                let title = sectionTitle(gap: 16)
                section.boundarySupplementaryItems = [title]
                section.contentInsets.top = 12
            case .header?:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                  heightDimension: parent.headerHeight.map { .absolute($0) } ?? .estimated(40))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                group.contentInsets = .init(top: 0, leading: extraL, bottom: 0, trailing: extraR)
                section = NSCollectionLayoutSection(group: group)
            default:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                group.contentInsets = .init(top: 0, leading: extraL, bottom: 0, trailing: extraR)
                section = NSCollectionLayoutSection(group: group)
            }
            return section
        }

        // MARK: 滚动过程

        /// 上一次的滚动位置（0 = 列表顶部），用来算这一帧滚了多少。
        private var lastOffset: CGFloat?
        /// 拖动中最近的手指速度，用来在松手时找出最快的一刻。
        private var speeds: [(time: CFTimeInterval, value: CGFloat)] = []
        private static let speedWindow: CFTimeInterval = 0.12

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let report = parent?.onScroll else { return }
            let y = scrollView.contentOffset.y + scrollView.contentInset.top
            defer { lastOffset = y }
            if scrollView.isDragging {
                let now = CACurrentMediaTime()
                speeds.removeAll { now - $0.time > Self.speedWindow }
                speeds.append((now, -scrollView.panGestureRecognizer.velocity(in: scrollView).y))
            }
            let bottom = scrollView.contentSize.height + scrollView.contentInset.top + scrollView.contentInset.bottom - scrollView.bounds.height
            // 只有手势带来的滚动才算位移；内容刷新、程序化跳转和底部回弹都不算，但位置照报（回到顶部要能展开）。
            let isUserScroll = (scrollView.isTracking || scrollView.isDecelerating) && y < bottom
            report(.moved(by: isUserScroll ? y - (lastOffset ?? y) : 0, offset: y))
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let now = CACurrentMediaTime()
            let recent = speeds.filter { now - $0.time <= Self.speedWindow }.map(\.value) + [velocity.y * 1000]   // 系统给的是 pt/ms
            speeds.removeAll()
            let peak = recent.max { abs($0) < abs($1) } ?? 0
            // 最后往回带了一下的不算这个方向的甩动。
            parent?.onScroll?(.released(velocity: peak * velocity.y < 0 ? 0 : peak))
        }

        // MARK: 代理

        func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let video = video(at: indexPath), video.disliked == nil else { return }
            parent.onSelect(video)
        }

        private func video(at indexPath: IndexPath) -> Video? {
            switch dataSource.itemIdentifier(for: indexPath) {
            case .video(let id)?, .hero(let id)?: return byID[id]
            case .shelf(let id)?: return shelfByID[id]
            default: return nil
            }
        }

        // MARK: 长按菜单（与 macOS 右键菜单一致）

        func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
            guard let video = video(at: indexPath), !video.isCollection else { return nil }
            return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                if video.disliked != nil {
                    return UIMenu(children: [UIAction(title: "撤销不感兴趣", image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                        self.setDislike(nil, for: video)
                    }])
                }
                var actions: [UIMenuElement] = [
                    UIAction(title: "打开", image: UIImage(systemName: "play.rectangle")) { _ in self.parent.onSelect(video) }
                ]
                var delete: [UIMenuElement] = []
                if self.parent.context == .history, let key = video.historyKey {
                    delete = [UIMenu(options: .displayInline, children: [
                        UIAction(title: "删除记录", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                            self.run(removing: video) { try await VideoActions.deleteHistory(key: key) }
                        }
                    ])]
                }
                if video.isLive { return UIMenu(children: actions + delete) }
                switch self.parent.context {
                case .watchLater:
                    actions.append(UIAction(title: "移出稍后再看", image: UIImage(systemName: "clock.badge.xmark")) { _ in
                        self.run(removing: video) { try await VideoActions.removeFromWatchLater(bvid: video.bvid) }
                    })
                default:
                    actions.append(UIAction(title: "添加到稍后再看", image: UIImage(systemName: "clock")) { _ in
                        self.run { try await VideoActions.addToWatchLater(bvid: video.bvid) }
                    })
                }
                let pick = UIAction(title: "收藏到…", image: UIImage(systemName: "star")) { _ in
                    FavoriteSheets.pick(bvid: video.bvid)
                }
                if case let .favorites(folderID) = self.parent.context {
                    if let resource = video.favoriteResource { actions.append(self.moveMenu(video, resource: resource, from: folderID)) }
                    actions.append(pick)
                    actions.append(UIAction(title: "取消收藏", image: UIImage(systemName: "star.slash")) { _ in
                        self.run(removing: video) { try await VideoActions.removeFromFavorites(bvid: video.bvid, resource: video.favoriteResource, folderID: folderID) }
                    })
                } else {
                    actions.append(pick)
                }
                let copy = UIAction(title: "复制视频链接", image: UIImage(systemName: "link")) { _ in
                    Toast.show(VideoActions.copyLink(bvid: video.bvid))
                }
                var dislike: [UIMenuElement] = []
                if video.feedback != nil {
                    let reasons = DislikeReason.allCases.map { reason in
                        UIAction(title: reason.title) { _ in self.setDislike(reason, for: video) }
                    }
                    dislike = [UIMenu(options: .displayInline, children: [
                        UIMenu(title: "不感兴趣", image: UIImage(systemName: "hand.thumbsdown"), children: reasons)
                    ])]
                }
                return UIMenu(children: actions + [UIMenu(options: .displayInline, children: [copy])] + delete + dislike)
            }
        }

        /// 「移动到」：收藏夹列表在子菜单打开时现取。
        private func moveMenu(_ video: Video, resource: String, from: Int64) -> UIMenu {
            func move(to folder: FavoriteFolder) {
                run(removing: video) { try await VideoActions.moveFavorite(resource: resource, from: from, to: folder) }
            }
            let folders = UIDeferredMenuElement.uncached { completion in
                Task { @MainActor in
                    guard let user = SessionModel.current?.user,
                          let list = try? await FavoriteService.folders(mid: user.id) else { completion([]); return }
                    completion(list.filter { $0.id != from }.map { folder in
                        UIAction(title: folder.title, image: UIImage(systemName: folder.isPrivate ? "lock" : "folder")) { _ in move(to: folder) }
                    })
                }
            }
            let new = UIAction(title: "新建收藏夹…", image: UIImage(systemName: "folder.badge.plus")) { _ in
                FavoriteSheets.edit(nil, created: move(to:))
            }
            return UIMenu(title: "移动到", image: UIImage(systemName: "folder"),
                          children: [folders, UIMenu(options: .displayInline, children: [new])])
        }

        /// 长按时被「托起」的预览：只托起封面（和封面同一圆角，透明底），文字留在原处。
        /// 之前托起的是整张卡片（封面 + 文字），文字区会带着一块灰底，圆角也和封面对不上。
        func collectionView(_ view: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            guard let indexPath = configuration.identifier as? NSIndexPath as IndexPath?,
                  let cell = view.cellForItem(at: indexPath) as? VideoCardCell else { return nil }
            let cover = cell.coverView
            let params = UIPreviewParameters()
            params.backgroundColor = .clear
            params.visiblePath = UIBezierPath(roundedRect: cover.bounds, cornerRadius: VideoCardCell.coverCornerRadius)
            return UITargetedPreview(view: cover, parameters: params)
        }

        func collectionView(_ view: UICollectionView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            self.collectionView(view, previewForHighlightingContextMenuWithConfiguration: configuration)
        }

        private func setDislike(_ reason: DislikeReason?, for video: Video) {
            Task { @MainActor in
                do { try await DiscoveryViewModel.recommendedStore.setDislike(reason, for: video.id) }
                catch { Toast.show(error.localizedDescription) }
            }
        }

        /// 不感兴趣的卡片按下时不缩放（格子里的「撤销」按钮照常可点）。
        func collectionView(_ view: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
            video(at: indexPath)?.disliked == nil
        }

        private func run(removing video: Video? = nil, _ action: @escaping () async throws -> String) {
            Task { @MainActor [weak self] in
                do {
                    let message = try await action()
                    Toast.show(message)
                    if let video { self?.parent.onRemoved(video) }
                } catch {
                    Toast.show(error.localizedDescription)
                }
            }
        }

        func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            let id: String
            switch dataSource.itemIdentifier(for: indexPath) {
            case .video(let value)?, .hero(let value)?: id = value
            default: return
            }
            guard let position = order.firstIndex(of: id), position >= order.count - 6,
                  let last = order.last, let video = byID[last] else { return }
            parent.onNearEnd(video)
        }

        @objc func didPullToRefresh(_ control: UIRefreshControl) {
            guard let refresh = parent.onRefresh else { control.endRefreshing(); return }
            // 刷新放进独立 Task：列表内容变化不会取消它。
            Task { @MainActor in
                await refresh()
                control.endRefreshing()
            }
        }
    }
}

/// 第一次有了尺寸之后，把内容顶对齐到 `-contentInset.top`（否则列表会从第一行的中间开始）。
final class TopAnchoredCollectionView: UICollectionView {
    var anchorsToTopOnFirstLayout = false
    var onWidthChange: (() -> Void)?
    private var lastWidth: CGFloat = 0
    private var fade: TopFadeView?
    private var frost: TopFrostView?

    /// 列表从页面顶上的控件后面滚过时带顶部渐变，`controlsBottom` 是控件底边（就是列表的顶部留白）。
    func setTopFade(controlsBottom: CGFloat) {
        guard controlsBottom > 0 else { return }
        let view = fade ?? TopFadeView()
        if fade == nil {
            fade = view
            addSubview(view)
            if #available(iOS 26.0, *) { topEdgeEffect.isHidden = true }
        }
        view.controlsBottom = controlsBottom
        setNeedsLayout()
    }

    /// 用整块毛玻璃代替渐变，`bottom` 是它的下沿。
    func setTopFrost(bottom: CGFloat) {
        let view = frost ?? TopFrostView()
        if frost == nil {
            frost = view
            addSubview(view)
            if #available(iOS 26.0, *) { topEdgeEffect.isHidden = true }
        }
        view.bottom = bottom
        setNeedsLayout()
    }

    /// 顶上只剩状态栏和玻璃圆钮、没有文字时，渐变往上收，只盖住状态栏。
    func setFadeShortened(_ shortened: Bool, animated: Bool) {
        guard let fade else { return }
        let transform = CGAffineTransform(translationX: 0, y: shortened ? min(SafeInsets.top - fade.controlsBottom, 0) : 0)
        guard fade.transform != transform else { return }
        guard animated else { fade.transform = transform; return }
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) { fade.transform = transform }
    }

    /// 滚动时每帧都会走 `layoutSubviews`：渐变钉在可见区域顶端，深浅跟着滚动距离。
    private func layoutFade() {
        if let frost {
            frost.frame = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: frost.bottom)
            frost.update(scrolled: bounds.minY + contentInset.top)
        }
        guard let fade else { return }
        fade.tail = TopFadeView.currentTail
        fade.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: fade.length)
        fade.center = CGPoint(x: bounds.midX, y: bounds.minY + fade.length / 2)
        fade.alpha = TopFadeView.strength(scrolled: bounds.minY + contentInset.top)
    }

    override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
        super.init(frame: frame, collectionViewLayout: layout)
        // iPad 右侧的标签栏算在安全区里：内容让开它，滚动条仍贴着屏幕右边缘。
        if UIDevice.current.userInterfaceIdiom == .pad { automaticallyAdjustsScrollIndicatorInsets = false }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// iPad 右侧标签栏占的宽度。分页里离屏页自己的安全区是 0，要取最外层分页器的。
    var padTrailingInset: CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        var inset = safeAreaInsets.right
        var responder: UIResponder? = self
        while let current = responder {
            if let pager = current as? PagerController { inset = pager.view.safeAreaInsets.right }
            responder = current.next
        }
        return inset
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutFade()
        let usable = bounds.width - safeAreaInsets.left - safeAreaInsets.right
        if usable != lastWidth { lastWidth = usable; onWidthChange?() }
        guard anchorsToTopOnFirstLayout, bounds.height > 0 else { return }
        anchorsToTopOnFirstLayout = false
        contentOffset = CGPoint(x: 0, y: -contentInset.top)
    }
}

// MARK: - 视频卡片格子

/// 视频卡片（Apple 风格：内容为主、文字安静）。
/// - 封面：见 `CoverView`；数据和时长用白字直接写在底部渐变上，没有玻璃和胶囊。
/// - 直播：左上角粉色「直播」标识（带圆点），右下不再放时长。
/// - 文字：标题（Subheadline / Medium，两行）→ UP 主（Caption / 次要色）→ 播放与时间（Caption2 / 三级色）。
///   列表里不放弹幕数、评论数（进详情页才看）。字体走 `UIFontMetrics`，跟随系统字号。
/// - 按下：弹性缩放到 0.97，松开回弹。
final class VideoCardCell: UICollectionViewCell {
    private let cover = CoverView(radius: VideoCardCell.coverRadius)
    private let statsLabel = UILabel()
    private let durationLabel = UILabel()
    private let liveBadge = InsetLabel()
    private let liveDot = UIView()
    /// 左上角的推荐理由。
    private let tagBadge = UIView()
    private let tagIcon = UIImageView()
    private let tagLabel = UILabel()
    private var liveIsOffline = false
    /// 「不感兴趣」的遮盖层，用到时才建。
    private var dislikeView: DislikeCoverView?
    private var disliked: DislikeReason?
    private var videoID = ""
    var onUndo: () -> Void = {}
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var watchedFraction: CGFloat = 0
    private let titleLabel = UILabel()
    private let bylineLabel = UILabel()
    private var imageURL: URL?
    private var loadTask: Task<Void, Never>?

    // 排版（HIG `typography.md`：用字重 / 字号 / 颜色三件事做层级）：
    // 封面（底部压一条渐变，左下播放 / 弹幕、右下时长，数据贴着画面） → 标题（semibold，唯一的重点）→ UP 主 · 时间（一行，次级灰）。
    private static let titleLines = 2
    private static var titleFont: UIFont { UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 24) }
    private static var bylineFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12.5, weight: .regular), maximumPointSize: 20) }
    private static let coverToTitle: CGFloat = 10
    private static let titleToByline: CGFloat = 5
    private static let coverRadius: CGFloat = 14
    static var coverCornerRadius: CGFloat { coverRadius }
    /// 长按菜单托起的就是封面。
    var coverView: UIView { cover }

    /// 骨架屏用：封面下面三行文字（标题两行、UP 主）的中线、行高和灰条占宽。
    static var textLines: [(midY: CGFloat, height: CGFloat, width: CGFloat)] {
        let title = ceil(titleFont.lineHeight), byline = ceil(bylineFont.lineHeight)
        return [(coverToTitle + title / 2, title, 1), (coverToTitle + title * 1.5, title, 0.62),
                (coverToTitle + title * 2 + titleToByline + byline / 2, byline, 0.4)]
    }

    /// 高度只由宽度、当前字号和这一排留几行标题决定。
    static func height(forWidth width: CGFloat, twoLines: Bool = true) -> CGFloat {
        width * MobileCoverAspect.current.heightRatio + coverToTitle + ceil(titleFont.lineHeight) * CGFloat(twoLines ? titleLines : 1)
            + titleToByline + ceil(bylineFont.lineHeight)
    }

    /// 标题的单行宽度只跟文字和字号有关，量一次就够。
    private static var titleWidths: [String: CGFloat] = [:]
    private static var measuredPointSize: CGFloat = 0

    static func needsTwoLines(_ title: String, width: CGFloat) -> Bool {
        let font = titleFont
        if font.pointSize != measuredPointSize { measuredPointSize = font.pointSize; titleWidths = [:] }
        let measured = titleWidths[title] ?? ceil((title as NSString).size(withAttributes: [.font: font]).width)
        titleWidths[title] = measured
        return measured > width - 2      // 标签两边各缩 1pt
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        statsLabel.textColor = .white
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        durationLabel.textAlignment = .right
        liveBadge.text = "直播"
        liveBadge.font = .systemFont(ofSize: 11, weight: .bold)
        liveBadge.textColor = .white
        liveBadge.textAlignment = .center
        liveBadge.backgroundColor = CoverStyle.accentTag
        liveBadge.layer.cornerRadius = CoverPalette.tagRadius
        liveBadge.layer.cornerCurve = .continuous
        liveBadge.clipsToBounds = true

        titleLabel.numberOfLines = Self.titleLines
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        bylineLabel.textColor = .secondaryLabel
        bylineLabel.lineBreakMode = .byTruncatingTail

        contentView.addSubview(cover)
        cover.addSubview(statsLabel)
        cover.addSubview(durationLabel)
        cover.addSubview(liveBadge)
        tagBadge.layer.cornerRadius = CoverPalette.tagRadius
        tagBadge.layer.cornerCurve = .continuous
        tagLabel.font = .systemFont(ofSize: 11, weight: .bold)
        tagLabel.textColor = .white
        tagIcon.tintColor = .white
        tagIcon.contentMode = .scaleAspectFit
        tagBadge.addSubview(tagIcon)
        tagBadge.addSubview(tagLabel)
        cover.addSubview(tagBadge)
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.35)
        progressTrack.layer.cornerRadius = 2
        progressTrack.layer.cornerCurve = .continuous
        progressTrack.clipsToBounds = true
        progressTrack.isUserInteractionEnabled = false
        progressFill.backgroundColor = UIColor(named: "AccentColor") ?? .systemPink
        progressTrack.addSubview(progressFill)
        cover.addSubview(progressTrack)
        progressTrack.isHidden = true
        liveDot.backgroundColor = .white
        liveDot.layer.cornerRadius = 2.5
        liveBadge.addSubview(liveDot)
        [titleLabel, bylineLabel].forEach { contentView.addSubview($0) }
        applyFonts()
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyFonts() {
        titleLabel.font = Self.titleFont
        bylineLabel.font = Self.bylineFont
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let coverH = w * MobileCoverAspect.current.heightRatio
        cover.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        dislikeView?.frame = cover.frame
        var y = cover.frame.maxY + Self.coverToTitle
        // 这一排留几行由版面按整排决定，格子从自己拿到的高度得知：同一排的 UP 主行因此水平。
        let twoLines = contentView.bounds.height >= Self.height(forWidth: w) - 0.5
        let titleH = ceil(Self.titleFont.lineHeight) * CGFloat(twoLines ? Self.titleLines : 1)
        // 顶对齐：单行标题不要在两行的高度里居中（UILabel 默认垂直居中）。
        let fit = min(titleH, ceil(titleLabel.sizeThatFits(CGSize(width: w - 2, height: titleH)).height))
        titleLabel.frame = CGRect(x: 1, y: y, width: w - 2, height: fit)
        y += titleH + Self.titleToByline
        bylineLabel.frame = CGRect(x: 1, y: y, width: w - 2, height: ceil(Self.bylineFont.lineHeight))

        let hasBar = !progressTrack.isHidden
        let barInset: CGFloat = 10, barH: CGFloat = 4, barGap: CGFloat = 8
        cover.scrimHeight = CoverPalette.scrimHeight + (hasBar ? 24 : 0)
        if hasBar {
            // 历史记录：内缩圆头进度条，数据行在它上面，和进度条左对齐。
            let barW = max(0, w - barInset * 2)
            let barY = coverH - barGap - barH
            statsLabel.frame = CGRect(x: barInset, y: barY - 21, width: barW, height: 16)
            progressTrack.frame = CGRect(x: barInset, y: barY, width: barW, height: barH)
            progressFill.frame = CGRect(x: 0, y: 0, width: watchedFraction > 0 ? min(barW, max(barH, barW * watchedFraction)) : 0, height: barH)
        } else {
            // 封面底部一行：左 = 播放 / 弹幕，右 = 时长（时长优先保证完整显示）。
            let inset: CGFloat = 9
            let rowH: CGFloat = 16, rowY = coverH - rowH - 8
            durationLabel.sizeToFit()
            let dw = durationLabel.isHidden ? 0 : ceil(durationLabel.bounds.width)
            durationLabel.frame = CGRect(x: w - inset - dw, y: rowY, width: dw, height: rowH)
            let sx = inset
            statsLabel.frame = CGRect(x: sx, y: rowY, width: max(0, w - inset * 2 - dw - 6), height: rowH)
        }
        liveBadge.frame = CGRect(x: 8, y: 8, width: liveIsOffline ? 52 : 50, height: 20)
        liveDot.frame = CGRect(x: 9, y: 7.5, width: 5, height: 5)
        let iconSpace: CGFloat = tagIcon.isHidden ? 0 : 15
        let textWidth = min(ceil(tagLabel.intrinsicContentSize.width), max(0, w - 28 - iconSpace))
        tagBadge.frame = CGRect(x: 8, y: 8, width: textWidth + iconSpace + 12, height: 20)
        tagIcon.frame = CGRect(x: 6, y: 4, width: 12, height: 12)
        tagLabel.frame = CGRect(x: 6 + iconSpace, y: 0, width: textWidth, height: 20)
    }

    private static let upMarkImage = UIGraphicsImageRenderer(size: UPMark.size).image { context in
        let g = context.cgContext
        g.addPath(UPMark.path)
        g.setLineWidth(UPMark.lineWidth)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        g.setStrokeColor(UIColor.black.cgColor)
        g.strokePath()
    }.withRenderingMode(.alwaysTemplate)

    /// 「UP」小标 + 间隔，随字号（动态字体）等比缩放，相对大写字母高度垂直居中。
    private static func upMarkText(font: UIFont) -> NSAttributedString {
        let k = font.pointSize / 12.5
        let size = CGSize(width: UPMark.size.width * k, height: UPMark.size.height * k)
        let attachment = NSTextAttachment(image: upMarkImage)
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - size.height) / 2, width: size.width, height: size.height)
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: "\u{2009}\u{2009}"))
        text.addAttributes([.font: font, .foregroundColor: UIColor.secondaryLabel], range: NSRange(location: 0, length: text.length))
        return text
    }

    func configure(_ video: Video, large: Bool = false) {
        applyFonts()
        // 同一张卡片刚点了「不感兴趣」/ 撤销才做过渡动画；复用过来的直接到位。
        let same = videoID == video.id
        videoID = video.id
        setDisliked(video.disliked, animated: same)
        titleLabel.text = video.title
        let isLive = video.liveRoomID != nil

        // UP 主（略重）· 发布时间（常规）：同一行、同一灰度，靠字重分主次。
        let byline = NSMutableAttributedString()
        if !isLive, !video.creator.isEmpty { byline.append(Self.upMarkText(font: Self.bylineFont)) }
        byline.append(NSAttributedString(string: video.creator,
            attributes: [.font: UIFont.systemFont(ofSize: Self.bylineFont.pointSize, weight: .medium)]))
        if !video.published.isEmpty {
            byline.append(NSAttributedString(string: video.creator.isEmpty ? video.published : " · \(video.published)", attributes: [.font: Self.bylineFont]))
        }
        bylineLabel.attributedText = byline

        liveBadge.isHidden = !isLive
        let kind = CoverTagKind(video.tag)
        tagBadge.isHidden = isLive || video.tag.isEmpty
        tagBadge.backgroundColor = kind?.color ?? UIColor(white: 0.32, alpha: 1)
        tagIcon.image = kind.flatMap { UIImage(named: $0.iconName)?.withRenderingMode(.alwaysTemplate) }
        tagIcon.isHidden = kind == nil
        tagLabel.text = video.tag
        watchedFraction = CGFloat(video.watchedFraction ?? 0)
        progressTrack.isHidden = video.watchedFraction == nil
        // 未开播：灰色标记（"未开播"），圆点与封面一起淡下去，和"直播中"的粉色区分开。
        let offline = isLive && video.liveOffline
        liveBadge.text = offline ? "未开播" : "直播"
        liveBadge.backgroundColor = offline ? UIColor(white: 0.32, alpha: 1) : CoverStyle.accentTag
        liveDot.isHidden = offline
        liveIsOffline = offline
        liveBadge.leftInset = offline ? 0 : 10
        durationLabel.isHidden = isLive || video.duration.isEmpty || video.watchedFraction != nil   // 历史记录的时长并进了数据项
        durationLabel.text = video.duration
        statsLabel.attributedText = Self.statsText(video, isLive: isLive)
        setNeedsLayout()   // 有无观看进度会改变底部一行的布局
        accessibilityLabel = [isLive ? "直播" : nil, video.tag, video.title, video.creator, video.views, video.danmaku]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        accessibilityTraits = .button
        if let disliked = video.disliked {
            accessibilityLabel = "\(video.title)，\(disliked.notice)"
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: "撤销不感兴趣") { [weak self] _ in self?.onUndo(); return true }]
        } else {
            accessibilityCustomActions = nil
        }
        setNeedsLayout()

        let url = Self.thumbnailURL(video.thumbnailURL, large: large)
        imageURL = url
        loadTask?.cancel()
        cover.layer.removeAllAnimations()
        if let hit = ImageCache.shared.cachedImage(for: url) {
            defer { updateDislikeImage() }
            cover.image = hit
            cover.alpha = 1
            return
        }
        cover.image = nil
        guard let url else { return }
        loadTask = Task { [weak self] in
            let image = await ImageCache.shared.load(url)
            guard !Task.isCancelled, let self, self.imageURL == url else { return }
            self.cover.image = image
            self.updateDislikeImage()
            self.cover.alpha = 0
            UIView.animate(withDuration: 0.22) { self.cover.alpha = 1 }   // 网络图淡入，不"啪"地跳出来
        }
    }

    /// 封面左下角的数据：▶ 播放数  💬 弹幕数（去掉"播放 / 弹幕"字样，用图标表意）。直播只显示人气文字。
    private static func statsText(_ video: Video, isLive: Bool) -> NSAttributedString {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let white: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let result = NSMutableAttributedString()
        if isLive { return NSAttributedString(string: video.views, attributes: white) }
        /// 图标按数字的大写高度垂直居中（附件默认坐在基线上，会比数字偏高 / 偏低）。
        func icon(_ symbol: String) -> NSAttributedString? {
            let image: UIImage?
            if symbol.hasPrefix("Icon") {
                // 自定义矢量图（弹幕）：缩成 13pt 见方的白色位图。
                let side: CGFloat = 13
                let source = UIImage(named: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal)
                image = source.map { src in
                    UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                        src.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
                    }.withRenderingMode(.alwaysOriginal)
                }
            } else {
                image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
            }
            guard let image else { return nil }
            let attachment = NSTextAttachment(image: image)
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            return NSAttributedString(attachment: attachment)
        }
        func item(_ symbol: String, _ value: String, unit: String) {
            let text = value.replacingOccurrences(of: unit, with: "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            if result.length > 0 { result.append(NSAttributedString(string: "   ", attributes: white)) }
            if let icon = icon(symbol) { result.append(icon) }
            result.append(NSAttributedString(string: " " + text, attributes: white))
        }
        // 历史记录：看到的时间和总时长合成一项（「看到 02:15 / 04:52」「已看完 · 04:52」），不再另放一枚时长。
        var views = video.views
        if video.watchedFraction != nil, !video.duration.isEmpty {
            views += (views.hasPrefix("看到") ? " / " : " · ") + video.duration
        }
        item("play.fill", views, unit: "播放")
        // 层次：看到的时间是主角，总时长退一档。
        if video.watchedFraction != nil, !video.duration.isEmpty,
           let r = result.string.range(of: (views.hasPrefix("看到") ? " / " : " · ") + video.duration, options: .backwards) {
            result.addAttribute(.foregroundColor, value: UIColor.white.withAlphaComponent(0.78), range: NSRange(r, in: result.string))
        }
        item("IconDanmaku", video.danmaku, unit: "弹幕")
        return result
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        imageURL = nil
        cover.image = nil
        cover.alpha = 1
        transform = .identity
        videoID = ""
        setDisliked(nil, animated: false)
    }

    private func setDisliked(_ reason: DislikeReason?, animated: Bool) {
        guard reason != disliked else { return }
        disliked = reason
        let apply = { [self] in
            if let reason {
                let view = dislikeView ?? DislikeCoverView(radius: Self.coverRadius) { [weak self] in self?.onUndo() }
                if dislikeView == nil { contentView.addSubview(view); dislikeView = view }
                view.reason = reason
                view.isHidden = false
                updateDislikeImage()
            } else {
                dislikeView?.isHidden = true
            }
            titleLabel.alpha = reason == nil ? 1 : 0.35
            bylineLabel.alpha = reason == nil ? 1 : 0.35
            setNeedsLayout()
            layoutIfNeeded()
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else { UIView.performWithoutAnimation(apply); return }
        UIView.transition(with: contentView, duration: 0.25, options: .transitionCrossDissolve, animations: apply)
    }

    private func updateDislikeImage() {
        guard disliked != nil else { return }
        dislikeView?.setCover(cover.image, key: videoID)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
                self.alpha = self.isHighlighted ? 0.92 : 1
            }
        }
    }

    /// B 站图床支持按尺寸裁剪缩小（`@宽w_高h_1c.webp`）：列表里只要 ~2× 的小图，不要几百 KB 的原图。
    static func thumbnailURL(_ url: URL?, large: Bool = false) -> URL? {
        guard let url, let host = url.host, host.hasSuffix("hdslb.com") else { return url }
        let s = url.absoluteString
        guard !s.contains("@") else { return url }
        let suffix = MobileCoverAspect.current.thumbnailSuffix
        return URL(string: s + (large ? suffix.replacingOccurrences(of: "480w_270h", with: "960w_540h").replacingOccurrences(of: "480w_360h", with: "960w_720h") : suffix)) ?? url
    }
}

/// 「不感兴趣」生效后盖在封面上：模糊的封面 + 难过脸 + 说明 + 撤销。
private final class DislikeCoverView: UIView {
    private let picture = UIImageView()
    private let face = UIImageView(image: UIImage(named: "IconFaceSad")?.withRenderingMode(.alwaysTemplate))
    private let message = UILabel()
    private let button = UIButton(type: .system)
    var reason = DislikeReason.content { didSet { message.text = reason.notice } }
    private static let blurCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 40; return c
    }()

    init(radius: CGFloat, undo: @escaping () -> Void) {
        super.init(frame: .zero)
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = UIColor(white: 0.25, alpha: 1)
        picture.contentMode = .scaleAspectFill
        let shade = UIView()
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        face.tintColor = .white
        face.contentMode = .scaleAspectFit
        message.font = .systemFont(ofSize: 12.5, weight: .semibold)
        message.textColor = .white
        message.textAlignment = .center
        var style = UIButton.Configuration.filled()
        style.title = "撤销"
        style.baseBackgroundColor = UIColor.white.withAlphaComponent(0.22)
        style.baseForegroundColor = .white
        style.cornerStyle = .capsule
        style.contentInsets = .init(top: 0, leading: 0, bottom: 0, trailing: 0)
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var next = attributes; next.font = .systemFont(ofSize: 12.5, weight: .semibold); return next
        }
        button.configuration = style
        button.addAction(UIAction { _ in undo() }, for: .touchUpInside)
        for view in [picture, shade, face, message, button] { addSubview(view) }
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    required init?(coder: NSCoder) { fatalError() }

    func setCover(_ cover: UIImage?, key: String) {
        guard let source = cover?.cgImage else { picture.image = nil; return }
        let cacheKey = "\(key)|\(source.width)" as NSString
        if let hit = Self.blurCache.object(forKey: cacheKey) { picture.image = hit; return }
        let blurred = CoverBlur.blurred(source).map { UIImage(cgImage: $0) }
        if let blurred { Self.blurCache.setObject(blurred, forKey: cacheKey) }
        picture.image = blurred
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 图标、说明、按钮作为一组竖直居中；窄卡片的封面高度只有 100pt 左右。
        var y = floor((bounds.height - (28 + 5 + 16 + 8 + 28)) / 2)
        face.frame = CGRect(x: floor((bounds.width - 28) / 2), y: y, width: 28, height: 28)
        y += 28 + 5
        message.frame = CGRect(x: 6, y: y, width: max(0, bounds.width - 12), height: 16)
        y += 16 + 8
        button.frame = CGRect(x: floor((bounds.width - 68) / 2), y: y, width: 68, height: 28)
    }
}

/// 左侧留出圆点位置的标签。
private final class InsetLabel: UILabel {
    var leftInset: CGFloat = 10
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: UIEdgeInsets(top: 0, left: leftInset, bottom: 0, right: 0))) }
}

// MARK: - 页脚（加载中 / 错误 / 没有更多 / 空）

final class FooterCell: UICollectionViewCell {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var retry: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .callout)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        button.setTitle("重试", for: .normal)
        button.configuration = .bordered()
        button.addAction(UIAction { [weak self] _ in self?.retry() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [spinner, label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ state: VideoCollectionFooter, retry: @escaping () -> Void) {
        self.retry = retry
        spinner.stopAnimating(); spinner.isHidden = true
        label.isHidden = true; button.isHidden = true
        switch state {
        case .none: break
        case .loading: spinner.isHidden = false; spinner.startAnimating()
        case .message(let text, let retryable):
            label.text = text; label.isHidden = false; button.isHidden = !retryable
        case .end(let text):
            label.text = text; label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = .tertiaryLabel; label.isHidden = false
        }
    }
}


#if DEBUG
/// 滚动基准：用 CADisplayLink 驱动列表自动向下滚，记录帧间隔。结果写到 /tmp/scrollbench.txt。
@MainActor
final class ScrollBench: NSObject {
    private static var current: ScrollBench?
    private weak var view: UIScrollView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [Double] = []
    private var started: CFTimeInterval = 0
    private var marks: [(Double, Int)] = []   // (秒, 当时的掉帧累计)

    static func start(on view: UIScrollView) {
        guard current == nil else { return }
        let bench = ScrollBench(); bench.view = view; current = bench
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { bench.begin() }
    }

    private func begin() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        started = CACurrentMediaTime()
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let view else { return }
        let now = l.timestamp
        if last > 0 { gaps.append(now - last) }
        last = now
        view.contentOffset.y += 14
        let t = CACurrentMediaTime() - started
        let period = l.targetTimestamp - l.timestamp
        if Int(t) > marks.count {
            let dropped = gaps.filter { $0 > period * 1.5 }.count
            marks.append((t, dropped))
        }
        if t > 20 { finish(period: period) }
    }

    private func finish(period: Double) {
        link?.invalidate(); link = nil
        let dropped = gaps.filter { $0 > period * 1.5 }.count
        let worst = gaps.max() ?? 0
        let avg = gaps.isEmpty ? 0 : gaps.reduce(0, +) / Double(gaps.count)
        func hitchesBetween(_ a: Int, _ b: Int) -> Int {
            let lo = marks.indices.contains(a) ? marks[a].1 : 0
            let hi = marks.indices.contains(b) ? marks[b].1 : dropped
            return hi - lo
        }
        let text = "frames=\(gaps.count) avgFPS=\(String(format: "%.1f", 1 / max(avg, 0.0001))) dropped=\(dropped) worstMs=\(Int(worst * 1000)) first5s=\(hitchesBetween(0, 5)) last5s=\(hitchesBetween(14, 19)) offset=\(Int(view?.contentOffset.y ?? 0))"
        try? text.write(toFile: "/tmp/scrollbench.txt", atomically: true, encoding: .utf8)
    }
}
#endif

/// 页头单元格不参与安全区避让：`UIHostingConfiguration` 默认会在单元格滑进状态栏区域时把内容往下顶，
/// 页头文字就跟着手指移位、压到下面的卡片上。
final class UnshiftedHostingCell: UICollectionViewCell {
    override var safeAreaInsets: UIEdgeInsets { .zero }
    /// 这个时间点之前的高度变化带动画（输入栏展开、收起是人点出来的）。
    static var animatesResizeUntil: CFTimeInterval = 0
    /// 内容自己变高（图片、表情、展开）时直接到位，不让下面的行跟着滑动。
    override func invalidateIntrinsicContentSize() {
        if CACurrentMediaTime() < Self.animatesResizeUntil, let list = superview as? UICollectionView {
            super.invalidateIntrinsicContentSize()
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                list.layoutIfNeeded()
            }
        } else {
            UIView.performWithoutAnimation { super.invalidateIntrinsicContentSize() }
        }
    }
}
