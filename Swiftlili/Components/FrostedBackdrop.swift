import AppKit

/// macOS 26 以前的毛玻璃底，由 `Theme/Glass.swift` 和 `FloatingGlassView` 使用，页面里不要直接用。
final class FrostedBackdropView: NSView {
    private let effect = MaskedEffectView()
    /// nil = 完全圆角（圆 / 胶囊）。
    var cornerRadius: CGFloat? { didSet { if cornerRadius != oldValue { needsLayout = true } } }

    init(material: NSVisualEffectView.Material, cornerRadius: CGFloat?, appearance: NSAppearance? = nil) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        self.appearance = appearance
        wantsLayer = true
        effect.material = material
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        effect.frame = bounds
        effect.round(max(min(cornerRadius ?? .greatestFiniteMagnitude, min(bounds.width, bounds.height) / 2), 0))
    }

    /// 圆角用 `maskImage` 裁：macOS 12 上靠图层裁毛玻璃边缘不稳。
    private final class MaskedEffectView: NSVisualEffectView {
        private var masked: (CGSize, CGFloat) = (.zero, -1)

        func round(_ r: CGFloat) {
            let size = bounds.size
            guard size.width > 0, size.height > 0, (size, r) != masked else { return }
            masked = (size, r)
            maskImage = NSImage(size: size, flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
        }
    }
}
