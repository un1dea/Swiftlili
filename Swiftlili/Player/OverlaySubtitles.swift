import AppKit
import AVFoundation
import MediaAccessibility
import SwiftliliKit

/// App 自己画的外挂字幕。**只用于不经 master 播放的流**（`LocalHLSBridge.carriesSubtitles` 为否，见 `AVPlayerCore.attach`）：
/// 那条路带不了字幕轨，系统没有东西可画。其它视频一律由系统显示，用了这个会重复。
/// 只在这种视频有字幕时才创建，换视频时 `invalidate()`。
@MainActor
final class OverlaySubtitles {
    let files: [SubtitleFile]
    private let player: AVPlayer
    private let isPiPActive: () -> Bool
    private let view = OverlaySubtitleView()
    private var cues: [SubtitleCue] = []
    private var timeObserver: Any?
    private var styleObserver: NSObjectProtocol?

    init(files: [SubtitleFile], player: AVPlayer, surface: AVPlayerSurfaceView, isPiPActive: @escaping () -> Bool) {
        self.files = files
        self.player = player
        self.isPiPActive = isPiPActive
        // 放在画布里：全屏、小窗、飞行动画都跟着画面走。
        view.frame = surface.bounds
        view.autoresizingMask = [.width, .height]
        surface.addSubview(view)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        styleObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.view.reloadStyle() }
        }
    }

    /// `nil` = 关闭。
    func select(_ index: Int?) {
        cues = index.flatMap { files.indices.contains($0) ? files[$0].cues : nil } ?? []
        refresh()
    }

    /// 画中画时画面不在这里，字幕也不显示。
    func refresh() {
        let time = player.currentTime().seconds
        view.text = isPiPActive() || !time.isFinite ? "" : cues.text(at: time)
    }

    func invalidate() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
        timeObserver = nil; styleObserver = nil
        view.removeFromSuperview()
    }
}

/// 字幕文字。字体、颜色、大小、底色跟随「系统设置 → 辅助功能 → 字幕」，和系统画的一致。
private final class OverlaySubtitleView: NSView {
    private struct Style {
        var font: CTFontDescriptor
        var scale: CGFloat
        var color: NSColor, background: NSColor, window: NSColor
        var edge: MACaptionAppearanceTextEdgeStyle

        static var current: Style {
            func color(_ c: Unmanaged<CGColor>, _ opacity: CGFloat) -> NSColor {
                (NSColor(cgColor: c.takeRetainedValue()) ?? .white).withAlphaComponent(opacity)
            }
            let d = MACaptionAppearanceDomain.user
            return Style(font: MACaptionAppearanceCopyFontDescriptorForStyle(d, nil, .default).takeRetainedValue(),
                         scale: MACaptionAppearanceGetRelativeCharacterSize(d, nil),
                         color: color(MACaptionAppearanceCopyForegroundColor(d, nil), MACaptionAppearanceGetForegroundOpacity(d, nil)),
                         background: color(MACaptionAppearanceCopyBackgroundColor(d, nil), MACaptionAppearanceGetBackgroundOpacity(d, nil)),
                         window: color(MACaptionAppearanceCopyWindowColor(d, nil), MACaptionAppearanceGetWindowOpacity(d, nil)),
                         edge: MACaptionAppearanceGetTextEdgeStyle(d, nil))
        }
    }

    private var style = Style.current
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    func reloadStyle() { style = .current; needsDisplay = true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.zPosition = 1          // 画中画返回后，系统会把画面重新放进来，字幕要一直在它上面
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let playerLayer = superview?.layer as? AVPlayerLayer else { return }
        var video = playerLayer.videoRect.intersection(bounds)
        if video.isNull || video.isEmpty { video = bounds }
        // 字号、底边距、底框留白和圆角都是量系统画出来的字幕得到的比例。
        let size = min(video.width, video.height) * 0.031 * style.scale
        guard size > 1 else { return }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [
            .font: CTFontCreateWithFontDescriptor(style.font, size, nil) as NSFont,
            .foregroundColor: style.color, .paragraphStyle: paragraph,
        ]
        if style.edge == .dropShadow || style.edge == .raised || style.edge == .uniform {
            let shadow = NSShadow()
            shadow.shadowColor = .black
            shadow.shadowBlurRadius = size * 0.08
            shadow.shadowOffset = style.edge == .uniform ? .zero : NSSize(width: size * 0.04, height: -size * 0.04)
            attributes[.shadow] = shadow
        }
        let storage = NSTextStorage(string: text, attributes: attributes)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: video.width * 0.9, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for: container)
        let height = layout.usedRect(for: container).height
        let origin = NSPoint(x: video.midX - container.size.width / 2, y: video.maxY - video.height * 0.05 - size * 0.03 - height)

        var lines: [NSRect] = []
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            lines.append(used.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -size * 0.25, dy: 0))
        }
        if style.window.alphaComponent > 0, let first = lines.first {
            style.window.setFill()
            let box = lines.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -size * 0.15, dy: -size * 0.03)
            NSBezierPath(roundedRect: box, xRadius: size * 0.18, yRadius: size * 0.18).fill()
        }
        style.background.setFill()
        for line in lines { NSBezierPath(rect: line).fill() }
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}
