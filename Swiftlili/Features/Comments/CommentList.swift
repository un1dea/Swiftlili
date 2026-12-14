import AppKit
import SwiftUI
import SwiftliliKit

/// 评论列表：`NSCollectionView` + 原生绘制的评论行（`CommentRowView`）。
///
/// 每行的排版（文字换行、配图、回复块）在行进入数据时算一次并缓存，滚动时只是把已经画好的位图搬运一下；
/// 行宽变了（拖右侧栏、改窗口）才重排。顶部的"发表评论"输入框是页头（一个 SwiftUI 视图），随列表一起滚动。
struct CommentList: NSViewRepresentable {
    var rows: [CommentRowInput]
    var header: AnyView
    var actions: CommentRowActions
    /// 行内回复框（只有"正在回复"的那一行会用到）。
    var composer: (Comment) -> AnyView
    /// 要滚动到可见位置的那一行（点"回复"后）。
    var revealID: Int64?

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

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()
        let collectionView = CommentCollectionView()
        private let layout = TimelineLayout()
        private var dataSource: NSCollectionViewDiffableDataSource<Int, Int64>!
        private var parent: CommentList!
        private var rowsByID: [Int64: CommentRowInput] = [:]
        private var ids: [Int64] = []
        private var layouts: [Int64: (signature: Int, width: CGFloat, layout: CommentRowLayout)] = [:]
        private var headerHost: NSHostingView<AnyView>?
        private var headerHeight: CGFloat = 0
        private var revealed: Int64?
        private var resizeWork: DispatchWorkItem?
        private let itemID = NSUserInterfaceItemIdentifier("CommentRow")

        override init() {
            super.init()
            layout.columnWidth = .greatestFiniteMagnitude
            layout.horizontalPadding = 0
            layout.rowPadding = 0
            layout.showsSeparator = false
            layout.heightProvider = { [weak self] index in
                guard let self, index < self.ids.count, let entry = self.layouts[self.ids[index]] else { return 120 }
                return entry.layout.height
            }
            collectionView.collectionViewLayout = layout
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(CommentRowItem.self, forItemWithIdentifier: itemID)
            dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, indexPath, id in
                let item = view.makeItem(withIdentifier: self?.itemID ?? NSUserInterfaceItemIdentifier("CommentRow"), for: indexPath) as! CommentRowItem
                self?.configure(item.row, id: id)
                return item
            }
            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(frameChanged),
                name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }

        private var width: CGFloat { max(scrollView.contentView.bounds.width, 100) }

        private func layoutFor(_ id: Int64) -> CommentRowLayout? {
            guard let input = rowsByID[id] else { return nil }
            let sig = input.signature
            if let cached = layouts[id], cached.signature == sig, cached.width == width { return cached.layout }
            let built = CommentRowLayout.make(input, width: width)
            layouts[id] = (sig, width, built)
            return built
        }

        private func configure(_ row: CommentRowView, id: Int64) {
            guard let l = layoutFor(id), let input = rowsByID[id] else { return }
            row.actions = parent.actions
            row.configure(l, composer: input.composerFor.map { parent.composer($0) })
        }

        func update(_ new: CommentList) {
            parent = new
            updateHeader(new.header)
            let newIDs = new.rows.map(\.root.rpid)
            var changed: [Int64] = []
            for row in new.rows {
                let old = rowsByID[row.root.rpid]
                if let old, old.signature != row.signature { changed.append(row.root.rpid) }
            }
            rowsByID = Dictionary(new.rows.map { ($0.root.rpid, $0) }, uniquingKeysWith: { a, _ in a })
            layouts = layouts.filter { rowsByID[$0.key] != nil }
            for id in newIDs where layouts[id] == nil || layouts[id]!.width != width { _ = layoutFor(id) }

            if newIDs != ids {
                let replaced = Set(newIDs).isDisjoint(with: Set(ids)) || !ids.isEmpty && newIDs.first != ids.first
                ids = newIDs
                var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIDs)
                dataSource.apply(snapshot, animatingDifferences: false)
                layout.invalidateLayout()
                if replaced { scrollView.scrollToTop() }
            }
            var heightChanged = false
            for id in changed {
                let before = layouts[id]?.layout.height
                guard let l = layoutFor(id) else { continue }
                if l.height != before { heightChanged = true }
                if let index = ids.firstIndex(of: id),
                   let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? CommentRowItem,
                   let input = rowsByID[id] {
                    item.row.actions = parent.actions
                    item.row.configure(l, composer: input.composerFor.map { parent.composer($0) })
                }
            }
            if heightChanged { layout.invalidateLayout() }
            if new.revealID != revealed {
                revealed = new.revealID
                if let id = new.revealID, let index = ids.firstIndex(of: id) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                        self?.collectionView.animator().scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
                    }
                }
            }
        }

        // MARK: 页头

        private func updateHeader(_ header: AnyView) {
            let wrapped = AnyView(header.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
            if let host = headerHost { host.rootView = wrapped } else {
                let host = NSHostingView(rootView: wrapped)
                collectionView.addSubview(host)
                headerHost = host
            }
            measureHeader()
        }

        private func measureHeader() {
            guard let host = headerHost else { return }
            let w = width
            host.frame = NSRect(x: 0, y: 0, width: w, height: max(headerHeight, 1))
            let h = ceil(host.fittingSize.height)
            host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            if h != headerHeight { headerHeight = h; layout.headerHeight = h }
        }

        @objc private func frameChanged() {
            layout.invalidateLayout()
            resizeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.parent != nil else { return }
                    self.measureHeader()
                    self.layouts.removeAll()       // 宽度变了：全部重排
                    for id in self.ids { _ = self.layoutFor(id) }
                    self.layout.invalidateLayout()
                    for item in self.collectionView.visibleItems() {
                        if let row = item as? CommentRowItem, let path = self.collectionView.indexPath(for: item),
                           path.item < self.ids.count { self.configure(row.row, id: self.ids[path.item]) }
                    }
                }
            }
            resizeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
    }
}
