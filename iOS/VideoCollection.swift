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

/// 列表滚动意图：向下滚动 → 收起顶部控件；快速向上滚（或回到顶部）→ 展开。
enum VideoCollectionScrollIntent { case collapse, expand }

/// 列表所在的上下文：决定长按菜单里是「添加」还是「移出」。
enum VideoCollectionContext: Equatable {
    case normal
    case watchLater
    case favorites(folderID: Int64)
}

struct VideoCollection: UIViewRepresentable {
    let videos: [Video]
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 84 : 20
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
    /// 只在意图**变化**时回调一次。
    var onScrollIntent: ((VideoCollectionScrollIntent) -> Void)?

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
        enum Item: Hashable { case header, video(String), footer, skeleton(Int) }

        var parent: VideoCollection!
        private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
        private var byID: [String: Video] = [:]
        private var order: [String] = []
        private var lastInsets: (CGFloat, CGFloat) = (-1, -1)
        private weak var collection: UICollectionView?

        // 版面常量（与首页其它控件的页边距一致：14pt）。
        private let margin: CGFloat = 14
        private let spacing: CGFloat = 12
        private let rowSpacing: CGFloat = 20
        private let minColumnWidth: CGFloat = 170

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
                if let video = self?.byID[id] { cell.configure(video) }
            }
            let headerCell = UICollectionView.CellRegistration<UICollectionViewCell, Int> { [weak self] cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration { self?.parent.header ?? AnyView(EmptyView()) }
                    .margins(.all, 0)
                cell.backgroundConfiguration = .clear()
            }
            let skeletonCell = UICollectionView.CellRegistration<SkeletonCardCell, Int> { _, _, _ in }
            let footerCell = UICollectionView.CellRegistration<FooterCell, Int> { [weak self] cell, _, _ in
                guard let self else { return }
                cell.apply(self.parent.footer, retry: { [weak self] in self?.parent.onRetry() })
            }
            dataSource = UICollectionViewDiffableDataSource<Int, Item>(collectionView: view) { view, indexPath, item in
                switch item {
                case .header: return view.dequeueConfiguredReusableCell(using: headerCell, for: indexPath, item: 0)
                case .video(let id): return view.dequeueConfiguredReusableCell(using: videoCell, for: indexPath, item: id)
                case .footer: return view.dequeueConfiguredReusableCell(using: footerCell, for: indexPath, item: 0)
                case .skeleton(let n): return view.dequeueConfiguredReusableCell(using: skeletonCell, for: indexPath, item: n)
                }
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
                if first, let top = view as? TopAnchoredCollectionView { top.anchorsToTopOnFirstLayout = true }
            }

            var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
            snapshot.appendSections([0, 1, 2])
            if new.header != nil { snapshot.appendItems([.header], toSection: 0) }
            // 首次加载（还没有任何条目）：用骨架卡片代替页脚转圈。
            var showsSkeleton = ids.isEmpty && new.footer == .loading
            #if DEBUG
            // 调试：`-debugSkeletonCards` 一直显示骨架卡片（看封面比例设置是否生效）。
            let forceSkeleton = ProcessInfo.processInfo.arguments.contains("-debugSkeletonCards")
            if forceSkeleton { showsSkeleton = true }
            #else
            let forceSkeleton = false
            #endif
            if showsSkeleton { snapshot.appendItems((0..<8).map { .skeleton($0) }, toSection: 1) }
            if !forceSkeleton { snapshot.appendItems(ids.map { .video($0) }, toSection: 1) }
            // 翻页加载：在末尾追加一排骨架卡片，代替页脚转圈（加载完被真实卡片顶替）。
            let showsMoreSkeleton = !ids.isEmpty && new.footer == .loading
            if showsMoreSkeleton { snapshot.appendItems((100..<104).map { .skeleton($0) }, toSection: 1) }
            if new.footer != .none, !showsSkeleton, !showsMoreSkeleton { snapshot.appendItems([.footer], toSection: 2) }
            let idsChanged = ids != order
            order = ids
            // 内容变了才应用；只是页脚 / 头部状态变了也要刷新对应格子。
            // 同一个视频的内容变了（历史进度）也要重新配置，否则静默刷新后封面进度条不动。
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            let stale = Set(changed.map { Item.video($0) })
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 == .footer || $0 == .header || (stale.contains($0) && shown.contains($0)) })
            dataSource.apply(snapshot, animatingDifferences: false)
            _ = idsChanged
        }

        // MARK: 版面

        /// 分页器自己的左右安全区（iPad 并排侧栏时左边是侧栏宽度）。
        ///
        /// 分页的每一页是并排放着的：第 0 页在屏幕里，系统给它算出侧栏的安全区；第 1、2 页在屏幕外，系统算出来是 0。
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

        func layoutSection(_ index: Int, _ env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
            // 系统会按这一页自己的安全区（own）缩进每个 section；分页里再补上「分页器的安全区 − 自己的」，
            // 合计恒等于分页器的安全区，页与页之间不再有差别。
            let pager = pagerInsets()
            let own = collection?.safeAreaInsets ?? .zero
            let extraL = pager.map { $0.left - own.left } ?? 0
            let extraR = pager.map { $0.right - own.right } ?? 0
            let width = env.container.effectiveContentSize.width - extraL - extraR
            let section: NSCollectionLayoutSection
            switch index {
            case 1:
                // iPad 封面放大：按宽度定列数——横屏（不管侧栏开没开）4 列，竖屏 3 列；iPhone 按最小列宽自适应。
                let columns: Int = UIDevice.current.userInterfaceIdiom == .pad
                    ? (width >= 960 ? 4 : (width >= 640 ? 3 : 2))
                    : max(2, Int((width - 2 * margin + spacing) / (minColumnWidth + spacing)))
                let itemW = (width - 2 * margin - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                let itemH = VideoCardCell.height(forWidth: itemW)
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemW), heightDimension: .absolute(itemH)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(itemH)),
                    repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(spacing)
                group.contentInsets = .init(top: 0, leading: margin + extraL, bottom: 0, trailing: margin + extraR)
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = rowSpacing
                // 顶部控件到第一行封面的距离 = 行与行之间的距离（rowSpacing），所有页面一致。
                section.contentInsets = .init(top: rowSpacing, leading: 0, bottom: 8, trailing: 0)
            case 0:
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

        // MARK: 滚动意图

        private var lastOffset: CGFloat?
        private var lastTime: CFTimeInterval = 0
        private var upSpeed: CGFloat = 0
        /// 连续向下滚动累计的距离（遇到向上的位移就清零）：手指抖动 / 惯性末端的 1～2pt 反向抖动不算"下滑"。
        private var downRun: CGFloat = 0
        /// 向上滚动超过这个速度（pt/s，平滑后）才算"快速上滑"。普通拖动大约 400–900，快甩 > 2000。
        private let fastUpSpeed: CGFloat = 1500
        private let collapseDistance: CGFloat = 28

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let report = parent?.onScrollIntent else { return }
            let y = scrollView.contentOffset.y + scrollView.contentInset.top      // 0 = 列表顶部
            let now = CACurrentMediaTime()
            defer { lastOffset = y; lastTime = now }
            guard let last = lastOffset else { return }
            // 每次都上报当前意图（不在这里去重）：搜索框也会被"点圆钮"等操作改变状态，
            // 由接收方按自己的当前状态决定要不要动，这样两边不会失去同步。
            if y <= 8 { upSpeed = 0; downRun = 0; return report(.expand) }          // 回到顶部（含下拉回弹）
            // 只响应用户手势带来的滚动；内容刷新 / 程序化跳转不算。
            guard scrollView.isTracking || scrollView.isDecelerating else { return }
            let dy = y - last, dt = now - lastTime
            if dy > 0 {
                upSpeed = 0
                downRun += dy
                if downRun > collapseDistance, y > 60 { report(.collapse) }
                return
            }
            guard dy < 0 else { return }
            downRun = 0
            guard dt > 0.002 else { return }
            let inst = CGFloat(-dy / dt)
            upSpeed = upSpeed * 0.5 + inst * 0.5
            if upSpeed > fastUpSpeed { report(.expand) }
        }

        // MARK: 代理

        func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard case .video(let id)? = dataSource.itemIdentifier(for: indexPath), let video = byID[id] else { return }
            parent.onSelect(video)
        }

        // MARK: 长按菜单（与 macOS 右键菜单一致）

        func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
            guard case .video(let id)? = dataSource.itemIdentifier(for: indexPath), let video = byID[id] else { return nil }
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                var actions: [UIMenuElement] = [
                    UIAction(title: "打开", image: UIImage(systemName: "play.rectangle")) { _ in self.parent.onSelect(video) }
                ]
                if video.isLive { return UIMenu(children: actions) }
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
                if case let .favorites(folderID) = self.parent.context {
                    actions.append(UIAction(title: "取消收藏", image: UIImage(systemName: "star.slash")) { _ in
                        self.run(removing: video) { try await VideoActions.removeFromFavorites(bvid: video.bvid, folderID: folderID) }
                    })
                } else {
                    actions.append(UIAction(title: "收藏", image: UIImage(systemName: "star")) { _ in
                        self.run { try await VideoActions.addToFavorites(bvid: video.bvid) }
                    })
                }
                let copy = UIAction(title: "复制视频链接", image: UIImage(systemName: "link")) { _ in
                    Toast.show(VideoActions.copyLink(bvid: video.bvid))
                }
                return UIMenu(children: actions + [UIMenu(options: .displayInline, children: [copy])])
            }
        }

        /// 长按时被「托起」的预览：只托起封面（和封面同一圆角，透明底），文字留在原处。
        /// 之前托起的是整张卡片（封面 + 文字），文字区会带着一块灰底，圆角也和封面对不上。
        func collectionView(_ view: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            guard let id = configuration.identifier as? String, let indexPath = dataSource.indexPath(for: .video(id)),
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
            guard indexPath.section == 1, case .video(let id)? = dataSource.itemIdentifier(for: indexPath),
                  let position = order.firstIndex(of: id), position >= order.count - 6,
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
    override func layoutSubviews() {
        super.layoutSubviews()
        guard anchorsToTopOnFirstLayout, bounds.height > 0 else { return }
        anchorsToTopOnFirstLayout = false
        contentOffset = CGPoint(x: 0, y: -contentInset.top)
    }
}

// MARK: - 视频卡片格子

/// 视频卡片（Apple 风格：内容为主、文字安静）。
/// - 封面：16:9，12pt 连续圆角，极细内描边（白底上封面边缘不发虚），底部轻微渐隐托住时长徽标。
/// - 时长：毛玻璃小胶囊；直播：左上角粉色「直播」标识（带圆点），右下不再放时长。
/// - 文字：标题（Subheadline / Medium，两行）→ UP 主（Caption / 次要色）→ 播放与时间（Caption2 / 三级色）。
///   列表里不放弹幕数、评论数（进详情页才看）。字体走 `UIFontMetrics`，跟随系统字号。
/// - 按下：弹性缩放到 0.97，松开回弹。
final class VideoCardCell: UICollectionViewCell {
    private let cover = UIImageView()
    private let scrim = GradientView()
    private let statsLabel = UILabel()
    private let durationLabel = UILabel()
    private let liveBadge = InsetLabel()
    private let liveDot = UIView()
    private var liveIsOffline = false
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

    /// 固定高度：只由宽度和当前字号决定，滚动时不做任何测量。
    static func height(forWidth width: CGFloat) -> CGFloat {
        width * MobileCoverAspect.current.heightRatio + coverToTitle + ceil(titleFont.lineHeight) * CGFloat(titleLines)
            + titleToByline + ceil(bylineFont.lineHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = Self.coverRadius
        cover.layer.cornerCurve = .continuous
        cover.backgroundColor = .secondarySystemFill
        cover.layer.borderWidth = 0.5
        cover.layer.borderColor = UIColor.label.withAlphaComponent(0.08).cgColor

        statsLabel.textColor = .white
        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        durationLabel.textAlignment = .right
        for label in [statsLabel, durationLabel] {
            // 浅色封面上的白字：给一点点阴影托住，配合底部渐变保证对比度。
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.35
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        }

        liveBadge.text = "直播"
        liveBadge.font = .systemFont(ofSize: 11, weight: .bold)
        liveBadge.textColor = .white
        liveBadge.textAlignment = .center
        liveBadge.backgroundColor = UIColor(named: "AccentColor") ?? .systemPink
        liveBadge.clipsToBounds = true

        titleLabel.numberOfLines = Self.titleLines
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        bylineLabel.textColor = .secondaryLabel
        bylineLabel.lineBreakMode = .byTruncatingTail

        contentView.addSubview(cover)
        cover.addSubview(scrim)
        cover.addSubview(statsLabel)
        cover.addSubview(durationLabel)
        cover.addSubview(liveBadge)
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.35)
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
        scrim.frame = CGRect(x: 0, y: coverH * 0.5, width: w, height: coverH * 0.5)
        var y = cover.frame.maxY + Self.coverToTitle
        let titleH = ceil(Self.titleFont.lineHeight) * CGFloat(Self.titleLines)
        // 顶对齐：单行标题不要在两行的高度里居中（UILabel 默认垂直居中）。
        let fit = min(titleH, ceil(titleLabel.sizeThatFits(CGSize(width: w - 2, height: titleH)).height))
        titleLabel.frame = CGRect(x: 1, y: y, width: w - 2, height: fit)
        y += fit + Self.titleToByline      // 紧跟实际行数；格子总高度仍固定，空白留在底部
        bylineLabel.frame = CGRect(x: 1, y: y, width: w - 2, height: ceil(Self.bylineFont.lineHeight))

        // 封面底部一行：左 = 播放 / 弹幕，右 = 时长（时长优先保证完整显示）。
        let inset: CGFloat = 9
        let rowH: CGFloat = 16, rowY = coverH - rowH - 8
        durationLabel.sizeToFit()
        let dw = durationLabel.isHidden ? 0 : ceil(durationLabel.bounds.width)
        durationLabel.frame = CGRect(x: w - inset - dw, y: rowY, width: dw, height: rowH)
        let sx = inset
        statsLabel.frame = CGRect(x: sx, y: rowY, width: max(0, w - inset * 2 - dw - 6), height: rowH)
        liveBadge.frame = CGRect(x: 8, y: 8, width: liveIsOffline ? 52 : 50, height: 20)
        liveBadge.layer.cornerRadius = 10
        progressTrack.frame = CGRect(x: 0, y: coverH - 3, width: w, height: 3)
        progressFill.frame = CGRect(x: 0, y: 0, width: watchedFraction > 0 ? min(w, max(3, w * watchedFraction)) : 0, height: 3)
        liveDot.frame = CGRect(x: 9, y: 7.5, width: 5, height: 5)
    }

    func configure(_ video: Video) {
        applyFonts()
        titleLabel.text = video.title
        let isLive = video.liveRoomID != nil

        // UP 主（略重）· 发布时间（常规）：同一行、同一灰度，靠字重分主次。
        let byline = NSMutableAttributedString(string: video.creator,
            attributes: [.font: UIFont.systemFont(ofSize: Self.bylineFont.pointSize, weight: .medium)])
        if !video.published.isEmpty {
            byline.append(NSAttributedString(string: " · \(video.published)", attributes: [.font: Self.bylineFont]))
        }
        bylineLabel.attributedText = byline

        liveBadge.isHidden = !isLive
        watchedFraction = CGFloat(video.watchedFraction ?? 0)
        progressTrack.isHidden = video.watchedFraction == nil
        // 未开播：灰色标记（"未开播"），圆点与封面一起淡下去，和"直播中"的粉色区分开。
        let offline = isLive && video.liveOffline
        liveBadge.text = offline ? "未开播" : "直播"
        liveBadge.backgroundColor = offline ? UIColor.systemGray : (UIColor(named: "AccentColor") ?? .systemPink)
        liveDot.isHidden = offline
        liveIsOffline = offline
        liveBadge.leftInset = offline ? 0 : 10
        durationLabel.isHidden = isLive || video.duration.isEmpty
        durationLabel.text = video.duration
        statsLabel.attributedText = Self.statsText(video, isLive: isLive)
        accessibilityLabel = [isLive ? "直播" : nil, video.title, video.creator, video.views, video.danmaku]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
        accessibilityTraits = .button
        setNeedsLayout()

        let url = Self.thumbnailURL(video.thumbnailURL)
        imageURL = url
        loadTask?.cancel()
        cover.layer.removeAllAnimations()
        if let hit = ImageCache.shared.cachedImage(for: url) {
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
        item("play.fill", video.views, unit: "播放")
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

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            cover.layer.borderColor = UIColor.label.withAlphaComponent(0.08).cgColor
        }
    }

    /// B 站图床支持按尺寸裁剪缩小（`@宽w_高h_1c.webp`）：列表里只要 ~2× 的小图，不要几百 KB 的原图。
    static func thumbnailURL(_ url: URL?) -> URL? {
        guard let url, let host = url.host, host.hasSuffix("hdslb.com") else { return url }
        let s = url.absoluteString
        guard !s.contains("@") else { return url }
        return URL(string: s + MobileCoverAspect.current.thumbnailSuffix) ?? url
    }
}

/// 左侧留出圆点位置的标签。
private final class InsetLabel: UILabel {
    var leftInset: CGFloat = 10
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: UIEdgeInsets(top: 0, left: leftInset, bottom: 0, right: 0))) }
}

/// 封面底部的渐隐（托住白色的播放 / 弹幕 / 时长文字，避免浅色封面上发虚）。
private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let layer = self.layer as! CAGradientLayer
        layer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.18).cgColor, UIColor.black.withAlphaComponent(0.62).cgColor]
        layer.locations = [0, 0.45, 1]
    }
    required init?(coder: NSCoder) { fatalError() }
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
