import AppKit
import SwiftliliKit

struct SearchUserRow: Identifiable, Equatable {
    let user: SearchUser
    var id: Int64 { user.mid }
    static func == (a: Self, b: Self) -> Bool {
        a.user.mid == b.user.mid && a.user.uname == b.user.uname && a.user.usign == b.user.usign
            && a.user.upic == b.user.upic && a.user.fans == b.user.fans && a.user.videos == b.user.videos
            && a.user.verify == b.user.verify && a.user.liveRoomID == b.user.liveRoomID && a.user.recent == b.user.recent
    }
}

private func secureURL(_ raw: String, suffix: String = "") -> URL? {
    let full = raw.hasPrefix("//") ? "https:\(raw)" : raw.replacingOccurrences(of: "http://", with: "https://")
    return URL(string: full + suffix)
}

/// UP 主搜索结果的一行：左边是头像和资料，右边是最近几条投稿（放得下几条显示几条），行间一条细线。
/// 点投稿打开视频，点其它地方进主页。
final class SearchUserRowView: RowCellView, RowListCell {
    private static let padding: CGFloat = 12
    private static let avatarSize: CGFloat = 56
    private static let textX = padding + avatarSize + 12
    private static let spacing: CGFloat = 12

    private let avatar = CALayer()
    private let liveRing = CALayer()
    private let liveTag = CoverTagLayer()
    private let liveText = CATextLayer()
    private let name = CATextLayer(), stats = CATextLayer(), sign = CATextLayer()
    private let seal = CALayer()
    private let separator = CALayer()
    private var cards: [SearchVideoCard] = []
    private var user: SearchUser?
    private var avatarURL: URL?
    private var imageTask: Task<Void, Never>?
    private weak var hoveredCard: SearchVideoCard?
    private var pressed: SearchVideoCard?

    /// 右边的投稿是固定的几列，只由列表宽度决定：每一行的封面一样大、左边对齐，不足几条就空着后面几列。
    /// 左边资料至少留 240，封面窄于 150 就少一列。
    private static func columns(width: CGFloat) -> (count: Int, width: CGFloat) {
        for n in stride(from: 3, to: 0, by: -1) {
            let free = width - textX - 240 - 24 - padding - CGFloat(n - 1) * spacing
            let each = min(floor(free / CGFloat(n)), 200)
            if each >= 150 { return (n, each) }
        }
        return (0, 0)
    }

    static func height(videoWidth: CGFloat) -> CGFloat {
        videoWidth > 0 ? SearchVideoCard.height(width: videoWidth) + 32 : 108
    }

    static func height(of item: SearchUserRow, width: CGFloat) -> CGFloat {
        height(videoWidth: item.user.recent.isEmpty ? 0 : columns(width: width).width)
    }

    required init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        avatar.cornerRadius = Self.avatarSize / 2
        avatar.masksToBounds = true
        avatar.contentsGravity = .resizeAspectFill
        liveRing.cornerRadius = Self.avatarSize / 2 + 3
        liveRing.borderWidth = 2
        liveRing.borderColor = CoverStyle.accentTag.cgColor
        liveTag.backgroundColor = CoverStyle.accentTag.cgColor
        liveText.string = "直播中"
        for (text, font) in [(name, NSFont.systemFont(ofSize: 15, weight: .semibold)), (stats, .systemFont(ofSize: 12)),
                             (sign, .systemFont(ofSize: 12)), (liveText, .systemFont(ofSize: 10, weight: .semibold))] {
            text.font = font
            text.fontSize = font.pointSize
            text.truncationMode = .end
            text.allowsFontSubpixelQuantization = true
        }
        liveText.alignmentMode = .center
        liveText.foregroundColor = NSColor.white.cgColor
        sign.isWrapped = true
        seal.contentsGravity = .resizeAspect
        for l in [separator, liveRing, avatar, name, seal, stats, sign, liveTag, liveText] {
            l.actions = noImplicitActions
            layer?.addSublayer(l)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: SearchUserRow) {
        let user = item.user
        self.user = user
        name.string = user.uname
        stats.string = "\(Formatters.count(user.fans ?? 0)) 粉丝 · \(Formatters.count(user.videos ?? 0)) 个视频"
        // 有认证就写认证，没有写简介；都没有就空着，不写「暂无简介」。
        // 简介里常有换行，按一段排，否则会露出半行。
        sign.string = (user.verify.isEmpty ? (user.usign ?? "") : user.verify).split(whereSeparator: \.isNewline).joined(separator: " ")
        seal.isHidden = user.verify.isEmpty
        for l in [liveRing, liveTag, liveText] as [CALayer] { l.isHidden = user.liveRoomID == nil }
        setAccessibilityLabel([user.uname, stats.string as? String ?? "", sign.string as? String ?? ""].joined(separator: "，"))
        while cards.count < min(user.recent.count, 3) {
            let card = SearchVideoCard()
            cards.append(card)
            addSubview(card)
        }
        for (index, card) in cards.enumerated() where index < user.recent.count { card.configure(user.recent[index]) }
        setAccessibilityCustomActions(user.recent.prefix(3).map { video in
            NSAccessibilityCustomAction(name: "播放 \(video.title)") { [weak self] in self?.open(video); return true }
        })
        loadAvatar(secureURL(user.upic))
        updateColors()
        needsLayout = true
    }

    private func loadAvatar(_ url: URL?) {
        guard url != avatarURL else { return }
        imageTask?.cancel()
        avatarURL = url
        func show(_ image: NSImage?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            avatar.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            CATransaction.commit()
        }
        let cached = url.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 128) }
        show(cached)
        guard let url, cached == nil else { return }
        imageTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 128),
                  !Task.isCancelled, let self, self.avatarURL == url else { return }
            show(image)
        }
    }

    override func recycle() {
        super.recycle()
        imageTask?.cancel()
        avatarURL = nil
        avatar.contents = nil
        hover(nil)
        cards.forEach { $0.recycle() }
    }

    override func layout() {
        super.layout()
        guard let user else { return }
        let fit = Self.columns(width: bounds.width)
        let shown = min(fit.count, user.recent.count)
        let block = CGFloat(fit.count) * fit.width + CGFloat(max(fit.count - 1, 0)) * Self.spacing
        let videosX = bounds.width - Self.padding - block
        // 一条投稿都没有的行，资料可以用整行。
        let infoWidth = max((shown > 0 ? videosX - 24 : bounds.width - Self.padding) - Self.textX, 0)
        let scale = window?.backingScaleFactor ?? 2
        for (index, card) in cards.enumerated() {
            card.isHidden = index >= shown
            guard index < shown else { continue }
            card.frame = NSRect(x: videosX + CGFloat(index) * (fit.width + Self.spacing), y: 16,
                                width: fit.width, height: SearchVideoCard.height(width: fit.width))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [name, stats, sign, liveText, seal] as [CALayer] { l.contentsScale = scale }
        avatar.frame = CGRect(x: Self.padding, y: 16, width: Self.avatarSize, height: Self.avatarSize)
        liveRing.frame = avatar.frame.insetBy(dx: -3, dy: -3)
        liveTag.frame = CGRect(x: avatar.frame.midX - 22, y: avatar.frame.maxY - 8, width: 44, height: 16)
        liveText.frame = liveTag.frame.offsetBy(dx: 0, dy: 1.5)
        name.frame = CGRect(x: Self.textX, y: 18, width: infoWidth, height: 20)
        stats.frame = CGRect(x: Self.textX, y: 42, width: infoWidth, height: 16)
        let indent: CGFloat = seal.isHidden ? 0 : 17
        seal.frame = CGRect(x: Self.textX, y: 64, width: 13, height: 13)
        sign.frame = CGRect(x: Self.textX + indent, y: 63, width: max(infoWidth - indent, 0), height: 33)
        let hairline = 1 / scale
        separator.frame = CGRect(x: Self.textX, y: bounds.height - hairline, width: max(bounds.width - Self.textX - Self.padding, 0), height: hairline)
        CATransaction.commit()
    }

    // MARK: 悬停与点击

    private func card(at windowPoint: NSPoint) -> SearchVideoCard? {
        let point = convert(windowPoint, from: nil)
        return cards.first { !$0.isHidden && $0.frame.contains(point) }
    }

    private func hover(_ card: SearchVideoCard?) {
        guard card !== hoveredCard else { return }
        hoveredCard?.setHovered(false)
        hoveredCard = card
        let settings = SettingsStore.shared
        card?.setHovered(true, zooms: !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(hovering ? card(at: event.locationInWindow) : nil)
    }
    override func hoverChanged() {
        if !hovering { hover(nil) }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        pressed = card(at: event.locationInWindow)
        super.mouseDown(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let target = card(at: event.locationInWindow) else { return super.mouseUp(with: event) }
        if target === pressed, let video = target.video { open(video) }
    }

    private func open(_ video: SearchUserVideo) {
        AppState.shared.openVideo(video.bvid, cover: secureURL(video.cover, suffix: "@480w_270h_1c.webp"))
    }

    // MARK: 颜色

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateColors() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }

    private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.05 : 0).cgColor
            avatar.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            name.foregroundColor = NSColor.labelColor.cgColor
            stats.foregroundColor = NSColor.secondaryLabelColor.cgColor
            sign.foregroundColor = NSColor.secondaryLabelColor.cgColor
            separator.backgroundColor = NSColor.separatorColor.cgColor
            // 个人认证黄色、机构认证蓝色，和 B 站一致。
            let color: NSColor = user?.verifyType == 1 ? .systemBlue : .systemOrange
            let symbol = NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: "认证")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular).applying(.init(paletteColors: [.white, color])))
            seal.contents = symbol?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        CATransaction.commit()
    }
}

/// 行里的一条投稿：封面（左下播放数、右下时长）+ 两行标题，全部是图层；悬停只放大封面、标题变粉。
private final class SearchVideoCard: NSView {
    private static let radius: CGFloat = 8
    static func height(width: CGFloat) -> CGFloat { ceil(width * 9 / 16) + 6 + 32 }

    private(set) var video: SearchUserVideo?
    private let coverGroup = CALayer()
    private let picture = CALayer()
    private let scrim = CoverScrimLayer(radius: SearchVideoCard.radius)
    private let edge = CALayer()
    private let play = CATextLayer(), duration = CATextLayer(), title = CATextLayer()
    private var isHovered = false
    private var imageTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        coverGroup.actions = noImplicitActions
        for l in [picture, edge] { l.cornerRadius = Self.radius; l.cornerCurve = .continuous }
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        edge.borderWidth = 0.5
        for (text, font) in [(play, NSFont.systemFont(ofSize: 11, weight: .semibold)),
                             (duration, .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)),
                             (title, .systemFont(ofSize: 12))] {
            text.font = font
            text.fontSize = font.pointSize
            text.truncationMode = .end
            text.allowsFontSubpixelQuantization = true
            text.actions = noImplicitActions
        }
        play.foregroundColor = NSColor.white.cgColor
        duration.foregroundColor = NSColor.white.cgColor
        duration.alignmentMode = .right
        title.isWrapped = true
        for l in [picture, scrim, edge, play, duration] as [CALayer] { l.actions = noImplicitActions; coverGroup.addSublayer(l) }
        layer?.addSublayer(coverGroup)
        layer?.addSublayer(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ new: SearchUserVideo) {
        video = new
        title.string = Formatters.plainTitle(new.title)
        play.string = new.play.map { "▶ \(Formatters.count($0))" } ?? ""
        duration.string = new.duration
        needsLayout = true
        updateColors()
        imageTask?.cancel()
        guard let url = secureURL(new.cover, suffix: "@480w_270h_1c.webp") else { return show(nil) }
        let cached = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 480)
        show(cached)
        guard cached == nil else { return }
        imageTask = Task { [weak self] in
            let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 480)
            guard !Task.isCancelled, let self, self.video?.bvid == new.bvid else { return }
            self.show(image)
        }
    }

    /// 渐变和白字等图片出来再显示，加载中只有灰块。
    private func show(_ image: NSImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        scrim.tint(image?.luma)
        for l in [scrim, play, duration] as [CALayer] { l.isHidden = image == nil }
        CATransaction.commit()
    }

    func recycle() {
        imageTask?.cancel()
        setHovered(false)
    }

    func setHovered(_ on: Bool, zooms: Bool = true) {
        isHovered = on
        coverGroup.setCoverZoomed(on && zooms, animated: true)
        updateColors()
    }

    override func layout() {
        super.layout()
        let width = bounds.width, cover = ceil(width * 9 / 16)
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [play, duration, title] { l.contentsScale = scale }
        coverGroup.bounds = CGRect(x: 0, y: 0, width: width, height: cover)
        coverGroup.position = CGPoint(x: width / 2, y: cover / 2)
        picture.frame = coverGroup.bounds
        edge.frame = coverGroup.bounds
        scrim.frame = CGRect(x: 0, y: cover - CoverStyle.scrimHeight, width: width, height: CoverStyle.scrimHeight)
        play.frame = CGRect(x: 8, y: cover - 20, width: width / 2, height: 14)
        duration.frame = CGRect(x: width / 2, y: cover - 20, width: width / 2 - 8, height: 14)
        title.frame = CGRect(x: 0, y: cover + 6, width: width, height: 32)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            picture.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            title.foregroundColor = (isHovered ? NSColor.controlAccentColor : NSColor.labelColor).cgColor
        }
        CATransaction.commit()
    }
}
