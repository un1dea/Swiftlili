import AppKit
import SwiftUI
import SwiftliliKit

/// 粉丝列表：`NSCollectionView`（自适应多列、单元格复用），单元格纯 AppKit。
struct FansList: NSViewRepresentable {
    var fans: [FanUser]
    var total: Int
    var following: Set<Int64>
    var busy: Set<Int64>
    /// 翻页加载中：在末尾追加几行骨架。
    var isLoadingMore = false
    var open: (Int64) -> Void
    var setFollow: (Int64, Bool) -> Void
    var onNearEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> VideoGridScrollView {
        context.coordinator.update(self)
        return context.coordinator.scrollView
    }

    func updateNSView(_ nsView: VideoGridScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject {
        let scrollView = VideoGridScrollView()
        private let collectionView = NSCollectionView()
        private var dataSource: NSCollectionViewDiffableDataSource<Int, Int64>!
        private var byID: [Int64: FanUser] = [:]
        private var ids: [Int64] = []
        private var showsSkeleton = false
        /// 骨架行用负数 id，不会和 UID 冲突。
        private static let skeletonIDs: [Int64] = [-1, -2, -3, -4]
        private var parent: FansList?

        private static let itemID = NSUserInterfaceItemIdentifier("FanItem")
        private static let headerID = NSUserInterfaceItemIdentifier("FanHeader")
        private static let headerKind = "FanHeaderKind"

        override init() {
            super.init()
            collectionView.collectionViewLayout = Self.layout()
            collectionView.isSelectable = false
            collectionView.backgroundColors = [.clear]
            collectionView.register(FanItem.self, forItemWithIdentifier: Self.itemID)
            collectionView.register(FanHeader.self, forSupplementaryViewOfKind: Self.headerKind, withIdentifier: Self.headerID)
            dataSource = NSCollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] view, path, id in
                let item = view.makeItem(withIdentifier: Self.itemID, for: path)
                if let self, let cell = item as? FanItem { self.configure(cell, id) }
                return item
            }
            dataSource.supplementaryViewProvider = { [weak self] view, kind, path in
                let header = view.makeSupplementaryView(ofKind: kind, withIdentifier: Self.headerID, for: path) as! FanHeader
                header.total = self?.parent?.total ?? 0
                return header
            }
            scrollView.documentView = collectionView
            scrollView.drawsBackground = false
            scrollView.hasVerticalScroller = true
            scrollView.autohidesScrollers = true
            if #unavailable(macOS 26.0) { scrollView.automaticallyAdjustsContentInsets = false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }

        /// 列数随宽度变化：每列至少 300pt。
        private static func layout() -> NSCollectionViewLayout {
            NSCollectionViewCompositionalLayout { _, environment in
                let width = environment.container.effectiveContentSize.width - 28
                let columns = max(1, Int((width + 12) / 312))
                let item = NSCollectionLayoutItem(layoutSize: .init(
                    widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(
                    widthDimension: .fractionalWidth(1), heightDimension: .absolute(64)), subitem: item, count: columns)
                group.interItemSpacing = .fixed(12)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 4
                section.contentInsets = .init(top: 4, leading: 14, bottom: 40, trailing: 14)
                section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(30)),
                    elementKind: headerKind, alignment: .top)]
                return section
            }
        }

        func update(_ new: FansList) {
            parent = new
            byID = Dictionary(new.fans.map { ($0.mid, $0) }, uniquingKeysWith: { a, _ in a })
            let newIDs = new.fans.map(\.mid)
            if newIDs != ids || new.isLoadingMore != showsSkeleton {
                ids = newIDs
                showsSkeleton = new.isLoadingMore
                var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIDs + (showsSkeleton ? Self.skeletonIDs : []))
                // 时长 0 的增量更新：已有单元格不重建（`animatingDifferences: false` 在 AppKit 里等于 reloadData）。
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    dataSource.apply(snapshot, animatingDifferences: true)
                }
            }
            for path in collectionView.indexPathsForVisibleItems() {
                if let id = dataSource.itemIdentifier(for: path), let cell = collectionView.item(at: path) as? FanItem {
                    configure(cell, id)
                }
            }
            for view in collectionView.visibleSupplementaryViews(ofKind: Self.headerKind) {
                (view as? FanHeader)?.total = new.total
            }
        }

        private func configure(_ cell: FanItem, _ id: Int64) {
            guard id > 0 else { cell.row.configureSkeleton(); return }
            guard let fan = byID[id], let parent else { return }
            cell.row.configure(fan, isFollowing: parent.following.contains(id), isBusy: parent.busy.contains(id))
            cell.row.open = { [weak self] in self?.parent?.open(id) }
            cell.row.setFollow = { [weak self] in self?.parent?.setFollow(id, $0) }
        }

        @objc private func scrolled() {
            let clip = scrollView.contentView.bounds
            guard !ids.isEmpty, clip.maxY > collectionView.frame.height - 400 else { return }
            parent?.onNearEnd()
        }
    }
}

private final class FanHeader: NSView, NSCollectionViewElement {
    private let label = NSTextField(labelWithString: "")
    var total = 0 { didSet { label.stringValue = total > 0 ? "共 \(total) 位粉丝" : "" } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 12)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 20), height: 16)
    }
}

private final class FanItem: NSCollectionViewItem {
    let row = FanRowView()
    override func loadView() { view = row }
    override func prepareForReuse() { super.prepareForReuse(); row.reset() }
}

private final class FanRowView: NSView {
    var open: () -> Void = {}
    var setFollow: (Bool) -> Void = { _ in }

    private let avatar = NSView()
    private let name = NSTextField(labelWithString: "")
    private let sign = NSTextField(labelWithString: "")
    private let followButton = PillNSButton(title: "回关")
    private let followedMenu = PillNSButton(title: "已互粉")
    private var avatarURL: URL?
    private var imageTask: Task<Void, Never>?
    private var isVIP = false
    private var hovering = false { didSet { needsDisplay = true } }
    private var isSkeleton = false
    private let skeletonBars = [CALayer(), CALayer()]

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 22
        avatar.layer?.masksToBounds = true
        avatar.layer?.contentsGravity = .resizeAspectFill
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        sign.font = .systemFont(ofSize: 11)
        sign.textColor = .secondaryLabelColor
        for label in [name, sign] { label.lineBreakMode = .byTruncatingTail }
        followButton.target = self
        followButton.action = #selector(follow)
        let menu = NSMenu()
        menu.addItem(withTitle: "取消关注", action: #selector(unfollow), keyEquivalent: "").target = self
        followedMenu.pullDownMenu = menu
        [avatar, name, sign, followButton, followedMenu].forEach(addSubview)
        for bar in skeletonBars { bar.cornerRadius = 5; bar.isHidden = true; layer?.addSublayer(bar) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func configureSkeleton() {
        reset()
        setSkeleton(true)
        setAccessibilityLabel(nil)
        needsLayout = true
        needsDisplay = true
    }

    private func setSkeleton(_ on: Bool) {
        isSkeleton = on
        name.isHidden = on
        for bar in skeletonBars { bar.isHidden = !on }
        if on { for view in [sign, followButton, followedMenu] as [NSView] { view.isHidden = true } }
    }

    func configure(_ fan: FanUser, isFollowing: Bool, isBusy: Bool) {
        setSkeleton(false)
        name.stringValue = fan.uname
        sign.stringValue = fan.sign
        isVIP = fan.vip?.vipStatus == 1
        name.textColor = isVIP ? NSColor(AppTheme.accent) : .labelColor
        followButton.isHidden = isFollowing
        followedMenu.isHidden = !isFollowing
        followButton.isEnabled = !isBusy
        followedMenu.isEnabled = !isBusy
        setAccessibilityLabel(fan.uname)
        let face = fan.face.hasPrefix("//") ? "https:\(fan.face)" : fan.face.replacingOccurrences(of: "http://", with: "https://")
        loadAvatar(URL(string: face))
        needsLayout = true
    }

    private func loadAvatar(_ url: URL?) {
        guard url != avatarURL else { return }
        avatarURL = url
        imageTask?.cancel()
        guard let url else { avatar.layer?.contents = nil; return }
        if let image = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 96) {
            avatar.layer?.contents = image
            return
        }
        avatar.layer?.contents = nil
        imageTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 96),
                  !Task.isCancelled, let self, self.avatarURL == url else { return }
            self.avatar.layer?.contents = image
        }
    }

    func reset() {
        imageTask?.cancel()
        avatarURL = nil
        avatar.layer?.contents = nil
        hovering = false
    }

    override func layout() {
        super.layout()
        avatar.frame = NSRect(x: 10, y: (bounds.height - 44) / 2, width: 44, height: 44)
        if isSkeleton {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            skeletonBars[0].frame = CGRect(x: 66, y: bounds.midY - 14, width: 100, height: 12)
            skeletonBars[1].frame = CGRect(x: 66, y: bounds.midY + 5, width: 150, height: 10)
            CATransaction.commit()
            return
        }
        let button: NSView = followButton.isHidden ? followedMenu : followButton
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.width - size.width - 10, y: (bounds.height - size.height) / 2,
                              width: size.width, height: size.height)
        let x: CGFloat = 66, width = max(0, button.frame.minX - x - 10)
        // 没写简介就只让昵称居中，不放占位句子。
        let hasSign = !sign.stringValue.isEmpty
        sign.isHidden = !hasSign
        name.frame = NSRect(x: x, y: hasSign ? bounds.midY - 17 : bounds.midY - 8, width: width, height: 17)
        sign.frame = NSRect(x: x, y: bounds.midY + 2, width: width, height: 15)
    }

    override func updateLayer() {
        layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : NSColor.clear.cgColor
        avatar.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        for bar in skeletonBars { bar.backgroundColor = NSColor.quaternaryLabelColor.cgColor }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let inside = !isSkeleton && isPointerInside(event)
        if inside != hovering { hovering = inside }
    }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling(#selector(syncHover))
    }
    @objc private func syncHover() {
        let inside = !isSkeleton && isUnderPointer
        if inside != hovering { hovering = inside }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if !isSkeleton, bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityPerformPress() -> Bool { open(); return true }

    @objc private func follow() { setFollow(true) }
    @objc private func unfollow() { setFollow(false) }
}
