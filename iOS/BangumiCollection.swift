import SwiftUI
import UIKit
import SwiftliliKit

/// 番剧海报列表（索引 / 排行 / 搜索共用）：`UICollectionView`（格子复用 + 固定尺寸 + 海报按需降采样）。
///
/// 和 `VideoCollection` 同一套思路：之前用 SwiftUI 的 `LazyVGrid`，滚过的海报视图不会回收，
/// 索引一路翻页能翻到上千部，滚得越深越重。这里每个格子是复用的 UIKit 视图，布局是纯数学。
/// 筛选条 / 榜单切换由页面固定在列表上面；空 / 错误提示放在列表底部的页脚格子。
struct BangumiCollection: UIViewRepresentable {
    let cards: [BangumiCard]
    var showsRank = false
    var topInset: CGFloat = 0
    /// 顶部用整块毛玻璃代替渐变，值是毛玻璃的下沿。
    var frostedBottom: CGFloat?
    var bottomInset: CGFloat = SafeInsets.tabBarClearance(phone: 90, pad: 30)
    var footer: AnyView?
    /// 列表末尾 / 首次加载时显示的骨架海报数量。
    var skeletonCount = 0
    var onNearEnd: (() -> Void)?
    var onSelect: (BangumiCard) -> Void = { _ in }
    var onRefresh: (() async -> Void)?
    /// 长按海报的菜单。
    var menu: ((BangumiCard) -> UIMenu?)?
    /// 海报上面、跟着一起滚的一行（高度固定）。
    var header: AnyView?
    var headerHeight: CGFloat = 36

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

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        enum Item: Hashable { case header, poster(Int64), skeleton(Int), footer }

        var parent: BangumiCollection!
        private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
        private var byID: [Int64: BangumiCard] = [:]
        private var order: [Int64] = []
        private var indexByID: [Int64: Int] = [:]
        private var lastInsets: (CGFloat, CGFloat) = (-1, -1)
        private var lastShowsRank = false
        private weak var collection: UICollectionView?
        private var nearEndCount = -1

        private let margin: CGFloat = 16
        private let spacing: CGFloat = 12
        private let rowSpacing: CGFloat = 16
        private let minColumnWidth: CGFloat = 108

        func configure(_ view: UICollectionView) {
            collection = view
            NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak view] _ in
                MainActor.assumeIsolated { view?.collectionViewLayout.invalidateLayout(); view?.reloadData() }
            }
            let posterCell = UICollectionView.CellRegistration<BangumiPosterCell, Int64> { [weak self] cell, _, id in
                guard let self, let card = self.byID[id] else { return }
                cell.configure(card, showsRank: self.parent.showsRank)
            }
            let footerCell = UICollectionView.CellRegistration<UICollectionViewCell, Int> { [weak self] cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration { self?.parent.footer ?? AnyView(EmptyView()) }.margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }
            let headerCell = UICollectionView.CellRegistration<UICollectionViewCell, Int> { [weak self] cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration { self?.parent.header ?? AnyView(EmptyView()) }.margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }
            let skeletonCell = UICollectionView.CellRegistration<BangumiSkeletonCell, Int> { _, _, _ in }
            dataSource = UICollectionViewDiffableDataSource<Int, Item>(collectionView: view) { view, indexPath, item in
                switch item {
                case .header: return view.dequeueConfiguredReusableCell(using: headerCell, for: indexPath, item: 0)
                case .poster(let id): return view.dequeueConfiguredReusableCell(using: posterCell, for: indexPath, item: id)
                case .skeleton(let n): return view.dequeueConfiguredReusableCell(using: skeletonCell, for: indexPath, item: n)
                case .footer: return view.dequeueConfiguredReusableCell(using: footerCell, for: indexPath, item: 0)
                }
            }
        }

        func update(_ new: BangumiCollection, view: UICollectionView) {
            parent = new
            // 去重（同一页里出现重复条目时，diffable 数据源会直接崩）。
            var seen = Set<Int64>()
            var ids: [Int64] = []
            var map: [Int64: BangumiCard] = [:]
            for card in new.cards where seen.insert(card.seasonID).inserted { ids.append(card.seasonID); map[card.seasonID] = card }
            let changed = map.filter { id, card in byID[id].map { $0 != card } ?? false }.map(\.key)
            byID = map
            indexByID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })

            let insets = (new.topInset, new.bottomInset)
            if insets != lastInsets {
                let first = lastInsets.0 < 0
                let wasAtTop = !first && abs(view.contentOffset.y + view.contentInset.top) < 2
                let shift = view.contentInset.top - insets.0
                lastInsets = insets
                view.contentInset = UIEdgeInsets(top: insets.0, left: 0, bottom: insets.1, right: 0)
                view.verticalScrollIndicatorInsets = view.contentInset
                if !first, shift != 0 { view.contentOffset.y = wasAtTop ? -insets.0 : view.contentOffset.y + shift }
                if let top = view as? TopAnchoredCollectionView {
                    if first { top.anchorsToTopOnFirstLayout = true }
                    if new.frostedBottom == nil { top.setTopFade(controlsBottom: insets.0) }
                }
            }
            if let bottom = new.frostedBottom { (view as? TopAnchoredCollectionView)?.setTopFrost(bottom: bottom) }

            var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
            snapshot.appendSections([2, 0, 1])
            if new.header != nil { snapshot.appendItems([.header], toSection: 2) }
            snapshot.appendItems(ids.map { .poster($0) }, toSection: 0)
            if new.skeletonCount > 0 { snapshot.appendItems((0..<new.skeletonCount).map { .skeleton($0) }, toSection: 0) }
            if new.footer != nil { snapshot.appendItems([.footer], toSection: 1) }

            let replaced = !ids.starts(with: order)       // 换了数据（筛选 / 切榜单）：回到顶部
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            var stale = Set(changed.map { Item.poster($0) })
            if lastShowsRank != new.showsRank { stale.formUnion(ids.map { Item.poster($0) }) }
            lastShowsRank = new.showsRank
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 == .footer || ($0 == .header && shown.contains($0)) || (stale.contains($0) && shown.contains($0)) })
            order = ids
            dataSource.apply(snapshot, animatingDifferences: false)
            if replaced, !shown.isEmpty { view.setContentOffset(CGPoint(x: 0, y: -view.contentInset.top), animated: false) }
            nearEndCount = -1
        }

        // MARK: 版面

        /// 分页器自己的左右安全区（见 `VideoCollection`：分页里离屏页的安全区是 0，滑进来才生效，会整页重排）。
        private func pagerInsets() -> UIEdgeInsets? {
            var responder: UIResponder? = collection
            while let current = responder {
                if let pager = current as? PagerController { return pager.view.safeAreaInsets }
                responder = current.next
            }
            return nil
        }

        func layoutSection(_ index: Int, _ env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
            // 分区按标识认（页头那一区在最前面）。
            let index = dataSource.sectionIdentifier(for: index) ?? index
            let pager = pagerInsets()
            let own = collection?.safeAreaInsets ?? .zero
            let extraL = pager.map { $0.left - own.left } ?? 0
            let extraR = pager.map { $0.right - own.right } ?? 0
            let width = env.container.effectiveContentSize.width - extraL - extraR
            let section: NSCollectionLayoutSection
            switch index {
            case 2:
                let height = dataSource.snapshot().numberOfItems(inSection: 2) == 0 ? 0 : parent.headerHeight
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(height, 0.1)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                group.contentInsets = .init(top: 0, leading: extraL, bottom: 0, trailing: extraR)
                section = NSCollectionLayoutSection(group: group)
            case 0:
                let columns: Int = UIDevice.current.userInterfaceIdiom == .pad
                    ? (width >= 960 ? 6 : (width >= 640 ? 5 : 3))
                    : max(3, Int((width - 2 * margin + spacing) / (minColumnWidth + spacing)))
                let itemW = (width - 2 * margin - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                let itemH = BangumiPosterCell.height(forWidth: itemW)
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemW), heightDimension: .absolute(itemH)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(itemH)),
                    repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(spacing)
                group.contentInsets = .init(top: 0, leading: margin + extraL, bottom: 0, trailing: margin + extraR)
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = rowSpacing
                section.contentInsets = .init(top: 12, leading: 0, bottom: 8, trailing: 0)
            default:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                group.contentInsets = .init(top: 0, leading: extraL, bottom: 0, trailing: extraR)
                section = NSCollectionLayoutSection(group: group)
            }
            return section
        }

        // MARK: 代理

        func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
            guard case .poster(let id) = dataSource.itemIdentifier(for: indexPath), let card = byID[id],
                  let menu = parent.menu?(card) else { return nil }
            return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { _ in menu }
        }

        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            if case .poster = dataSource.itemIdentifier(for: indexPath) { return true }
            return false
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            guard case .poster(let id) = dataSource.itemIdentifier(for: indexPath), let card = byID[id] else { return }
            parent.onSelect(card)
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            guard let onNearEnd = parent.onNearEnd, case .poster(let id) = dataSource.itemIdentifier(for: indexPath),
                  let i = indexByID[id], i >= order.count - 6, nearEndCount != order.count else { return }
            nearEndCount = order.count
            onNearEnd()
        }

        @objc func didPullToRefresh(_ control: UIRefreshControl) {
            guard let refresh = parent.onRefresh else { control.endRefreshing(); return }
            Task { @MainActor in
                await refresh()
                control.endRefreshing()
            }
        }
    }
}

// MARK: - 海报格子

/// 竖版海报（2:3）+ 标题 + 副标题；评分在右下，名次在左下，会员 / 独家角标在左上。
final class BangumiPosterCell: UICollectionViewCell {
    private let cover = CoverView(radius: BangumiPosterCell.radius)
    private var badge = ""
    private let badgeLabel = UILabel()
    private let rankLabel = UILabel()
    private let scoreLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var imageURL: URL?
    private var loadTask: Task<Void, Never>?

    static let radius: CGFloat = 10
    private static var titleFont: UIFont { UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold), maximumPointSize: 20) }
    private static var subtitleFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12), maximumPointSize: 18) }
    private static let coverToTitle: CGFloat = 6
    private static let titleToSubtitle: CGFloat = 3

    /// 骨架屏用：标题、副标题的中线、行高和灰条占宽。
    static var textLines: [(midY: CGFloat, height: CGFloat, width: CGFloat)] {
        let title = ceil(titleFont.lineHeight), subtitle = ceil(subtitleFont.lineHeight)
        return [(coverToTitle + title / 2, title, 0.9), (coverToTitle + title + titleToSubtitle + subtitle / 2, subtitle, 0.5)]
    }

    static func height(forWidth width: CGFloat) -> CGFloat {
        ceil(width * 1.5) + coverToTitle + ceil(titleFont.lineHeight) + titleToSubtitle + ceil(subtitleFont.lineHeight)
    }

    private static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        badgeLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.textAlignment = .center
        badgeLabel.layer.cornerRadius = CoverPalette.tagRadius
        badgeLabel.layer.cornerCurve = .continuous
        badgeLabel.clipsToBounds = true
        rankLabel.font = Self.rounded(24, .heavy)
        scoreLabel.font = Self.rounded(12, .bold)
        scoreLabel.textAlignment = .right
        for label in [rankLabel, scoreLabel] { label.textColor = .white }
        cover.scrimHeight = CoverPalette.scrimHeight
        titleLabel.textColor = .label
        subtitleLabel.textColor = .secondaryLabel

        contentView.addSubview(cover)
        [badgeLabel, rankLabel, scoreLabel].forEach { cover.addSubview($0) }
        [titleLabel, subtitleLabel].forEach { contentView.addSubview($0) }
        applyFonts()
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyFonts() {
        titleLabel.font = Self.titleFont
        subtitleLabel.font = Self.subtitleFont
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let coverH = ceil(w * 1.5)
        cover.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        let bw = ceil(badgeLabel.intrinsicContentSize.width) + 12
        badgeLabel.frame = CGRect(x: 6, y: 6, width: bw, height: 18)
        rankLabel.frame = CGRect(x: 7, y: coverH - 31, width: w * 0.5, height: 29)
        scoreLabel.frame = CGRect(x: w - 6 - 60, y: coverH - 22, width: 60, height: 16)
        var y = cover.frame.maxY + Self.coverToTitle
        titleLabel.frame = CGRect(x: 0, y: y, width: w, height: ceil(Self.titleFont.lineHeight))
        y = titleLabel.frame.maxY + Self.titleToSubtitle
        subtitleLabel.frame = CGRect(x: 0, y: y, width: w, height: ceil(Self.subtitleFont.lineHeight))
    }

    func configure(_ card: BangumiCard, showsRank: Bool) {
        applyFonts()
        titleLabel.text = card.title
        subtitleLabel.text = showsRank && !card.follow.isEmpty ? card.follow : (card.subtitle.isEmpty ? card.follow : card.subtitle)
        let score = card.score.replacingOccurrences(of: "分", with: "")
        let rank = showsRank ? card.rank : nil
        scoreLabel.text = score
        scoreLabel.isHidden = score.isEmpty
        rankLabel.text = rank.map(String.init)
        rankLabel.isHidden = rank == nil
        cover.showsScrim = !score.isEmpty || rank != nil
        badge = card.badge
        badgeLabel.text = card.badge
        badgeLabel.isHidden = card.badge.isEmpty
        accessibilityLabel = [card.badge, rank.map { "第\($0)名" }, card.title, score.isEmpty ? nil : "评分\(score)", subtitleLabel.text]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        setNeedsLayout()

        let url = Self.thumbnailURL(card.cover)
        imageURL = url
        loadTask?.cancel()
        cover.layer.removeAllAnimations()
        if let hit = ImageCache.shared.cachedImage(for: url) {
            setCover(hit)
            cover.alpha = 1
            return
        }
        setCover(nil)
        guard let url else { return }
        loadTask = Task { [weak self] in
            let image = await ImageCache.shared.load(url)
            guard !Task.isCancelled, let self, self.imageURL == url else { return }
            self.setCover(image)
            self.cover.alpha = 0
            UIView.animate(withDuration: 0.22) { self.cover.alpha = 1 }
        }
    }

    private func setCover(_ image: UIImage?) {
        cover.image = image
        badgeLabel.backgroundColor = CoverStyle.tag(for: badge, image)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        imageURL = nil
        cover.image = nil
        cover.alpha = 1
        transform = .identity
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

    /// B 站图床支持按尺寸裁剪缩小：列表里只要 ~2× 的小图。
    private static func thumbnailURL(_ url: URL?) -> URL? {
        guard let url, let host = url.host, host.hasSuffix("hdslb.com") else { return url }
        let s = url.absoluteString
        guard !s.contains("@") else { return url }
        return URL(string: s + "@360w_540h_1c.webp") ?? url
    }
}

/// 骨架海报：灰块 + 两条文字占位，整体轻轻呼吸（只是一个 opacity 动画，滚动时不费事）。
/// 海报骨架：版面与 `BangumiPosterCell` 一致。
final class BangumiSkeletonCell: UICollectionViewCell {
    private let cover = ShimmerView()
    private let bars = [ShimmerView(), ShimmerView()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.layer.cornerRadius = BangumiPosterCell.radius
        cover.layer.cornerCurve = .continuous
        contentView.addSubview(cover)
        for bar in bars { bar.layer.cornerRadius = 3; contentView.addSubview(bar) }
        isAccessibilityElement = true
        accessibilityLabel = "正在加载"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, coverH = ceil(w * 1.5)
        cover.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        for (bar, line) in zip(bars, BangumiPosterCell.textLines) {
            let height = (line.height * 0.72).rounded()
            bar.frame = CGRect(x: 0, y: coverH + line.midY - height / 2, width: w * line.width, height: height)
        }
    }
}
