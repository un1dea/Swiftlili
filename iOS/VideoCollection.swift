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

struct VideoCollection: UIViewRepresentable {
    let videos: [Video]
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 84 : 20
    var header: AnyView?
    var footer: VideoCollectionFooter = .none
    var onNearEnd: (Video) -> Void = { _ in }
    var onSelect: (Video) -> Void = { _ in }
    var onRetry: () -> Void = {}
    var onRefresh: (() async -> Void)?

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
        enum Item: Hashable { case header, video(String), footer }

        var parent: VideoCollection!
        private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
        private var byID: [String: Video] = [:]
        private var order: [String] = []
        private var lastInsets: (CGFloat, CGFloat) = (-1, -1)
        private weak var collection: UICollectionView?

        // 版面常量（与首页其它控件的页边距一致：14pt）。
        private let margin: CGFloat = 14
        private let spacing: CGFloat = 12
        private let rowSpacing: CGFloat = 22
        private let minColumnWidth: CGFloat = 170

        func configure(_ view: UICollectionView) {
            collection = view
            NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak view] _ in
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
            let footerCell = UICollectionView.CellRegistration<FooterCell, Int> { [weak self] cell, _, _ in
                guard let self else { return }
                cell.apply(self.parent.footer, retry: { [weak self] in self?.parent.onRetry() })
            }
            dataSource = UICollectionViewDiffableDataSource<Int, Item>(collectionView: view) { view, indexPath, item in
                switch item {
                case .header: return view.dequeueConfiguredReusableCell(using: headerCell, for: indexPath, item: 0)
                case .video(let id): return view.dequeueConfiguredReusableCell(using: videoCell, for: indexPath, item: id)
                case .footer: return view.dequeueConfiguredReusableCell(using: footerCell, for: indexPath, item: 0)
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
            byID = map

            let insets = (new.topInset, new.bottomInset)
            if insets != lastInsets {
                let first = lastInsets.0 < 0
                lastInsets = insets
                view.contentInset = UIEdgeInsets(top: insets.0, left: 0, bottom: insets.1, right: 0)
                view.verticalScrollIndicatorInsets = view.contentInset
                if first, let top = view as? TopAnchoredCollectionView { top.anchorsToTopOnFirstLayout = true }
            }

            var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
            snapshot.appendSections([0, 1, 2])
            if new.header != nil { snapshot.appendItems([.header], toSection: 0) }
            snapshot.appendItems(ids.map { .video($0) }, toSection: 1)
            if new.footer != .none { snapshot.appendItems([.footer], toSection: 2) }
            let idsChanged = ids != order
            order = ids
            // 内容变了才应用；只是页脚 / 头部状态变了也要刷新对应格子。
            snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 == .footer || $0 == .header })
            dataSource.apply(snapshot, animatingDifferences: false)
            _ = idsChanged
        }

        // MARK: 版面

        func layoutSection(_ index: Int, _ env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
            let width = env.container.effectiveContentSize.width
            switch index {
            case 1:
                let columns = max(2, Int((width - 2 * margin + spacing) / (minColumnWidth + spacing)))
                let itemW = (width - 2 * margin - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                let itemH = VideoCardCell.height(forWidth: itemW)
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemW), heightDimension: .absolute(itemH)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(itemH)),
                    repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(spacing)
                group.contentInsets = .init(top: 0, leading: margin, bottom: 0, trailing: margin)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = rowSpacing
                section.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
                return section
            case 0:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(40))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            default:
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(64))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [.init(layoutSize: size)])
                return NSCollectionLayoutSection(group: group)
            }
        }

        // MARK: 代理

        func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard case .video(let id)? = dataSource.itemIdentifier(for: indexPath), let video = byID[id] else { return }
            parent.onSelect(video)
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
    private let badge = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let badgeLabel = UILabel()
    private let liveBadge = InsetLabel()
    private let liveDot = UIView()
    private let titleLabel = UILabel()
    private let creatorLabel = UILabel()
    private let metaLabel = UILabel()
    private var imageURL: URL?
    private var loadTask: Task<Void, Never>?

    private static let titleLines = 2
    private static var titleFont: UIFont { UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium), maximumPointSize: 24) }
    private static var creatorFont: UIFont { UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .regular), maximumPointSize: 20) }
    private static var metaFont: UIFont { UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11, weight: .regular), maximumPointSize: 18) }
    private static let coverToTitle: CGFloat = 8
    private static let titleToCreator: CGFloat = 4
    private static let creatorToMeta: CGFloat = 1

    /// 固定高度：只由宽度和当前字号决定，滚动时不做任何测量。
    static func height(forWidth width: CGFloat) -> CGFloat {
        width * 9 / 16 + coverToTitle + ceil(titleFont.lineHeight) * CGFloat(titleLines)
            + titleToCreator + ceil(creatorFont.lineHeight) + creatorToMeta + ceil(metaFont.lineHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 12
        cover.layer.cornerCurve = .continuous
        cover.backgroundColor = .secondarySystemFill
        cover.layer.borderWidth = 0.5
        cover.layer.borderColor = UIColor.label.withAlphaComponent(0.08).cgColor

        badge.clipsToBounds = true
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .white
        badge.contentView.addSubview(badgeLabel)

        liveBadge.text = "直播"
        liveBadge.font = .systemFont(ofSize: 11, weight: .bold)
        liveBadge.textColor = .white
        liveBadge.textAlignment = .center
        liveBadge.textColor = .white
        liveBadge.backgroundColor = UIColor(named: "AccentColor") ?? .systemPink
        liveBadge.clipsToBounds = true

        titleLabel.numberOfLines = Self.titleLines
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        creatorLabel.textColor = .secondaryLabel
        metaLabel.textColor = .tertiaryLabel

        contentView.addSubview(cover)
        cover.addSubview(scrim)
        cover.addSubview(badge)
        cover.addSubview(liveBadge)
        liveDot.backgroundColor = .white
        liveDot.layer.cornerRadius = 2.5
        liveBadge.addSubview(liveDot)
        [titleLabel, creatorLabel, metaLabel].forEach { contentView.addSubview($0) }
        applyFonts()
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyFonts() {
        titleLabel.font = Self.titleFont
        creatorLabel.font = Self.creatorFont
        metaLabel.font = Self.metaFont
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        cover.frame = CGRect(x: 0, y: 0, width: w, height: w * 9 / 16)
        scrim.frame = CGRect(x: 0, y: cover.bounds.height * 0.55, width: w, height: cover.bounds.height * 0.45)
        var y = cover.frame.maxY + Self.coverToTitle
        let titleH = ceil(Self.titleFont.lineHeight) * CGFloat(Self.titleLines)
        // 顶对齐：单行标题不要在两行的高度里居中（UILabel 默认垂直居中）。
        let fit = min(titleH, ceil(titleLabel.sizeThatFits(CGSize(width: w - 4, height: titleH)).height))
        titleLabel.frame = CGRect(x: 2, y: y, width: w - 4, height: fit)
        y += fit + Self.titleToCreator      // 紧跟实际行数；格子总高度仍固定，空白留在底部
        creatorLabel.frame = CGRect(x: 2, y: y, width: w - 4, height: ceil(Self.creatorFont.lineHeight))
        y += ceil(Self.creatorFont.lineHeight) + Self.creatorToMeta
        metaLabel.frame = CGRect(x: 2, y: y, width: w - 4, height: ceil(Self.metaFont.lineHeight))

        badgeLabel.sizeToFit()
        let bw = badgeLabel.bounds.width + 14, bh: CGFloat = 20
        badge.frame = CGRect(x: w - bw - 8, y: cover.bounds.height - bh - 8, width: bw, height: bh)
        badge.layer.cornerRadius = bh / 2
        badgeLabel.frame = CGRect(x: 7, y: (bh - badgeLabel.bounds.height) / 2, width: badgeLabel.bounds.width, height: badgeLabel.bounds.height)
        liveBadge.frame = CGRect(x: 8, y: 8, width: 50, height: 20)
        liveBadge.layer.cornerRadius = 10
        liveDot.frame = CGRect(x: 9, y: 7.5, width: 5, height: 5)
    }

    func configure(_ video: Video) {
        applyFonts()
        titleLabel.text = video.title
        creatorLabel.text = video.creator
        metaLabel.text = [video.views, video.published].filter { !$0.isEmpty }.joined(separator: " · ")
        let isLive = video.liveRoomID != nil
        liveBadge.isHidden = !isLive
        badge.isHidden = isLive || video.duration.isEmpty
        badgeLabel.text = video.duration
        accessibilityLabel = [isLive ? "直播" : nil, video.title, video.creator].compactMap { $0 }.joined(separator: "，")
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
        return URL(string: s + "@480w_270h_1c.webp") ?? url
    }
}

/// 左侧留出圆点位置的标签。
private final class InsetLabel: UILabel {
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 0))) }
}

/// 封面底部的渐隐（托住时长徽标，避免浅色封面上徽标发虚）。
private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let layer = self.layer as! CAGradientLayer
        layer.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.28).cgColor]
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
