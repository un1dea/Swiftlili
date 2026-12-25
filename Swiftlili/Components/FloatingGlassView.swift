import AppKit

/// 浮在内容上方的功能层表面（提示条、播放控制条、迷你播放器等）。
///
/// 用液态玻璃、毛玻璃还是纯色由 `GlassStyle` 决定。只用于**浮动的功能层**，不要拿它做内容层的卡片或列表行 ——
/// `liquid-glass.md › Where the material belongs`。「降低透明度」「提高对比度」由系统材质自己处理。
final class FloatingGlassView: NSView {
    /// 往这里放内容。
    let contentView = NSView()
    private var backdrop: NSView?
    private let cornerRadius: CGFloat
    private let edge = CALayer()
    private let underlay = CALayer()
    private let underlaid: Bool
    /// - underlaid: 有文字的面板传 true（薄垫一层底）；按钮传 false，用纯玻璃。
    init(cornerRadius: CGFloat, underlaid: Bool = true) {
        self.cornerRadius = cornerRadius
        self.underlaid = underlaid
        super.init(frame: .zero)
        installBackground()
        contentView.wantsLayer = true
        for layer in [underlay, edge] { layer.cornerRadius = cornerRadius }
        underlay.zPosition = -1
        underlay.actions = ["backgroundColor": NSNull()]
        contentView.layer?.addSublayer(underlay)
        updateColors()
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged), name: GlassPreference.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func styleChanged() {
        installBackground()
        updateColors()
        needsLayout = true
    }

    private func installBackground() {
        if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView { glass.contentView = nil }
        backdrop?.removeFromSuperview()
        contentView.removeFromSuperview()
        wantsLayer = true
        let style = GlassStyle.current
        if style == .liquid, #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = contentView
            backdrop = glass
        } else {
            let view: NSView
            if style == .solid {
                view = SolidFillView(frame: bounds)
                view.layer?.cornerRadius = cornerRadius
                view.layer?.cornerCurve = .continuous
            } else {
                view = FrostedBackdropView(material: .menu, cornerRadius: cornerRadius)
            }
            backdrop = view
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView)
        }
        if let backdrop {
            backdrop.frame = bounds
            backdrop.autoresizingMask = [.width, .height]
            addSubview(backdrop, positioned: .below, relativeTo: nil)
        }
        // 毛玻璃和纯色没有自带的边缘高光，补一条细描线。
        edge.borderWidth = 0.5
        edge.zPosition = 1
        if edge.superlayer == nil { layer?.addSublayer(edge) }
        edge.isHidden = style == .liquid
        // 毛玻璃的遮罩是正圆弧，描边和垫底跟它同一条曲线，否则拐角处会露出两层边。
        for layer in [edge, underlay] { layer.cornerCurve = style == .frosted ? .circular : .continuous }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = bounds
        underlay.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            edge.borderColor = NSColor.glassStroke.cgColor
            underlay.backgroundColor = (underlaid && GlassStyle.current != .solid ? NSColor.glassUnderlay : .clear).cgColor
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
        label.textColor = .glassPrimary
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
