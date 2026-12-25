import AppKit
import SwiftUI
import SwiftliliKit

/// 分集卡：16:9 剧照向下渐隐进取自剧照的深色底，上面压话数和标题。纯图层，复用。
final class BangumiEpisodeCardView: NSView {
    static let width: CGFloat = 264
    private static let imageHeight = (width * 9 / 16).rounded()
    static let height = imageHeight + 84

    /// 整张卡的底色（剧照主色压暗），剧照铺在上半部分，边缘描线在最上面。都自带圆角，不用裁切和遮罩。
    private let base = CALayer()
    private let edge = CALayer()
    /// 阴影单独一层：macOS 14 以前 AppKit 可能覆盖视图自身图层的阴影属性。
    private let hoverShadow = CALayer()
    private var isHovered = false
    private let picture = CALayer()
    private let fade = CAGradientLayer()
    private let badge = CoverTagLayer()
    private let badgeText = NSTextField(labelWithString: "")
    /// 悬停才出现的播放钮：白底黑字，和页头的「播放」按钮一致。第一次悬停时才创建。
    private lazy var play: NSView = {
        let button = NSView(frame: playFrame)
        button.wantsLayer = true
        button.layer?.cornerRadius = 22
        button.layer?.backgroundColor = NSColor.white.cgColor
        let icon = NSImageView(frame: NSRect(x: 1, y: 0, width: 44, height: 44))
        icon.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .bold))
        icon.contentTintColor = .black
        button.addSubview(icon)
        addSubview(button)
        hasPlay = true
        return button
    }()
    private var hasPlay = false
    private var playFrame: NSRect {
        NSRect(x: (bounds.width - 44) / 2, y: (Self.imageHeight - 44) / 2, width: 44, height: 44)
    }
    private let ordinal = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    private let duration = NSTextField(labelWithString: "")
    private var isMember = false
    private var task: Task<Void, Never>?
    private var imageURL: URL?
    private var luma: ImageLuma? { didSet { applyTint() } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        hoverShadow.shadowColor = NSColor.black.cgColor
        hoverShadow.shadowOpacity = 0
        hoverShadow.shadowRadius = 10
        hoverShadow.shadowOffset = CGSize(width: 0, height: 6)
        for l in [base, picture, edge] { l.cornerRadius = 12; l.cornerCurve = .continuous }
        picture.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        // 翻转视图里图层的 y 向下：越往下越接近底色，到剧照下缘完全融进去。
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        [hoverShadow, base, picture, fade, edge].forEach { $0.actions = ["colors": NSNull()].merging(noImplicitActions) { a, _ in a }; layer?.addSublayer($0) }

        badgeText.font = .systemFont(ofSize: 10.5, weight: .semibold)
        badgeText.textColor = .white
        ordinal.font = .systemFont(ofSize: 11, weight: .semibold)
        ordinal.textColor = NSColor.white.withAlphaComponent(0.7)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        title.maximumNumberOfLines = 2
        title.isSelectable = false
        title.cell?.truncatesLastVisibleLine = true
        duration.font = .systemFont(ofSize: 11, weight: .medium)
        duration.textColor = NSColor.white.withAlphaComponent(0.75)
        [ordinal, title, duration].forEach(addSubview)
        layer?.addSublayer(badge)
        addSubview(badgeText)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ episode: BangumiEpisode) {
        ordinal.stringValue = Int(episode.number) != nil ? "第 \(episode.number) 话" : (episode.number.isEmpty ? episode.showTitle : episode.number)
        title.stringValue = episode.longTitle.isEmpty ? episode.showTitle : episode.longTitle
        duration.stringValue = episode.durationSeconds > 0 ? "▶ \(max(episode.durationSeconds / 60, 1)) 分钟" : ""
        badgeText.stringValue = episode.badge
        isMember = episode.badge.contains("会员")
        badge.isHidden = episode.badge.isEmpty
        badgeText.isHidden = episode.badge.isEmpty
        toolTip = episode.showTitle
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(ordinal.stringValue + "，" + title.stringValue)
        setHovered(false, animated: false)
        load(episode.cover)
        applyTint()
        needsLayout = true
    }

    private func load(_ url: URL?) {
        guard url != imageURL else { return }
        task?.cancel()
        imageURL = url
        let cached = url.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 560) }
        picture.contents = cached
        luma = cached?.luma
        guard let url, cached == nil else { return }
        task = Task { @MainActor [weak self] in
            let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 560)
            guard !Task.isCancelled, let self, self.imageURL == url else { return }
            self.picture.contents = image
            self.luma = image?.luma
        }
    }

    private func applyTint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let color = CoverStyle.tag(luma)
        base.backgroundColor = color.cgColor
        fade.colors = [0, 0.5, 1].map { color.withAlphaComponent($0).cgColor }
        badge.backgroundColor = (isMember ? CoverStyle.accentTag : color).cgColor
        CATransaction.commit()
    }

    /// 和海报卡一致：整张以中心为准放大并浮起，中间出现播放钮。
    func setHovered(_ hovered: Bool, animated: Bool = true) {
        if hovered || hasPlay { play.isHidden = !hovered }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            edge.borderWidth = hovered ? 1.5 : 0.5
            edge.borderColor = (hovered ? NSColor.labelColor.withAlphaComponent(0.3) : CoverStyle.edge).cgColor
        }
        guard hovered != isHovered, let layer else { return }
        isHovered = hovered
        let settings = SettingsStore.shared
        let lifts = hovered && !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
        let scale: CGFloat = lifts ? 1.04 : 1
        let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width, y: layer.anchorPoint.y * layer.bounds.height)
        var transform = CATransform3DMakeTranslation((layer.bounds.midX - anchor.x) * (1 - scale), (layer.bounds.midY - anchor.y) * (1 - scale), 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        let shadow: Float = lifts ? 0.32 : 0
        layer.zPosition = lifts ? 10 : 0
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = layer.presentation()?.transform ?? layer.transform
            move.toValue = transform
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = hoverShadow.presentation()?.shadowOpacity ?? hoverShadow.shadowOpacity
            fade.toValue = shadow
            for animation in [move, fade] {
                animation.duration = 0.22
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            }
            layer.add(move, forKey: "transform")
            hoverShadow.add(fade, forKey: "shadow")
        }
        layer.transform = transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverShadow.shadowOpacity = shadow
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let h = Self.imageHeight, w = bounds.width
        base.frame = bounds; edge.frame = bounds
        hoverShadow.frame = bounds
        hoverShadow.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        picture.frame = CGRect(x: 0, y: 0, width: w, height: h)
        fade.frame = CGRect(x: 0, y: h * 0.45, width: w, height: h * 0.55 + 1)
        if hasPlay { play.frame = playFrame }
        badgeText.sizeToFit()
        badge.frame = CGRect(x: 8, y: 8, width: badgeText.frame.width + 8, height: 18)
        badgeText.frame.origin = NSPoint(x: 12, y: 8 + (18 - badgeText.frame.height) / 2)
        ordinal.frame = NSRect(x: 10, y: h + 2, width: w - 20, height: 14)
        title.frame = NSRect(x: 10, y: h + 20, width: w - 20, height: 34)
        duration.frame = NSRect(x: 10, y: h + 58, width: w - 20, height: 14)
        CATransaction.commit()
    }
}

final class BangumiEpisodeItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("BangumiEpisodeItem")
    var card: BangumiEpisodeCardView { view as! BangumiEpisodeCardView }
    override func loadView() { view = BangumiEpisodeCardView() }
}

// MARK: - 全部分集网格

struct BangumiEpisodeGrid: NSViewRepresentable {
    var episodes: [BangumiEpisode]
    var onSelect: (BangumiEpisode) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = context.coordinator.collection
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        context.coordinator.update(self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator {
        let collection = VideoGridCollectionView()
        private var dataSource: NSCollectionViewDiffableDataSource<Int, Int64>!
        private var episodes: [Int64: BangumiEpisode] = [:]
        private var order: [Int64] = []
        private var onSelect: (BangumiEpisode) -> Void = { _ in }
        private var hovered: IndexPath?

        init() {
            collection.collectionViewLayout = NSCollectionViewCompositionalLayout { _, environment in
                let columns = max(1, Int((environment.container.effectiveContentSize.width - 30) / 82))
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
                item.contentInsets = .init(top: 0, leading: 5, bottom: 0, trailing: 5)
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)),
                                                               subitem: item, count: columns)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 10
                section.contentInsets = .init(top: 20, leading: 15, bottom: 20, trailing: 15)
                return section
            }
            collection.isSelectable = false
            collection.backgroundColors = [.clear]
            collection.register(BangumiNumberItem.self, forItemWithIdentifier: BangumiNumberItem.id)
            dataSource = .init(collectionView: collection) { [weak self] view, path, id in
                let item = view.makeItem(withIdentifier: BangumiNumberItem.id, for: path)
                if let cell = item.view as? BangumiNumberView, let ep = self?.episodes[id] { cell.configure(ep) }
                return item
            }
            collection.onHover = { [weak self] in self?.setHovered($0) }
            collection.onClick = { [weak self] path in
                guard let self, let id = self.dataSource.itemIdentifier(for: path), let ep = self.episodes[id] else { return }
                self.onSelect(ep)
            }
        }

        func update(_ new: BangumiEpisodeGrid) {
            onSelect = new.onSelect
            var seen = Set<Int64>()
            let unique = new.episodes.filter { seen.insert($0.id).inserted }
            episodes = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
            let ids = unique.map(\.id)
            guard ids != order else { return }
            order = ids
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            dataSource.apply(snapshot, animatingDifferences: false)
        }

        private func setHovered(_ path: IndexPath?) {
            guard path != hovered else { return }
            if let hovered { (collection.item(at: hovered)?.view as? BangumiNumberView)?.hovered = false }
            hovered = path
            if let path { (collection.item(at: path)?.view as? BangumiNumberView)?.hovered = true }
        }
    }
}

private final class BangumiNumberItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("BangumiNumberItem")
    override func loadView() { view = BangumiNumberView() }
}

private final class BangumiNumberView: NSView {
    private let number = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    var hovered = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        number.alignment = .center
        number.lineBreakMode = .byTruncatingTail
        badge.font = .systemFont(ofSize: 9.5, weight: .medium)
        badge.textColor = .secondaryLabelColor
        badge.alignment = .center
        addSubview(number)
        addSubview(badge)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ ep: BangumiEpisode) {
        number.stringValue = ep.number.isEmpty ? ep.showTitle : ep.number
        badge.stringValue = ep.badge
        badge.isHidden = ep.badge.isEmpty
        toolTip = ep.showTitle
        hovered = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(ep.showTitle)
        needsLayout = true
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.13 : 0.07).cgColor
    }

    override func layout() {
        super.layout()
        let both = !badge.isHidden
        number.frame = NSRect(x: 2, y: both ? 6 : 13, width: bounds.width - 4, height: 18)
        badge.frame = NSRect(x: 2, y: 25, width: bounds.width - 4, height: 13)
    }
}
