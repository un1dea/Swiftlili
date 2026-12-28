import SwiftUI
import UIKit

/// 跟着最新一条走的列表（直播聊天）。
struct RowCollectionTail {
    /// 当前是否停在末尾；用户往回翻时变成 false，新内容不再带着画面走。
    var isAtEnd: Binding<Bool>
    /// 值变了就滚到末尾。
    var jump: Int
}

/// 行列表：`UICollectionView` 复用格子，高度由格子内容自动算。评论、动态、相关推荐、UP 主、聊天都用它；
/// 视频网格用 `VideoCollection`，番剧海报用 `BangumiCollection`。
///
/// - 行内容用 `UIHostingConfiguration` 放进格子，外层的环境（`openVideo`、`openUser`、会话、主题色）会一并传进去。
/// - 格子会被复用：行里要长期保留的状态（展开、已加载）放在模型里，不要放 `@State`；
///   行里有 `@State` 时，在 `row` 里加 `.id(…)`，避免带到别的行。
/// - 已经显示的行只有 `key` 变了才重新配置。
struct RowCollection<Item: Identifiable, Row: View>: UIViewRepresentable where Item.ID: Sendable {
    let items: [Item]
    /// 会影响这一行显示的外部状态。
    var key: (Item) -> AnyHashable = { _ in 0 }
    var axis: Axis = .vertical
    /// 横向列表每一项的宽度。
    var itemWidth: CGFloat = 60
    /// 给了就按最小列宽分多栏；nil 是单栏。
    var minColumnWidth: CGFloat?
    var margin: CGFloat = 0
    var rowSpacing: CGFloat = 0
    var maxWidth: CGFloat = .infinity
    var estimatedHeight: CGFloat = 90
    /// 顶部让位，做成滚动视图的内边距（下拉刷新的转圈会在它下面）。吸顶分页里不能用，用 `contentTop`。
    var topInset: CGFloat = 0
    /// 顶部用整块毛玻璃代替渐变，值是毛玻璃的下沿。
    var frostedBottom: CGFloat?
    /// 顶部留白，算在内容里。
    var contentTop: CGFloat = 0
    var bottomInset: CGFloat = 0
    /// 右侧让位：列表铺到屏幕右边缘（滚动条贴边），只有内容让开。页面自己排版、没有安全区时用（视频页、直播间）。
    var trailingInset: CGFloat = 0
    var header: AnyView?
    var footer: AnyView?
    var tail: RowCollectionTail?
    /// 停在这一项（居中）：第一次显示直接就位，之后换了项滚动过去。项还没加载到就等它出现。
    var focus: Item.ID?
    /// 快到末尾了，该加载下一页。
    var onNearEnd: () -> Void = {}
    var onRefresh: (() async -> Void)?
    @ViewBuilder let row: (Item) -> Row

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let coordinator = context.coordinator
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.scrollDirection = axis == .vertical ? .vertical : .horizontal
        // 左右安全区由外层 SwiftUI 布局处理，这里不再缩进；只有 iPad 右侧标签栏由 `padTrailingInset` 让开。
        configuration.contentInsetsReference = .none
        coordinator.parent = self
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak coordinator] index, env in
            coordinator?.layoutSection(index, env)
        }, configuration: configuration)
        let view = TopAnchoredCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = axis == .vertical
        view.alwaysBounceHorizontal = axis == .horizontal
        view.showsHorizontalScrollIndicator = false
        view.allowsSelection = false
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
        context.coordinator.update(self, environment: context.environment, view: view)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        enum Entry: Hashable, Sendable { case header, row(Item.ID), footer }

        var parent: RowCollection!
        private var environment = EnvironmentValues()
        private var dataSource: UICollectionViewDiffableDataSource<Int, Entry>!
        private var byID: [Item.ID: Item] = [:]
        private var keys: [Item.ID: AnyHashable] = [:]
        private var order: [Item.ID] = []
        private var look: AnyHashable?
        private var lastTop: CGFloat?
        private var isFollowing = true
        private var lastJump: Int?
        private var lastFocus: Item.ID?
        private var needsFocus = false
        private weak var collection: UICollectionView?

        func configure(_ view: UICollectionView) {
            collection = view
            let cell = UICollectionView.CellRegistration<UnshiftedHostingCell, Entry> { [weak self] cell, _, entry in
                self?.fill(cell, entry)
            }
            dataSource = .init(collectionView: view) { view, path, entry in
                view.dequeueConfiguredReusableCell(using: cell, for: path, item: entry)
            }
            (view as? TopAnchoredCollectionView)?.onWidthChange = { [weak self] in
                // 宽度变了（第一次排版、旋转）：重新居中。
                if self?.lastFocus != nil { self?.needsFocus = true; self?.focusIfNeeded(animated: false) }
                DispatchQueue.main.async { if self?.parent.tail != nil, self?.isFollowing == true { self?.scrollToEnd(animated: false) } }
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-debugScrollBench"), parent.axis == .vertical { ScrollBench.start(on: view) }
            #endif
        }

        private func fill(_ cell: UICollectionViewCell, _ entry: Entry) {
            let environment = environment, isVertical = parent.axis == .vertical
            func host<Content: View>(_ content: Content) {
                cell.contentConfiguration = UIHostingConfiguration {
                    content.frame(maxWidth: isVertical ? .infinity : nil).environment(\.self, environment)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 0)
            }
            switch entry {
            case .header:
                host(VStack(spacing: 0) { Color.clear.frame(height: parent.contentTop); parent.header })
            case .footer:
                host(VStack(spacing: 0) { parent.footer; Color.clear.frame(height: parent.bottomInset) })
            case .row(let id):
                if let item = byID[id] { host(parent.row(item)) }
            }
            cell.backgroundConfiguration = .clear()
        }

        func update(_ new: RowCollection, environment: EnvironmentValues, view: UICollectionView) {
            let trailingChanged = parent.trailingInset != new.trailingInset
            parent = new
            if trailingChanged { view.collectionViewLayout.invalidateLayout() }
            self.environment = environment
            var map: [Item.ID: Item] = [:], ids: [Item.ID] = [], newKeys: [Item.ID: AnyHashable] = [:]
            for item in new.items where map[item.id] == nil {
                map[item.id] = item
                newKeys[item.id] = new.key(item)
                ids.append(item.id)
            }
            // 深浅色、字号变了，已经显示的行要整体重配。
            let newLook = AnyHashable([AnyHashable(environment.colorScheme), AnyHashable(environment.dynamicTypeSize)])
            let lookChanged = look != nil && look != newLook
            look = newLook
            let stale = Set(ids.filter { id in keys[id].map { lookChanged || $0 != newKeys[id] } ?? false })
            byID = map; keys = newKeys; order = ids

            applyTopInset(new.topInset, view: view)
            if let bottom = new.frostedBottom { (view as? TopAnchoredCollectionView)?.setTopFrost(bottom: bottom) }

            var snapshot = NSDiffableDataSourceSnapshot<Int, Entry>()
            snapshot.appendSections([0, 1, 2])
            if new.header != nil || new.contentTop > 0 { snapshot.appendItems([.header], toSection: 0) }
            snapshot.appendItems(ids.map { .row($0) }, toSection: 1)
            if new.footer != nil || new.bottomInset > 0 { snapshot.appendItems([.footer], toSection: 2) }
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { entry in
                guard shown.contains(entry) else { return false }
                if case .row(let id) = entry { return stale.contains(id) }
                return true
            })
            // 往回翻着看时，顶部的旧消息被裁掉也不能让画面跳：记住第一条可见的行在哪。
            let anchor = new.tail != nil && !isFollowing ? topAnchor(view, keeping: map) : nil
            // 不带动画、当场量好行高：否则新内容先按估算高度摆上去（行会叠在一起），再弹着撑开。
            UIView.performWithoutAnimation {
                dataSource.apply(snapshot, animatingDifferences: false)
                view.layoutIfNeeded()
            }
            if lastFocus != new.focus {
                let isFirst = lastFocus == nil
                lastFocus = new.focus
                needsFocus = new.focus != nil
                focusIfNeeded(animated: !isFirst)
            } else { focusIfNeeded(animated: false) }
            guard let tail = new.tail else { return }
            if let lastJump, lastJump != tail.jump { follow(true); scrollToEnd(animated: true) }
            else if isFollowing, !view.isTracking { scrollToEnd(animated: false) }
            else if let anchor, let path = dataSource.indexPath(for: anchor.entry) {
                view.layoutIfNeeded()
                if let frame = view.layoutAttributesForItem(at: path)?.frame { view.contentOffset.y = frame.minY - anchor.offset }
            }
            lastJump = tail.jump
        }

        private func applyTopInset(_ top: CGFloat, view: UICollectionView) {
            guard top != lastTop else { return }
            let isFirst = lastTop == nil
            let wasAtTop = abs(view.contentOffset.y + view.contentInset.top) < 2
            let shift = view.contentInset.top - top
            lastTop = top
            view.contentInset.top = top
            view.verticalScrollIndicatorInsets.top = top
            if parent.frostedBottom == nil { (view as? TopAnchoredCollectionView)?.setTopFade(controlsBottom: top) }
            if isFirst { (view as? TopAnchoredCollectionView)?.anchorsToTopOnFirstLayout = parent.tail == nil && top > 0 }
            else { view.contentOffset.y = wasAtTop ? -top : view.contentOffset.y + shift }
        }

        // MARK: 停在指定项

        private func focusIfNeeded(animated: Bool) {
            guard needsFocus, let view = collection, view.bounds.width > 0, view.bounds.height > 0,
                  let id = lastFocus, let path = dataSource.indexPath(for: .row(id)) else { return }
            needsFocus = false
            let isVertical = parent.axis == .vertical
            func center(animated: Bool) {
                guard let frame = view.collectionViewLayout.layoutAttributesForItem(at: path)?.frame else { return }
                let size = view.collectionViewLayout.collectionViewContentSize, inset = view.contentInset
                var offset = view.contentOffset
                if isVertical {
                    offset.y = max(min(frame.midY - view.bounds.height / 2, size.height + inset.bottom - view.bounds.height), -inset.top)
                } else {
                    offset.x = max(min(frame.midX - view.bounds.width / 2, size.width + inset.right - view.bounds.width), -inset.left)
                }
                view.setContentOffset(offset, animated: animated)
            }
            center(animated: animated)
            // 纵向的行高先按估算排，滚过去量准以后再对一次。
            if isVertical, !animated { DispatchQueue.main.async { center(animated: false) } }
        }

        // MARK: 跟随末尾

        private func topAnchor(_ view: UICollectionView, keeping map: [Item.ID: Item]) -> (entry: Entry, offset: CGFloat)? {
            for path in view.indexPathsForVisibleItems.sorted() {
                guard let entry = dataSource.itemIdentifier(for: path), case .row(let id) = entry, map[id] != nil,
                      let frame = view.layoutAttributesForItem(at: path)?.frame else { continue }
                return (entry, frame.minY - view.contentOffset.y)
            }
            return nil
        }

        private func scrollToEnd(animated: Bool) {
            guard let view = collection, view.bounds.height > 0 else { return }
            let count = view.numberOfSections
            guard let section = (0..<count).last(where: { view.numberOfItems(inSection: $0) > 0 }) else { return }
            let path = IndexPath(item: view.numberOfItems(inSection: section) - 1, section: section)
            if animated { view.scrollToItem(at: path, at: .bottom, animated: true); return }
            // 新行先按估算高度排，滚过去量准以后内容会变高：再对一次。
            for _ in 0..<2 {
                view.layoutIfNeeded()
                view.contentOffset.y = max(view.contentSize.height - view.bounds.height, -view.contentInset.top)
            }
        }

        private func follow(_ value: Bool) {
            guard isFollowing != value else { return }
            isFollowing = value
            DispatchQueue.main.async { [weak self] in self?.parent.tail?.isAtEnd.wrappedValue = value }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard parent.tail != nil, scrollView.isTracking || scrollView.isDecelerating else { return }
            follow(scrollView.contentOffset.y + scrollView.bounds.height > scrollView.contentSize.height - 40)
        }

        // MARK: 翻页 / 刷新

        func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
            guard path.section == 1, path.item >= order.count - 3 else { return }
            DispatchQueue.main.async { [weak self] in self?.parent.onNearEnd() }
        }

        @objc func didPullToRefresh(_ control: UIRefreshControl) {
            guard let refresh = parent.onRefresh else { control.endRefreshing(); return }
            // 刷新放进独立 Task：列表内容变化不会取消它。
            Task { @MainActor in
                await refresh()
                control.endRefreshing()
            }
        }

        // MARK: 版面

        func layoutSection(_ index: Int, _ env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? {
            guard let parent else { return nil }
            if parent.axis == .horizontal {
                let width: NSCollectionLayoutDimension = index == 1 ? .absolute(parent.itemWidth) : .estimated(parent.itemWidth)
                let size = NSCollectionLayoutSize(widthDimension: width, heightDimension: .fractionalHeight(1))
                let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
                section.interGroupSpacing = parent.rowSpacing
                if index == 1 { section.contentInsets = .init(top: 0, leading: parent.margin, bottom: 0, trailing: parent.margin) }
                return section
            }
            let trailing = parent.trailingInset + ((collection as? TopAnchoredCollectionView)?.padTrailingInset ?? 0)
            let width = env.container.effectiveContentSize.width - trailing
            let side = max((width - parent.maxWidth) / 2, 0)
            let isRows = index == 1
            let margin = side + (isRows ? parent.margin : 0)
            let usable = max(width - margin * 2, 1)
            let columns = isRows ? parent.minColumnWidth.map { max(1, Int((usable + parent.rowSpacing) / ($0 + parent.rowSpacing))) } ?? 1 : 1
            let height = NSCollectionLayoutDimension.estimated(parent.estimatedHeight)
            let itemWidth = (usable - CGFloat(columns - 1) * parent.rowSpacing) / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemWidth), heightDimension: height))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .absolute(usable), heightDimension: height), repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(parent.rowSpacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = isRows ? parent.rowSpacing : 0
            section.contentInsets = .init(top: 0, leading: margin, bottom: 0, trailing: margin + trailing)
            return section
        }
    }
}
