import AppKit
import SwiftUI
import SwiftliliKit

/// 「更多视频」的卡片区：最多 12 张，整块是一个原生视图。
///
/// 不用 SwiftUI 的卡片：滚动时卡片不停从指针下面经过，每次悬停变化都会让整个视频页重新排版，会掉帧。
/// 这里悬停只动封面图层和标题颜色，整块也只有一个悬停追踪。
struct CreatorVideosGrid: NSViewRepresentable {
    let videos: [Video]
    let columns: Int
    let width: CGFloat
    let onMessage: (String) -> Void

    static let rowSpacing: CGFloat = 18

    static func itemWidth(columns: Int, width: CGFloat) -> CGFloat {
        floor((width - CreatorVideosSection.spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    @MainActor static func height(_ videos: [Video], columns: Int, width: CGFloat) -> CGFloat {
        let heights = rowHeights(videos, columns: columns, width: width)
        return heights.reduce(0, +) + rowSpacing * CGFloat(max(heights.count - 1, 0))
    }

    @MainActor static func rowHeights(_ videos: [Video], columns: Int, width: CGFloat) -> [CGFloat] {
        let item = itemWidth(columns: columns, width: width)
        return stride(from: 0, to: videos.count, by: columns).map { start in
            videos[start..<min(start + columns, videos.count)].map { CreatorVideoCard.height(title: $0.title, width: item) }.max() ?? 0
        }
    }

    func makeNSView(context: Context) -> CreatorVideosGridView { CreatorVideosGridView() }
    func updateNSView(_ view: CreatorVideosGridView, context: Context) {
        // 全屏时整块藏起来：卡片的标题提示和悬停否则会透过播放画面冒出来。
        view.isHidden = context.environment.isCoveredByPlayer
        view.update(self)
    }
}

final class CreatorVideosGridView: NSView {
    private var cards: [CreatorVideoCard] = []
    private var content: CreatorVideosGrid?
    private var hovered: CreatorVideoCard?
    private var pressed: CreatorVideoCard?
    private var showsHand = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ new: CreatorVideosGrid) {
        let old = content
        content = new
        guard old?.videos != new.videos || old?.width != new.width || old?.columns != new.columns else { return }
        while cards.count > new.videos.count { cards.removeLast().removeFromSuperview() }
        while cards.count < new.videos.count {
            let card = CreatorVideoCard()
            card.onPress = { [weak self, weak card] in if let card { self?.open(card) } }
            cards.append(card)
            addSubview(card)
        }
        let width = CreatorVideosGrid.itemWidth(columns: new.columns, width: new.width)
        // 卡片取整后剩下的零头分到间距里，左右两边都和播放器对齐。
        let step = (new.width - width) / CGFloat(max(new.columns - 1, 1))
        var y: CGFloat = 0
        for (row, height) in CreatorVideosGrid.rowHeights(new.videos, columns: new.columns, width: new.width).enumerated() {
            for index in (row * new.columns)..<min((row + 1) * new.columns, cards.count) {
                let column = index - row * new.columns
                cards[index].configure(new.videos[index])
                cards[index].frame = NSRect(x: (CGFloat(column) * step).rounded(), y: y, width: width, height: height)
            }
            y += height + CreatorVideosGrid.rowSpacing
        }
    }

    // MARK: 悬停

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling(#selector(pageScrolled))
        if window == nil { setHovered(nil) }
    }

    /// 滚动时指针没动，卡片在它下面换了。
    @objc private func pageScrolled() {
        guard isUnderPointer, let window else { return setHovered(nil) }
        #if DEBUG
        let point = NSView.debugPointer ?? window.mouseLocationOutsideOfEventStream
        #else
        let point = window.mouseLocationOutsideOfEventStream
        #endif
        setHovered(card(at: point))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let card = isPointerInside(event) ? card(at: event.locationInWindow) : nil
        setHovered(card)
        if card != nil { NSCursor.pointingHand.set() } else if showsHand { NSCursor.arrow.set() }
        showsHand = card != nil
    }
    override func mouseExited(with event: NSEvent) {
        setHovered(nil)
        if showsHand { NSCursor.arrow.set(); showsHand = false }
    }

    private func card(at windowPoint: NSPoint) -> CreatorVideoCard? {
        let point = convert(windowPoint, from: nil)
        return cards.first { $0.frame.contains(point) }
    }

    private func setHovered(_ card: CreatorVideoCard?) {
        guard card !== hovered else { return }
        hovered?.setHovered(false)
        hovered = card
        let settings = SettingsStore.shared
        if !settings.disableCardHover, !settings.reduceAnimations, !settings.lowPowerMode { card?.setHovered(true) }
    }

    // MARK: 点击与菜单

    override func mouseDown(with event: NSEvent) { pressed = card(at: event.locationInWindow) }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if let pressed, pressed === card(at: event.locationInWindow) { open(pressed) }
    }

    private func open(_ card: CreatorVideoCard) {
        guard let video = card.video else { return }
        AppState.shared.openVideo(video.id, cover: card.coverURL, aspect: video.aspect)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let card = card(at: event.locationInWindow), let video = card.video else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "打开", icon: .open) { [weak self, weak card] in if let card { self?.open(card) } })
        menu.addItem(ClosureMenuItem(title: "添加到稍后再看", icon: .watchLater) { [weak self] in self?.run { try await VideoActions.addToWatchLater(bvid: video.bvid) } })
        menu.addItem(ClosureMenuItem(title: "收藏到…", icon: .favorite) { FavoriteSheets.pick(bvid: video.bvid) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "复制视频链接", icon: .link) { [weak self] in self?.content?.onMessage(VideoActions.copyLink(bvid: video.bvid)) })
        return menu
    }

    private func run(_ action: @escaping () async throws -> String) {
        let report = content?.onMessage
        Task { @MainActor in
            do { report?(try await action()) } catch { report?(error.localizedDescription) }
        }
    }
}

/// 一张卡片：封面（右下角时长）+ 标题 + 「播放 · 时间」，全部是图层。
final class CreatorVideoCard: NSView {
    private static let titleFont = NSFont.systemFont(ofSize: 13)
    private static let metaFont = NSFont.systemFont(ofSize: 11)
    private static let durationFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let radius: CGFloat = 8
    private static let titleLine: CGFloat = 17
    private static let metaHeight: CGFloat = 15

    private(set) var video: Video?
    var onPress: () -> Void = {}
    var coverURL: URL? { video?.thumbnailURL.flatMap { URL(string: $0.absoluteString + "@480w_270h_1c.webp") } }

    private let coverGroup = CALayer()
    private let imageLayer = CALayer()
    private let scrim = CoverScrimLayer(radius: CreatorVideoCard.radius)
    private let edge = CALayer()
    private let durationLayer = CATextLayer(), titleLayer = CATextLayer(), metaLayer = CATextLayer()
    private var isHovered = false
    private var imageTask: Task<Void, Never>?

    static func height(title: String, width: CGFloat) -> CGFloat {
        ceil(width * 9 / 16) + 6 + titleHeight(title, width: width) + 5 + metaHeight
    }
    private static func titleHeight(_ title: String, width: CGFloat) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: titleFont]).width) > width ? titleLine * 2 : titleLine
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false       // macOS 14 以前会把放大的封面切成直边
        layerContentsRedrawPolicy = .never
        coverGroup.actions = noImplicitActions
        for l in [imageLayer, edge] { l.cornerRadius = Self.radius; l.cornerCurve = .continuous; l.actions = noImplicitActions }
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        edge.borderWidth = 0.5
        for (l, font) in [(durationLayer, Self.durationFont), (titleLayer, Self.titleFont), (metaLayer, Self.metaFont)] {
            l.font = font; l.fontSize = font.pointSize
            l.truncationMode = .end
            l.allowsFontSubpixelQuantization = true
            l.actions = noImplicitActions
        }
        titleLayer.isWrapped = true
        durationLayer.alignmentMode = .right
        durationLayer.foregroundColor = NSColor.white.cgColor
        for l in [imageLayer, scrim, edge, durationLayer] { coverGroup.addSublayer(l) }
        for l in [coverGroup, titleLayer, metaLayer] { layer?.addSublayer(l) }
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ new: Video) {
        guard new != video else { return }
        video = new
        toolTip = new.title
        titleLayer.string = new.title
        metaLayer.string = "\(new.views) · \(new.published)"
        durationLayer.string = new.duration
        needsLayout = true
        imageTask?.cancel()
        guard let url = coverURL else { return show(nil, animated: false) }
        let cached = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 480)
        show(cached, animated: false)
        guard cached == nil else { return }
        imageTask = Task { [weak self] in
            let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 480)
            guard !Task.isCancelled, let self, self.coverURL == url else { return }
            self.show(image, animated: true)
            self.showsInfo(true)
        }
    }

    /// 渐变和时长等图片出来（或确定失败）再显示，加载中只有灰块。
    private func showsInfo(_ on: Bool) { scrim.isHidden = !on; durationLayer.isHidden = !on }

    private func show(_ image: NSImage?, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade; fade.duration = 0.18
            imageLayer.add(fade, forKey: "fade")
        }
        imageLayer.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        scrim.tint(image?.luma)
        showsInfo(image != nil || coverURL == nil)
        CATransaction.commit()
    }

    func setHovered(_ on: Bool) {
        guard on != isHovered else { return }
        isHovered = on
        layer?.zPosition = on ? 1 : 0
        coverGroup.setCoverZoomed(on, animated: true)
        updateColors()
    }

    override func layout() {
        super.layout()
        guard let video else { return }
        let width = bounds.width, cover = ceil(width * 9 / 16)
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [durationLayer, titleLayer, metaLayer] { l.contentsScale = scale }
        // 放大时不能设 frame，用 bounds + 中心点。
        coverGroup.bounds = CGRect(x: 0, y: 0, width: width, height: cover)
        coverGroup.position = CGPoint(x: width / 2, y: cover / 2)
        imageLayer.frame = coverGroup.bounds
        edge.frame = coverGroup.bounds
        scrim.frame = CGRect(x: 0, y: cover - CoverStyle.scrimHeight, width: width, height: CoverStyle.scrimHeight)
        durationLayer.frame = CGRect(x: CoverStyle.inset, y: cover - 21, width: width - CoverStyle.inset * 2, height: 14)
        let title = Self.titleHeight(video.title, width: width)
        titleLayer.frame = CGRect(x: 0, y: cover + 6, width: width, height: title)
        metaLayer.frame = CGRect(x: 0, y: cover + 6 + title + 5, width: width, height: Self.metaHeight)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageLayer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            titleLayer.foregroundColor = (isHovered ? NSColor.controlAccentColor : NSColor.labelColor).cgColor
            metaLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { video.map { "\($0.title)，\($0.views)，\($0.published)，时长 \($0.duration)" } }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}
