import AppKit
import SwiftUI
import SwiftliliKit

/// 各榜单的版式。
enum ChartStyle: Equatable {
    /// 每周必看：封面在左，推荐语当标题。
    case quote
    /// 入站必刷：和视频网格同尺寸的卡片，封面下面多一条入选理由。
    case feature
    /// 排行榜：前三名大图，其余行列表。
    case podium
    /// 音乐榜：第一名横幅，其余带方形封面的行。
    case music
    /// 手游热榜：带在榜时长和最高名次的行。接口的名次变化字段一直是 0，不显示。
    case trend

    var heroCount: Int {
        switch self { case .podium: 3; case .music: 1; default: 0 }
    }

    /// 行缩略图尺寸。
    func thumbnailSize(poster: Bool) -> CGSize {
        if poster { return CGSize(width: 48, height: 64) }
        return self == .music ? CGSize(width: 48, height: 48) : CGSize(width: 96, height: 54)
    }
}

/// 版式尺寸，列表和骨架屏共用。
enum ChartMetrics {
    static let margin: CGFloat = VideoGridMetrics.horizontalInset
    static let gap: CGFloat = 16
    static let rowHeight: CGFloat = 76
    static let quoteHeight: CGFloat = 112
    static let bannerHeight: CGFloat = 176

    static func featureColumns(_ width: CGFloat) -> Int {
        max(1, Int((width + VideoGridMetrics.spacing) / (VideoGridMetrics.minItemWidth + VideoGridMetrics.spacing)))
    }
    static func quoteColumns(_ width: CGFloat) -> Int { width >= 820 ? 2 : 1 }
    static func rowColumns(_ width: CGFloat) -> Int { max(1, Int(width / 520)) }
    /// 封面 + 理由条 + 两行标题。
    static func featureHeight(itemWidth: CGFloat) -> CGFloat { (itemWidth * 9 / 16).rounded(.up) + 8 + reasonHeight + 7 + 36 }
    static let reasonHeight: CGFloat = 22
    static func podiumHeight(_ width: CGFloat) -> CGFloat { min((width * 0.66 * 9 / 16).rounded(), 440) }
}

/// 榜单列表：`NSCollectionView` 复用单元格，单元格是纯 AppKit。
struct ChartList: NSViewRepresentable {
    var entries: [ChartEntry]
    var style: ChartStyle
    /// 番剧影视排行的行缩略图是竖版海报。
    var poster = false
    var pinnedHeader: CGFloat = 0
    var onScrolled: ((Bool) -> Void)? = nil
    var onNearEnd: () -> Void = {}
    var restoreKey: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let container = NSView()
        coordinator.scrollView.frame = container.bounds
        coordinator.scrollView.autoresizingMask = [.width, .height]
        container.addSubview(coordinator.scrollView)
        coordinator.container = container
        coordinator.update(self)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.update(self) }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.savePosition() }

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()
        private let collection = VideoGridCollectionView()
        private weak var hoveredCell: ChartCellView?
        private let layout = ChartLayout()
        weak var container: NSView?
        private var parent: ChartList
        private var dataSource: NSCollectionViewDiffableDataSource<Int, String>?
        private var byID: [String: ChartEntry] = [:]
        private var applied: [ChartEntry] = []
        private var restored = false
        private let toast = ToastView()

        init(_ parent: ChartList) {
            self.parent = parent
            super.init()
            collection.collectionViewLayout = layout
            collection.register(ChartItem.self, forItemWithIdentifier: ChartItem.id)
            collection.backgroundColors = [.clear]
            collection.isSelectable = false
            // 悬停、点击、右键菜单由集合视图统一处理（和视频网格一样），单元格自己不挂跟踪区。
            collection.onHover = { [weak self] in self?.setHovered($0) }
            collection.onClick = { [weak self] in if let entry = self?.entry(at: $0) { self?.open(entry) } }
            collection.menuProvider = { [weak self] in self?.entry(at: $0).flatMap { self?.menu(for: $0) } }
            scrollView.documentView = collection
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.drawsBackground = false
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized),
                name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            dataSource = .init(collectionView: collection) { [weak self] view, path, id in
                let item = view.makeItem(withIdentifier: ChartItem.id, for: path)
                if let self, let cell = item.view as? ChartCellView, let entry = self.byID[id] {
                    let hero = path.section == 0 && self.parent.style.heroCount > 0
                    cell.configure(entry, look: self.look(hero: hero, index: path.item),
                                   thumbnail: self.parent.style.thumbnailSize(poster: self.parent.poster),
                                   open: { [weak self] in self?.open(entry) })
                }
                return item
            }
        }

        private func look(hero: Bool, index: Int) -> ChartCellView.Look {
            switch parent.style {
            case .quote: .quote
            case .feature: .feature
            case .podium: hero ? (index == 0 ? .podiumFirst : .podium) : .row
            case .music: hero ? .banner : .row
            case .trend: .row
            }
        }

        func update(_ parent: ChartList) {
            self.parent = parent
            scrollView.onScrolled = parent.onScrolled
            scrollView.pinnedHeader = parent.pinnedHeader
            layout.style = parent.style
            guard parent.entries != applied, let dataSource else { return }
            let old = byID
            applied = parent.entries
            var seen = Set<String>()
            let unique = parent.entries.filter { seen.insert($0.id).inserted }
            byID = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            let hero = min(parent.style.heroCount, unique.count)
            if hero > 0 { snapshot.appendSections([0]); snapshot.appendItems(unique.prefix(hero).map(\.id)) }
            snapshot.appendSections([1]); snapshot.appendItems(unique.dropFirst(hero).map(\.id))
            let existing = Set(dataSource.snapshot().itemIdentifiers)
            let changed = unique.filter { existing.contains($0.id) && old[$0.id] != $0 }.map(\.id)
            dataSource.apply(snapshot, animatingDifferences: false)
            // id 没变但内容变了的格子要重新配置。
            if !changed.isEmpty { collection.reloadItems(at: Set(changed.compactMap { dataSource.indexPath(for: $0) })) }
            if !restored, !unique.isEmpty {
                restored = true
                if let y = ScrollPositionStore.offset(for: parent.restoreKey) { scrollView.restore(offset: y) }
            }
        }

        func savePosition() {
            guard scrollView.restoreTarget == nil, !applied.isEmpty else { return }
            ScrollPositionStore.save(scrollView.contentView.bounds.origin.y, for: parent.restoreKey)
        }

        private func entry(at path: IndexPath) -> ChartEntry? {
            dataSource?.itemIdentifier(for: path).flatMap { byID[$0] }
        }

        private func setHovered(_ path: IndexPath?) {
            let cell = path.flatMap { collection.item(at: $0)?.view as? ChartCellView }
            guard cell !== hoveredCell else { return }
            hoveredCell?.setHovered(false)
            cell?.setHovered(true)
            hoveredCell = cell
        }

        @objc private func resized() { layout.invalidateIfWidthChanged() }

        @objc private func scrolled() {
            guard let document = scrollView.documentView else { return }
            // 滚动时指针没动，按它现在压着哪一格重算。
            collection.refreshHover()
            if document.frame.height - scrollView.contentView.bounds.maxY < 600 { parent.onNearEnd() }
        }

        private func open(_ entry: ChartEntry) {
            switch entry.target {
            case .video(let video): AppState.shared.open(video)
            case .season(let id): AppState.shared.openBangumi(id)
            case nil: break
            }
        }

        private func menu(for entry: ChartEntry) -> NSMenu? {
            let menu = NSMenu()
            func add(_ title: String, _ icon: MenuIcon, _ handler: @escaping @MainActor () -> Void) {
                menu.addItem(ClosureMenuItem(title: title, icon: icon, handler: handler))
            }
            switch entry.target {
            case .video(let video):
                add("打开", .open) { AppState.shared.open(video) }
                add("添加到稍后再看", .watchLater) { [weak self] in self?.run { try await VideoActions.addToWatchLater(bvid: video.bvid) } }
                add("收藏到…", .favorite) { FavoriteSheets.pick(bvid: video.bvid) }
                menu.addItem(.separator())
                add("复制视频链接", .link) { [weak self] in self?.show(VideoActions.copyLink(bvid: video.bvid)) }
                if let owner = video.ownerID { add("打开 UP 主", .user) { AppState.shared.openUser(owner) } }
            case .season(let id):
                add("打开详情", .details) { AppState.shared.openBangumi(id) }
                add("拷贝链接", .link) { BangumiLink.copy(id) }
                add("在浏览器中打开", .browser) { NSWorkspace.shared.open(BangumiLink.url(id)) }
            case nil:
                return nil
            }
            return menu
        }

        private func run(_ action: @escaping () async throws -> String) {
            Task { [weak self] in
                do { self?.show(try await action()) } catch { self?.show(error.localizedDescription) }
            }
        }
        private func show(_ text: String) {
            if let container { toast.show(text, in: container) }
        }
    }
}

private final class ChartItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("ChartItem")
    override func loadView() { view = ChartCellView() }
}
