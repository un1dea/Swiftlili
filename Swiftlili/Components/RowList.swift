import AppKit
import SwiftUI

/// `RowList` 的一行：纯 AppKit 视图，单元格复用时重新 `configure`。
@MainActor protocol RowListCell: RowCellView {
    associatedtype Item: Identifiable & Equatable
    static func height(of item: Item, width: CGFloat) -> CGFloat
    func configure(_ item: Item)
}

/// 行视图的公共部分：左上角为原点、悬停、点击。
class RowCellView: NSView {
    var onClick: (() -> Void)?
    private(set) var hovering = false { didSet { if hovering != oldValue { hoverChanged() } } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    required override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }

    func hoverChanged() {}
    /// 被回收：停掉图片请求，去掉悬停。
    func recycle() { hovering = false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    /// 能点的行整行自己接事件，不让里面的文字标签吃掉按下。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && onClick != nil ? self : hit
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let inside = onClick != nil && isPointerInside(event)
        if inside != hovering { hovering = inside }
    }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling(#selector(syncHover))
    }
    @objc private func syncHover() {
        let inside = onClick != nil && isUnderPointer
        if inside != hovering { hovering = inside }
    }
    override func mouseDown(with event: NSEvent) { if onClick == nil { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return super.mouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onClick == nil ? .staticText : .button }
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }
}

/// 聊天这类「跟着最新一条走」的列表。
struct RowListTail: Equatable {
    /// 有新内容时自动滚到底；为 false 时画面停在原处（顶部的旧消息被裁掉也不跳）。
    var pinned: Bool
    /// 值变了就带动画滚到底。
    var jump: Int
}

/// 单列的行列表：`NSCollectionView` 复用单元格，行高由单元格按宽度算好并缓存，滚动时没有测量。
/// 页头和页脚各一个 SwiftUI 视图，跟着一起滚动。
struct RowList<Cell: RowListCell>: NSViewRepresentable {
    var items: [Cell.Item]
    var horizontalPadding: CGFloat = 0
    var rowSpacing: CGFloat = 0
    var header: AnyView?
    var footer: AnyView?
    /// 第一次显示时滚到这一行（居中）。
    var initialID: Cell.Item.ID?
    var tail: RowListTail?
    var showsScroller = true
    var onSelect: ((Cell.Item) -> Void)?
    var onNearEnd: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let c = context.coordinator
        c.update(self)
        c.scrollView.frame = container.bounds
        c.scrollView.autoresizingMask = [.width, .height]
        container.addSubview(c.scrollView)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource {
        /// 聊天跟着最新一条走，不要「回到顶部」按钮，用普通滚动视图。
        private(set) lazy var scrollView: NSScrollView = parent.tail == nil ? VideoGridScrollView() : NSScrollView()
        private let collectionView = NSCollectionView()
        private let layout = TimelineLayout()
        private var parent: RowList!
        private var items: [Cell.Item] = []
        private var heights: [Cell.Item.ID: (item: Cell.Item, width: CGFloat, height: CGFloat)] = [:]
        private var headerHost: NSHostingView<AnyView>?
        private var footerHost: NSHostingView<AnyView>?
        private var measuredWidth: CGFloat = 0
        private var needsInitialScroll = true
        private var isAttached = false
        private var requestedCount: Int?
        private let itemID = NSUserInterfaceItemIdentifier("Row")

        private func attach() {
            guard !isAttached else { return }
            isAttached = true
            layout.columnWidth = .greatestFiniteMagnitude
            layout.rowPadding = 0
            layout.heightProvider = { [weak self] index in self?.height(at: index) ?? 44 }
            collectionView.collectionViewLayout = layout
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(RowListItem<Cell>.self, forItemWithIdentifier: itemID)
            collectionView.dataSource = self
            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = parent.showsScroller
            if parent.showsScroller { scrollView.autohidesScrollers = true }
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            collectionView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
            center.addObserver(self, selector: #selector(contentResized), name: NSView.frameDidChangeNotification, object: collectionView)
        }

        private func height(at index: Int) -> CGFloat {
            guard items.indices.contains(index) else { return 44 }
            let item = items[index], width = layout.rowWidth
            if let cached = heights[item.id], cached.width == width, cached.item == item { return cached.height }
            let height = Cell.height(of: item, width: width)
            heights[item.id] = (item, width, height)
            return height
        }

        func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

        func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let cell = view.makeItem(withIdentifier: itemID, for: path) as! RowListItem<Cell>
            configure(cell, items[path.item])
            return cell
        }

        private func configure(_ cell: RowListItem<Cell>, _ item: Cell.Item) {
            cell.row.configure(item)
            cell.row.onClick = parent.onSelect == nil ? nil : { [weak self] in self?.parent.onSelect?(item) }
        }

        func update(_ new: RowList) {
            let old = parent
            parent = new
            attach()
            layout.horizontalPadding = new.horizontalPadding
            layout.rowSpacing = new.rowSpacing
            headerHost = place(new.header, in: headerHost)
            footerHost = place(new.footer, in: footerHost)
            measureEnds()

            var seen = Set<Cell.Item.ID>()
            apply(new.items.filter { seen.insert($0.id).inserted }, pinned: new.tail?.pinned ?? false)
            if let tail = new.tail, let before = old?.tail {
                if tail.jump != before.jump { scrollToEnd(animated: true) }
                else if tail.pinned, !before.pinned { scrollToEnd(animated: false) }
            }
            scrollToInitial()
        }

        private func apply(_ next: [Cell.Item], pinned: Bool) {
            let old = items
            guard next != old else { return }
            let oldIDs = old.map(\.id), newIDs = next.map(\.id)
            // 从顶部裁掉的旧行（聊天只留最近 200 条）和末尾追加的新行：增量更新，其余情况整体重载。
            let dropped = newIDs.first.flatMap { oldIDs.firstIndex(of: $0) } ?? oldIDs.count
            let kept = oldIDs.count - dropped
            let isIncremental = !old.isEmpty && kept > 0 && newIDs.count >= kept && Array(newIDs.prefix(kept)) == Array(oldIDs.dropFirst(dropped))
            var removedHeight: CGFloat = 0
            if isIncremental { for index in 0..<dropped { removedHeight += height(at: index) + layout.rowSpacing } }

            items = next
            let live = Set(newIDs)
            heights = heights.filter { live.contains($0.key) }
            if isIncremental {
                if dropped > 0 || newIDs.count > kept {
                    // `performBatchUpdates` 会带默认动画，时长置 0。
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0
                        collectionView.performBatchUpdates {
                            collectionView.deleteItems(at: Set((0..<dropped).map { IndexPath(item: $0, section: 0) }))
                            collectionView.insertItems(at: Set((kept..<newIDs.count).map { IndexPath(item: $0, section: 0) }))
                        }
                    }
                }
                layout.invalidateLayout()
                for path in collectionView.indexPathsForVisibleItems() where path.item < kept && old[path.item + dropped] != next[path.item] {
                    if let cell = collectionView.item(at: path) as? RowListItem<Cell> { configure(cell, next[path.item]) }
                }
            } else {
                collectionView.reloadData()
                if parent.tail == nil, !old.isEmpty { (scrollView as? VideoGridScrollView)?.scrollToTop() }
            }
            if parent.tail != nil {
                collectionView.layoutSubtreeIfNeeded()
                if pinned || old.isEmpty { scrollToEnd(animated: false) }
                else if removedHeight > 0 {
                    let clip = scrollView.contentView
                    clip.scroll(to: NSPoint(x: 0, y: max(clip.bounds.origin.y - removedHeight, 0)))
                    scrollView.reflectScrolledClipView(clip)
                }
            }
            // 内容不满一屏时不会有滚动事件，主动看一次要不要翻页。
            DispatchQueue.main.async { [weak self] in self?.scrolled() }
        }

        private func scrollToEnd(animated: Bool) {
            collectionView.layoutSubtreeIfNeeded()
            let clip = scrollView.contentView
            let end = NSPoint(x: 0, y: max(layout.collectionViewContentSize.height - clip.bounds.height, 0))
            if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    clip.animator().setBoundsOrigin(end)
                }
            } else {
                clip.scroll(to: end)
            }
            scrollView.reflectScrolledClipView(clip)
        }

        private func scrollToInitial() {
            guard needsInitialScroll, let id = parent.initialID, scrollView.contentView.bounds.height > 0,
                  let index = items.firstIndex(where: { $0.id == id }) else { return }
            needsInitialScroll = false
            collectionView.layoutSubtreeIfNeeded()
            collectionView.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
        }

        // MARK: 页头 / 页脚

        private func place(_ view: AnyView?, in host: NSHostingView<AnyView>?) -> NSHostingView<AnyView>? {
            guard let view else { host?.removeFromSuperview(); return nil }
            let wrapped = AnyView(view.environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
            if let host { host.rootView = wrapped; return host }
            let host = NSHostingView(rootView: wrapped)
            collectionView.addSubview(host)
            return host
        }

        private func measureEnds() {
            let width = max(scrollView.contentView.bounds.width, 100)
            measuredWidth = width
            func measure(_ host: NSHostingView<AnyView>?) -> CGFloat {
                guard let host else { return 0 }
                host.setFrameSize(NSSize(width: width, height: max(host.frame.height, 1)))
                let height = ceil(host.fittingSize.height)
                host.setFrameSize(NSSize(width: width, height: height))
                return height
            }
            layout.headerHeight = measure(headerHost)
            layout.footerHeight = measure(footerHost)
            headerHost?.setFrameOrigin(.zero)
            placeFooter()
        }

        private func placeFooter() { footerHost?.setFrameOrigin(NSPoint(x: 0, y: layout.footerY)) }

        // MARK: 滚动与尺寸

        @objc private func contentResized() {
            placeFooter()
            // 一次装进很多行时，滚到底那一刻内容视图还没撑高，会停在半路；撑高后再贴一次底。
            guard parent?.tail?.pinned == true else { return }
            let clip = scrollView.contentView
            let end = max(collectionView.frame.height - clip.bounds.height, 0)
            guard clip.bounds.origin.y < end else { return }
            clip.scroll(to: NSPoint(x: 0, y: end))
            scrollView.reflectScrolledClipView(clip)
        }

        @objc private func resized() {
            guard parent != nil else { return }
            if scrollView.contentView.bounds.width != measuredWidth { measureEnds() }
            scrollToInitial()
            if parent.tail?.pinned == true { scrollToEnd(animated: false) }
        }

        @objc private func scrolled() {
            guard parent != nil, !items.isEmpty, scrollView.contentView.bounds.height > 0 else { return }
            // 同样多的内容只要一次；离开末尾再回来可以重试（上次可能失败了）。
            guard scrollView.contentView.bounds.maxY > layout.collectionViewContentSize.height - 400 else { requestedCount = nil; return }
            guard requestedCount != items.count else { return }
            requestedCount = items.count
            parent.onNearEnd()
        }
    }
}

private final class RowListItem<Cell: RowListCell>: NSCollectionViewItem {
    let row = Cell(frame: .zero)
    override func loadView() { view = row }
    override func prepareForReuse() { super.prepareForReuse(); row.recycle() }
}
