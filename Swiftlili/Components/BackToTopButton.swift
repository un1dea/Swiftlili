import AppKit
import SwiftUI

/// 列表右下角的「回到顶部」悬浮按钮（HIG：Scroll views / Liquid Glass / Buttons / Motion）。
///
/// 设计要点：
/// - macOS 没有系统自带的回顶按钮，系统的做法是键盘（⌘↑ / Home）。所以按钮只是**补充**，同一个动作
///   也放进菜单栏「导航 › 回到顶部」（⌘↑），菜单栏要能找到每一个命令。
/// - 它是浮在内容之上的功能层控件：macOS 26 用 Liquid Glass（`NSGlassEffectView`），更早的系统用 `NSVisualEffectView`
///   材质；不上品牌色，保持单色，避免和封面抢眼。
/// - 只在离开顶部一屏半以上才出现，淡入淡出；到顶部就收起，不常驻占位。
/// - 36pt 的圆形点击区（≥ 28pt 的桌面最小尺寸），有悬停提示和 VoiceOver 标签；
///   滚动用缓动动画，开了「减少动态效果」就直接跳。
@MainActor
final class BackToTopButton: NSObject {
    private weak var scrollView: NSScrollView?
    private let container: NSView
    private let button = NSButton()
    private var isShown = false
    private let size: CGFloat = 36
    private let margin: CGFloat = 20

    init(scrollView: NSScrollView) {
        self.scrollView = scrollView
        button.isBordered = false
        button.imagePosition = .imageOnly
        let symbol = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "回到顶部")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        button.image = symbol
        button.contentTintColor = .labelColor
        button.toolTip = "回到顶部（⌘↑）"
        button.setAccessibilityLabel("回到顶部")
        button.frame = NSRect(x: 0, y: 0, width: size, height: size)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
            glass.cornerRadius = size / 2
            glass.contentView = button
            container = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
            effect.material = .menu
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = size / 2
            effect.layer?.borderWidth = 0.5
            effect.layer?.borderColor = NSColor.separatorColor.cgColor
            effect.layer?.masksToBounds = true
            effect.addSubview(button)
            container = effect
        }
        super.init()
        button.target = self
        button.action = #selector(scrollToTop)
        container.alphaValue = 0
        container.isHidden = true
        container.autoresizingMask = [.minXMargin, .maxYMargin]       // 固定在右下角
        scrollView.addSubview(container)
        place()
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.frameDidChangeNotification, object: scrollView)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 右下角；右边让出滚动条（约 15pt）。
    private func place() {
        guard let scrollView else { return }
        let b = scrollView.bounds
        let y = scrollView.isFlipped ? b.maxY - size - margin : margin
        container.autoresizingMask = scrollView.isFlipped ? [.minXMargin, .minYMargin] : [.minXMargin, .maxYMargin]
        container.frame = NSRect(x: b.maxX - size - margin - 12, y: y, width: size, height: size)
    }

    @objc private func boundsChanged() {
        guard let scrollView else { return }
        place()
        let y = scrollView.contentView.bounds.origin.y + scrollView.contentInsets.top
        setShown(y > scrollView.contentView.bounds.height * 1.5)
    }

    private func setShown(_ show: Bool) {
        guard show != isShown else { return }
        isShown = show
        if show { container.isHidden = false }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0 : 0.18
            container.animator().alphaValue = show ? 1 : 0
        } completionHandler: { [weak self] in
            guard let self, !self.isShown else { return }
            self.container.isHidden = true
        }
    }

    @objc private func scrollToTop() { Self.scrollToTop(scrollView) }

    static func scrollToTop(_ scrollView: NSScrollView?) {
        guard let scrollView else { return }
        let target = NSPoint(x: 0, y: -scrollView.contentInsets.top)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduce {
            scrollView.contentView.scroll(to: target)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            return
        }
        // 距离越远动画越长（0.25–0.6 秒），避免几万像素的列表瞬间闪过去。
        let distance = abs(scrollView.contentView.bounds.origin.y - target.y)
        let duration = min(0.6, max(0.25, Double(distance) / 30000 + 0.25))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scrollView.contentView.animator().setBoundsOrigin(target)
        } completionHandler: {
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    /// 菜单栏「回到顶部」：滚动窗口里面积最大的滚动视图（内容区的主列表）。
    static func scrollMainListToTop(in window: NSWindow?) {
        var best: (NSScrollView, CGFloat)?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, s.documentView != nil, !s.isHidden {
                let area = s.bounds.width * s.bounds.height
                if best == nil || area > best!.1 { best = (s, area) }
            }
            v.subviews.forEach(walk)
        }
        if let content = window?.contentView { walk(content) }
        scrollToTop(best?.0)
    }
}

/// 给 SwiftUI 的 `ScrollView`（macOS 上由 `NSScrollView` 承载）加上同样的回顶按钮：作为 `.background` 放进滚动内容里即可。
struct BackToTopAttacher: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        private var button: BackToTopButton?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, button == nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.enclosingScrollView else { return }
                self.button = BackToTopButton(scrollView: scroll)
            }
        }
    }
}

extension View {
    func backToTopButton() -> some View { background(BackToTopAttacher()) }
}
