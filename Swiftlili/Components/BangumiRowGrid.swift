import AppKit
import SwiftUI
import SwiftliliKit

/// 排行 / 时间表的一行。
struct BangumiRow: Equatable {
    let id: String
    let seasonID: Int64
    /// 名次或更新时间。
    let leading: String
    var highlightsLeading = false
    let image: URL?
    let title: String
    let subtitle: String
    let trailing: String
}

/// 多栏的行列表：宽窗口自动分成两三栏。`NSCollectionView` 复用单元格，整行是一个纯 AppKit 视图。
struct BangumiRowGrid: NSViewRepresentable {
    var rows: [BangumiRow]
    /// 缩略图尺寸：排行用竖版海报，时间表用 16:9 剧照。
    var imageSize: CGSize
    /// 浮在列表上方的页头高度。
    var topPadding: CGFloat = 0
    var onScrolled: ((Bool) -> Void)? = nil
    var onOpen: (Int64) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let collection = NSCollectionView()
        collection.collectionViewLayout = context.coordinator.layout()
        collection.register(BangumiRowItem.self, forItemWithIdentifier: BangumiRowItem.id)
        collection.backgroundColors = [.clear]
        context.coordinator.attach(collection)
        let scroll = VideoGridScrollView()
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll as? VideoGridScrollView)?.onScrolled = onScrolled
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator {
        private var parent: BangumiRowGrid
        private var dataSource: NSCollectionViewDiffableDataSource<Int, String>?
        private var rowsByID: [String: BangumiRow] = [:]
        private var applied: [BangumiRow] = []

        init(_ parent: BangumiRowGrid) { self.parent = parent }

        func layout() -> NSCollectionViewLayout {
            NSCollectionViewCompositionalLayout { [weak self] _, environment in
                let height = (self?.parent.imageSize.height ?? 64) + 20
                let width = environment.container.effectiveContentSize.width - 32
                let columns = max(1, Int(width / 400))
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
                item.contentInsets = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                                                               subitem: item, count: columns)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 4
                section.contentInsets = .init(top: (self?.parent.topPadding ?? 0) + 8, leading: 16, bottom: 28, trailing: 16)
                return section
            }
        }

        private weak var collection: NSCollectionView?

        func attach(_ collection: NSCollectionView) {
            self.collection = collection
            dataSource = .init(collectionView: collection) { [weak self] collection, path, id in
                let item = collection.makeItem(withIdentifier: BangumiRowItem.id, for: path)
                if let self, let view = item.view as? BangumiRowView, let row = self.rowsByID[id] {
                    view.configure(row, imageSize: self.parent.imageSize) { [weak self] in self?.parent.onOpen(row.seasonID) }
                }
                return item
            }
            update(parent)
        }

        func update(_ parent: BangumiRowGrid) {
            if parent.topPadding != self.parent.topPadding { collection?.collectionViewLayout?.invalidateLayout() }
            self.parent = parent
            guard let dataSource, parent.rows != applied else { return }
            applied = parent.rows
            var seen = Set<String>()
            let unique = parent.rows.filter { seen.insert($0.id).inserted }
            rowsByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(unique.map(\.id))
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }
}

private final class BangumiRowItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("BangumiRowItem")
    override func loadView() { view = BangumiRowView() }
}

private final class BangumiRowView: NSView {
    private let leading = NSTextField(labelWithString: "")
    private let picture = NSView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private var imageSize = CGSize(width: 48, height: 64)
    private var imageTask: Task<Void, Never>?
    private var imageURL: URL?
    private var action: () -> Void = {}
    private var seasonID: Int64 = 0
    private var hovering = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        picture.layer?.contentsGravity = .resizeAspectFill
        leading.alignment = .center
        title.font = .systemFont(ofSize: 13.5, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 11.5)
        subtitle.textColor = .secondaryLabelColor
        trailing.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        trailing.textColor = .secondaryLabelColor
        trailing.alignment = .right
        for label in [leading, title, subtitle, trailing] { label.lineBreakMode = .byTruncatingTail }
        for view in [leading, picture, title, subtitle, trailing] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: BangumiRow, imageSize: CGSize, action: @escaping () -> Void) {
        self.imageSize = imageSize
        self.action = action
        seasonID = row.seasonID
        leading.stringValue = row.leading
        leading.textColor = row.highlightsLeading ? .controlAccentColor : .secondaryLabelColor
        leading.font = row.leading.contains(":")
            ? .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            : .systemFont(ofSize: row.highlightsLeading ? 20 : 15, weight: .bold)
        title.stringValue = row.title
        subtitle.stringValue = row.subtitle
        trailing.stringValue = row.trailing
        toolTip = row.title
        setAccessibilityLabel([row.leading, row.title, row.subtitle, row.trailing].filter { !$0.isEmpty }.joined(separator: "，"))
        hovering = false
        // 复用的行摆到新位置后，指针可能正好在它上面。
        DispatchQueue.main.async { [weak self] in self?.syncHover() }
        load(row.image)
        needsLayout = true
    }

    private func load(_ url: URL?) {
        guard url != imageURL || picture.layer?.contents == nil else { return }
        imageTask?.cancel()
        imageURL = url
        picture.layer?.contents = nil
        guard let url else { return }
        if let cached = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 320) { picture.layer?.contents = cached; return }
        imageTask = Task { @MainActor [weak self] in
            let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 320)
            guard !Task.isCancelled, self?.imageURL == url else { return }
            self?.picture.layer?.contents = image
        }
    }

    override func updateLayer() {
        layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.07).cgColor : NSColor.clear.cgColor
        picture.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        leading.sizeToFit()
        leading.frame = NSRect(x: 4, y: (h - leading.frame.height) / 2, width: 46, height: leading.frame.height)
        picture.frame = NSRect(x: 56, y: (h - imageSize.height) / 2, width: imageSize.width, height: imageSize.height)
        trailing.sizeToFit()
        let trailingWidth = min(trailing.frame.width + 4, 110)
        trailing.frame = NSRect(x: bounds.width - trailingWidth - 12, y: (h - 16) / 2, width: trailingWidth, height: 16)
        let x = picture.frame.maxX + 12
        let width = max(trailing.frame.minX - x - 8, 40)
        title.frame = NSRect(x: x, y: h / 2 - 18, width: width, height: 18)
        subtitle.frame = NSRect(x: x, y: h / 2 + 2, width: width, height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// 滚动时指针没动，系统不保证补发 mouseExited：按指针实际位置重算。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(syncHover), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc private func syncHover() {
        guard let window else { return }
        let inside = window.isKeyWindow && visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        if inside != hovering { hovering = inside }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (name, selector) in [("打开详情", #selector(openRow)), ("拷贝链接", #selector(copyLink)), ("在浏览器中打开", #selector(openInBrowser))] {
            menu.addItem(withTitle: name, action: selector, keyEquivalent: "").target = self
        }
        return menu
    }
    @objc private func openRow() { action() }
    @objc private func copyLink() { BangumiLink.copy(seasonID) }
    @objc private func openInBrowser() { NSWorkspace.shared.open(BangumiLink.url(seasonID)) }
}

enum BangumiLink {
    static func url(_ seasonID: Int64) -> URL { URL(string: "https://www.bilibili.com/bangumi/play/ss\(seasonID)")! }
    static func copy(_ seasonID: Int64) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url(seasonID).absoluteString, forType: .string)
    }
}
