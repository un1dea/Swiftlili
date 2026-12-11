import AppKit

/// 浮在内容上方的功能层表面（提示条、播放控制条、迷你播放器等）。
///
/// macOS 26+ 用系统的 Liquid Glass（`NSGlassEffectView`），更早的系统降级为 `NSVisualEffectView`
/// 材质。只用于**浮动的功能层**，不要拿它做内容层的卡片或列表行 ——
/// `liquid-glass.md › Where the material belongs`。「降低透明度」「提高对比度」由系统材质自己处理。
final class FloatingGlassView: NSView {
    /// 往这里放内容。
    let contentView = NSView()
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        installBackground()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func installBackground() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = contentView
            glass.frame = bounds
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.frame = bounds
            effect.autoresizingMask = [.width, .height]
            contentView.frame = effect.bounds
            contentView.autoresizingMask = [.width, .height]
            effect.addSubview(contentView)
            addSubview(effect)
        }
    }
}

/// 底部居中的短暂提示。反馈放在界面里，而不是弹窗（`feedback.md`）。
final class ToastView: NSView {
    private let glass = FloatingGlassView(cornerRadius: 17)
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        glass.contentView.addSubview(label)
        addSubview(glass)
        alphaValue = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, in container: NSView) {
        if superview !== container { container.addSubview(self) }
        label.stringValue = text
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 32, height: 34)
        glass.frame = NSRect(origin: .zero, size: size)
        label.frame = NSRect(x: 16, y: (size.height - label.frame.height) / 2,
                             width: label.frame.width, height: label.frame.height)
        frame = NSRect(x: (container.bounds.width - size.width) / 2, y: 28, width: size.width, height: size.height)
        autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        isHidden = false
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text])
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self?.animator().alphaValue = 0 },
                                                 completionHandler: { self?.isHidden = true })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }
}
