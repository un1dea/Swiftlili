import AppKit
import SwiftUI
import SwiftliliKit

/// 要滚到露出来的评论：点了「回复」的那条，或刚发出去的那条。`root` 是它所在的行。
struct CommentReveal: Equatable {
    let root: Int64
    let id: Int64
}

/// 评论列表：`NSCollectionView` + 原生绘制的评论行（`CommentRowView`）。
///
/// 每行的排版（文字换行、配图、回复）在行进入数据时算一次并缓存，滚动时只是把已经画好的位图搬运一下；
/// 行宽变了（拖右侧栏、改窗口）才重排。快滚到末尾时通过 `onNearEnd` 要下一页，新的一页接在后面。
struct CommentList: NSViewRepresentable {
    var rows: [CommentRowInput]
    /// 列表末尾的内容（加载骨架、重试、登录提示），跟着列表一起滚动。
    var footer: AnyView?
    var actions: CommentRowActions
    var reveal: CommentReveal?
    /// 已加载内容的版本：每多一页变一次，同一版本只要一次下一页。
    var pageRevision: Int
    var onNearEnd: () -> Void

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
        private var footerHost: NSHostingView<AnyView>?
        private var revealed: CommentReveal?
        private var requestedRevision: Int?
        private var laidOutWidth: CGFloat = 0
        private var lastTrimY: CGFloat = 0
        private var resizeWork: DispatchWorkItem?
        private let itemID = NSUserInterfaceItemIdentifier("CommentRow")

        override init() {
            super.init()
            layout.columnWidth = .greatestFiniteMagnitude
            layout.horizontalPadding = 0
            layout.rowPadding = 0
            layout.showsSeparator = false
            layout.bottomPadding = 12
            layout.heightProvider = { [weak self] index in
                guard let self, index < self.ids.count, let entry = self.layouts[self.ids[index]] else { return 120 }
                return entry.layout.height
            }
            collectionView.collectionViewLayout = layout
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(CommentRowItem.self, forItemWithIdentifier: itemID)
            collectionView.onLayout = { [weak self] in
                guard let self else { return }
                self.footerHost?.setFrameOrigin(NSPoint(x: 0, y: self.layout.footerY))
                self.requestMoreIfNeeded()
            }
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
            let clip = scrollView.contentView
            clip.postsFrameChangedNotifications = true
            clip.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: clip)
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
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
            guard let l = layoutFor(id) else { return }
            row.actions = parent.actions
            row.configure(l)
        }

        func update(_ new: CommentList) {
            parent = new
            updateFooter(new.footer)
            let newIDs = new.rows.map(\.root.rpid)
            var changed: [Int64] = []
            for row in new.rows {
                if let old = rowsByID[row.root.rpid], old.signature != row.signature { changed.append(row.root.rpid) }
            }
            rowsByID = Dictionary(new.rows.map { ($0.root.rpid, $0) }, uniquingKeysWith: { a, _ in a })
            layouts = layouts.filter { rowsByID[$0.key] != nil }
            laidOutWidth = width
            for id in newIDs where layouts[id] == nil || layouts[id]!.width != width { _ = layoutFor(id) }

            if newIDs != ids {
                // 换了一批（首次加载、换排序）才回到顶部；接着加载、发表、删除都停在原处。
                let replaced = Set(newIDs).isDisjoint(with: Set(ids))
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
                   let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? CommentRowItem {
                    configure(item.row, id: id)
                }
            }
            if heightChanged { layout.invalidateLayout() }
            if new.reveal != revealed {
                revealed = new.reveal
                // 输入框变高、列表变矮之后再量位置。
                if let target = new.reveal {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.scroll(to: target) }
                }
            }
        }

        /// 只滚到刚好整条露出来，本来就看得见时不动。
        private func scroll(to target: CommentReveal) {
            guard let index = ids.firstIndex(of: target.root), let block = layouts[target.root]?.layout.blocks[target.id],
                  let row = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
            let rect = block.offsetBy(dx: 0, dy: row.minY).insetBy(dx: 0, dy: -12)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
                context.allowsImplicitAnimation = true
                collectionView.scrollToVisible(rect)
            }
        }

        // MARK: 页脚

        private func updateFooter(_ footer: AnyView?) {
            guard let footer else {
                footerHost?.removeFromSuperview()
                footerHost = nil
                layout.footerHeight = 0
                return
            }
            let wrapped = AnyView(footer.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
            if let host = footerHost { host.rootView = wrapped } else {
                let host = NSHostingView(rootView: wrapped)
                collectionView.addSubview(host)
                footerHost = host
            }
            measureFooter()
        }

        private func measureFooter() {
            guard let host = footerHost else { return }
            host.setFrameSize(NSSize(width: width, height: max(host.frame.height, 1)))
            let height = ceil(host.fittingSize.height)
            host.frame = NSRect(x: 0, y: layout.footerY, width: width, height: height)
            layout.footerHeight = height
        }

        // MARK: 滚动与尺寸

        @objc private func scrolled() {
            requestMoreIfNeeded()
            let y = scrollView.contentView.bounds.minY
            if abs(y - lastTrimY) > 4000 { lastTrimY = y; releaseFarRows() }
        }

        private func requestMoreIfNeeded() {
            let visible = scrollView.contentView.bounds
            guard parent != nil, !ids.isEmpty, visible.height > 0, requestedRevision != parent.pageRevision,
                  visible.maxY > layout.collectionViewContentSize.height - 600 else { return }
            requestedRevision = parent.pageRevision
            // 可能正在排版途中，晚一拍再改数据。
            DispatchQueue.main.async { [weak self] in self?.parent.onNearEnd() }
        }

        /// 评论会越滚越多：离屏幕很远的行只留排版，放掉位图和图片。
        private func releaseFarRows() {
            let keep = scrollView.contentView.bounds.insetBy(dx: 0, dy: -4000)
            for (index, id) in ids.enumerated() {
                guard let frame = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
                      frame.maxY < keep.minY || frame.minY > keep.maxY else { continue }
                layouts[id]?.layout.releaseImages()
            }
        }

        @objc private func frameChanged() {
            // 只有高度变（输入框变高变矮）不用重排。
            // 右侧栏收起时宽度接近 0，不为它重排，展开后宽度没变就能直接用。
            guard scrollView.contentView.bounds.width > 100 else { return }
            guard width != laidOutWidth else { requestMoreIfNeeded(); return }
            layout.invalidateLayout()
            resizeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.relayout() }
            }
            resizeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }

        /// 宽度变了：全部重排，屏幕最上面那条评论留在原来的位置。
        private func relayout() {
            guard parent != nil else { return }
            let clip = scrollView.contentView
            let top = clip.bounds.minY
            let anchor = top <= 0 ? nil : layout.layoutAttributesForElements(in: clip.bounds).first?.indexPath
            let offset = anchor.flatMap { layout.layoutAttributesForItem(at: $0)?.frame.minY }.map { top - $0 } ?? 0

            laidOutWidth = width
            measureFooter()
            layouts.removeAll()
            for id in ids { _ = layoutFor(id) }
            layout.invalidateLayout()
            for item in collectionView.visibleItems() {
                if let row = item as? CommentRowItem, let path = collectionView.indexPath(for: item),
                   path.item < ids.count { configure(row.row, id: ids[path.item]) }
            }
            collectionView.layoutSubtreeIfNeeded()
            if let anchor, let frame = layout.layoutAttributesForItem(at: anchor)?.frame {
                clip.scroll(to: NSPoint(x: 0, y: frame.minY + min(offset, frame.height)))
                scrollView.reflectScrolledClipView(clip)
            }
        }
    }
}
