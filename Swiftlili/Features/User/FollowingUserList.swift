import AppKit
import SwiftUI
import SwiftliliKit

/// 关注页左栏：原生 `NSTableView`，行复用，选中态、上下键、按键定位都由系统提供。
/// 自己不画底色，露出页面背景：SwiftUI 的 `List` 会铺一层 `controlBackgroundColor`，
/// 旧系统上它和页面的 `windowBackgroundColor` 不是同一个颜色，会多出一块色块。
struct FollowingUserList: NSViewRepresentable {
    var users: [FollowingUser]
    /// 首行「全部动态」；筛选时不显示。
    var showsAll: Bool
    var selected: Int64?
    var onSelect: (Int64) -> Void
    var onOpen: (Int64) -> Void
    /// 最后一行出现，该加载下一页了。
    var onReachEnd: (FollowingUser) -> Void
    /// 固定在上面的筛选框（`PinnedHeaderPage`）的高度，列表从它后面滚过。
    var pinnedHeader: CGFloat = 0
    var onScrolled: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FollowingTableView()
        table.style = .inset
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 48
        table.intercellSpacing = .zero
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.addTableColumn(NSTableColumn(identifier: .init("user")))
        table.setAccessibilityLabel("关注的 UP 主")
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu

        let scroll = FollowingScrollView()
        scroll.onLayout = { [weak coordinator = context.coordinator] in coordinator?.revealSelectionIfNeeded() }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if #unavailable(macOS 26.0) { scroll.automaticallyAdjustsContentInsets = false }
        scroll.documentView = table
        context.coordinator.attach(table)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let scroll = scroll as? FollowingScrollView {
            scroll.pinnedHeader = pinnedHeader
            scroll.onScrolled = onScrolled
        }
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private var parent: FollowingUserList
        private weak var table: NSTableView?
        /// nil 是「全部动态」。
        private var rows: [FollowingUser?] = []
        private var signature: [String] = []
        private var isSyncing = false
        private var needsReveal = true

        init(_ parent: FollowingUserList) { self.parent = parent }

        func attach(_ table: NSTableView) {
            self.table = table
            table.dataSource = self
            table.delegate = self
        }

        func update(_ parent: FollowingUserList) {
            self.parent = parent
            guard let table else { return }
            let new: [FollowingUser?] = (parent.showsAll ? [nil] : []) + parent.users
            let newSignature = new.map { $0.map { "\($0.mid)|\($0.uname)|\($0.face)|\($0.sign)" } ?? "all" }
            isSyncing = true
            defer { isSyncing = false }
            if newSignature != signature {
                signature = newSignature
                rows = new
                table.reloadData()
            }
            let index = rows.firstIndex { mid(of: $0) == parent.selected }
            if table.selectedRow != (index ?? -1) {
                if let index { table.selectRowIndexes([index], byExtendingSelection: false) } else { table.deselectAll(nil) }
            }
            revealSelectionIfNeeded()
        }

        /// 进页面时滚到选中的人，只做一次。要等列表有了真实尺寸，否则本来可见的行也会被当成不可见。
        func revealSelectionIfNeeded() {
            guard needsReveal, let table, table.selectedRow >= 0,
                  let scroll = table.enclosingScrollView, scroll.window != nil, scroll.contentSize.height > table.rowHeight else { return }
            needsReveal = false
            table.scrollRowToVisible(table.selectedRow)
        }

        private func mid(of row: FollowingUser?) -> Int64 { row?.mid ?? FollowingsViewModel.allID }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = tableView.makeView(withIdentifier: FollowingUserCell.id, owner: nil) as? FollowingUserCell ?? FollowingUserCell()
            cell.configure(rows[row])
            if row == rows.count - 1, let user = rows[row] {
                DispatchQueue.main.async { [weak self] in self?.parent.onReachEnd(user) }
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { FollowingRowView() }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            rows[row]?.uname ?? "全部动态"
        }

        /// 点空白处不取消选中：右侧始终对应左侧的某一行。
        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            proposed.isEmpty ? tableView.selectedRowIndexes : proposed
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let table, rows.indices.contains(table.selectedRow) else { return }
            parent.onSelect(mid(of: rows[table.selectedRow]))
        }

        // MARK: 右键菜单

        private var clickedUser: FollowingUser? {
            guard let table, rows.indices.contains(table.clickedRow) else { return nil }
            return rows[table.clickedRow]
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let user = clickedUser else { return }
            for (title, icon, action) in [("打开主页", MenuIcon.user, #selector(openHome)), ("复制主页链接", .link, #selector(copyLink))] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.setIcon(icon)
                item.representedObject = user.mid
            }
        }

        @objc private func openHome(_ item: NSMenuItem) {
            if let mid = item.representedObject as? Int64 { parent.onOpen(mid) }
        }

        @objc private func copyLink(_ item: NSMenuItem) {
            guard let mid = item.representedObject as? Int64 else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("https://space.bilibili.com/\(mid)", forType: .string)
        }
    }
}

private final class FollowingScrollView: VideoGridScrollView {
    override var showsBackToTop: Bool { false }
    var onLayout: () -> Void = {}
    override func layout() { super.layout(); onLayout() }
}

private final class FollowingTableView: NSTableView {
    /// 分隔线由每一行自己画；默认实现还会在末行以下的空白处接着画。
    override func drawGrid(inClipRect clipRect: NSRect) {}

    /// 上下键选到的行不能停在筛选框和工具栏后面。
    override func scrollRowToVisible(_ row: Int) {
        super.scrollRowToVisible(row)
        guard let scroll = enclosingScrollView, row >= 0, row < numberOfRows else { return }
        let clip = scroll.contentView, y = rect(ofRow: row).minY - scroll.contentInsets.top
        guard clip.bounds.minY > y else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }
}

/// 分隔线从文字左侧开始，挨着选中行时不画。
private final class FollowingRowView: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override var isNextRowSelected: Bool { didSet { needsDisplay = true } }

    override func drawSeparator(in dirtyRect: NSRect) {
        guard !isSelected, !isNextRowSelected, numberOfColumns > 0,
              let cell = view(atColumn: 0) as? FollowingUserCell, cell.showsSeparator else { return }
        let start = cell.frame.minX + FollowingUserCell.textInset
        NSColor.separatorColor.setFill()
        NSRect(x: start, y: bounds.maxY - 1, width: max(cell.frame.maxX - start, 0), height: 1).fill()
    }
}

private final class FollowingUserCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("FollowingUserCell")
    static let textInset: CGFloat = 42
    private(set) var showsSeparator = true

    private let label = NSTextField(labelWithString: "")
    private let avatar = NSView()
    private let symbol = NSImageView()
    private var task: Task<Void, Never>?
    private var url: URL?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        // 设为 `textField` 后，选中高亮时系统会自动换文字颜色。
        textField = label
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 16
        avatar.layer?.masksToBounds = true
        avatar.layer?.contentsGravity = .resizeAspectFill
        symbol.image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        symbol.setAccessibilityElement(false)
        [avatar, symbol, label].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateSymbolColor() } }

    private func updateSymbolColor() {
        symbol.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .controlAccentColor
    }

    /// nil 是「全部动态」。
    func configure(_ user: FollowingUser?) {
        label.stringValue = user?.uname ?? "全部动态"
        toolTip = user.map { $0.sign.isEmpty ? $0.uname : $0.sign }
        avatar.isHidden = user == nil
        symbol.isHidden = user != nil
        showsSeparator = user != nil
        updateSymbolColor()
        load(user.flatMap { URL(string: $0.face.replacingOccurrences(of: "http://", with: "https://")) })
    }

    private func load(_ new: URL?) {
        guard new != url || avatar.layer?.contents == nil else { return }
        task?.cancel()
        url = new
        avatar.layer?.contents = nil
        guard let new else { return }
        if let cached = ImageRepository.shared.cachedImage(for: new, maximumPixelSize: 64) { avatar.layer?.contents = cached; return }
        task = Task { @MainActor [weak self] in
            let image = try? await ImageRepository.shared.image(for: new, maximumPixelSize: 64)
            guard !Task.isCancelled, self?.url == new else { return }
            self?.avatar.layer?.contents = image
        }
    }

    override func updateLayer() { super.updateLayer(); tintPlaceholder() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tintPlaceholder() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); tintPlaceholder() }
    private func tintPlaceholder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            avatar.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        avatar.frame = NSRect(x: 0, y: (h - 32) / 2, width: 32, height: 32)
        symbol.frame = avatar.frame
        let textHeight = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: Self.textInset, y: ((h - textHeight) / 2).rounded(), width: max(bounds.width - Self.textInset, 0), height: textHeight)
    }
}
