import AppKit
import SwiftUI
import SwiftliliKit

/// `FullWidthSegmented` 的滑块和文字。用 AppKit + Core Animation：拖动时只挪图层，不重新求值、不重画文字；
/// 松手的弹簧在渲染进程里跑，切页占住主线程也不掉帧。
///
/// 滑块是一滴有质量的液体（共享包的 `LiquidThumb`）：被指针用弹簧牵着走，有惯性，按住时浮起。
/// 按住拖动只移动滑块，松手才决定切到哪一段。文字两层叠放，强调色上的那层用滑块形状做遮罩，颜色随滑块连续过渡。
struct SegmentStrip: NSViewRepresentable {
    let titles: [String]
    let widths: [CGFloat]
    let selected: Int
    /// 「更多」段的序号：带下拉箭头。
    var more: Int?
    let fontSize: CGFloat
    let inset: CGFloat
    var memoryKey: String?
    /// 外面是会沿边裁切的玻璃（工具栏）：滑块浮起时只长到轨道边。
    var staysInside = false
    let onPick: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> SegmentStripView { SegmentStripView() }

    func updateNSView(_ view: SegmentStripView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.onPick = onPick
        view.memoryKey = memoryKey
        view.staysInside = staysInside
        view.update(titles: titles, widths: widths, selected: selected, more: more, fontSize: fontSize, inset: inset)
    }
}

final class SegmentStripView: NSView {
    var onPick: (Int) -> Void = { _ in }
    var memoryKey: String?
    var staysInside = false

    private let base = SegmentLabels(color: .glassPrimary)
    private let thumb = SegmentThumb()
    private let top = SegmentLabels(color: .glassOnHighlight)
    private let mask = CALayer()

    private var widths: [CGFloat] = []
    private var inset: CGFloat = 2
    private var selected = 0
    /// 滑块要去的位置：停着、正飞向，或拖动时指针所在。
    private var rect = CGRect.zero
    /// 滑块此刻（飞行时是起飞那一刻）的位置、速度和形变。
    private var liquid = LiquidThumb(at: .zero)
    /// 松手后的滑行：整段先算好交给渲染进程，中途按住时从 `path` 里取当时的状态接着拖。
    private var flight: (path: [LiquidThumb], began: CFTimeInterval)?
    private var placed = false
    private var laidOut = CGSize.zero

    private struct Press {
        let start: CGPoint
        /// 按在滑块上时，指针相对滑块中心的偏移。
        var grab: CGFloat?
        var dragging = false
        var samples: [(x: CGFloat, time: TimeInterval)] = []
    }
    private var press: Press?
    /// 只在按住滑块时走：指针停住后没有事件了，滑块还要继续。
    private var stopTicker: (() -> Void)?
    private var tickedAt: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for view in [base, thumb, top] as [NSView] { addSubview(view) }
        mask.backgroundColor = NSColor.black.cgColor
        top.layer?.mask = mask
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopTicking(); press = nil; place(at: segmentRect(selected)) }
    }
    /// 在工具栏里拖动不能变成拖窗口。
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func update(titles: [String], widths: [CGFloat], selected: Int, more: Int?, fontSize: CGFloat, inset: CGFloat) {
        let resized = widths != self.widths || inset != self.inset
        let moved = selected != self.selected
        self.widths = widths
        self.inset = inset
        self.selected = selected
        for labels in [base, top] { labels.set(titles: titles, widths: widths, more: more, fontSize: fontSize, inset: inset) }
        guard press == nil, placed else { needsLayout = true; return }
        // 松手时已经飞过去了，这里目标没变就不打断它。
        if resized { resettle(at: segmentRect(selected)) } else if moved, rect != segmentRect(selected) { fly(to: segmentRect(selected)) }
    }

    override func layout() {
        super.layout()
        base.frame = bounds
        top.frame = bounds
        guard bounds.width > 0, widths.indices.contains(selected) else { return }
        // 挪滑块本身也会引起布局，只有尺寸真的变了才需要重新摆；松手后到换页之间 `selected` 还是旧的，不能照它摆。
        let resized = bounds.size != laidOut
        laidOut = bounds.size
        if !placed {
            placed = true
            appear()
        } else if resized, press == nil, rect != segmentRect(selected) {
            resettle(at: segmentRect(selected))
        }
    }

    /// 第一次出现。切换会把控件整个重建时，接着上一个实例的动画走。
    private func appear() {
        let target = segmentRect(selected)
        place(at: target)
        guard let memoryKey else { return }
        let release = FullWidthSegmentedMemory.takeRelease(memoryKey)
        let from = FullWidthSegmentedMemory.take(memoryKey)
        if let release, release.to == selected {
            liquid = release.thumb
            fly(to: target, began: release.began)
        } else if let from, from != selected, widths.indices.contains(from) {
            liquid = LiquidThumb(at: segmentRect(from))
            fly(to: target)
        }
    }

    // MARK: - 位置

    private func segmentRect(_ index: Int) -> CGRect {
        let i = min(max(index, 0), max(widths.count - 1, 0))
        return CGRect(x: inset + widths.prefix(i).reduce(0, +), y: inset,
                      width: widths.indices.contains(i) ? widths[i] : 0, height: max(bounds.height - inset * 2, 0))
    }

    private func center(_ index: Int) -> CGFloat { segmentRect(index).midX }

    private func nearest(_ x: CGFloat) -> Int {
        widths.indices.min { abs(center($0) - x) < abs(center($1) - x) } ?? 0
    }

    private func segment(at x: CGFloat) -> Int {
        var edge = inset
        return widths.firstIndex { edge += $0; return x < edge } ?? max(widths.count - 1, 0)
    }

    /// 中心在 `x` 处的滑块：宽度在相邻两段之间过渡，两头之外带阻力。
    private func dragRect(at x: CGFloat) -> CGRect {
        let first = center(0), last = center(widths.count - 1)
        func rubber(_ d: CGFloat) -> CGFloat { d * 0.55 * 24 / (24 + 0.55 * d) }
        let mid = x < first ? first - rubber(first - x) : x > last ? last + rubber(x - last) : x
        var width = widths.first ?? 0
        for i in widths.indices.dropFirst() {
            let a = center(i - 1), b = center(i)
            if mid >= b { width = widths[i] }
            else if mid > a { width = widths[i - 1] + (widths[i] - widths[i - 1]) * (mid - a) / (b - a); break }
        }
        return CGRect(x: mid - width / 2, y: inset, width: width, height: max(bounds.height - inset * 2, 0))
    }

    // MARK: - 运动

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func shape(_ thumb: LiquidThumb) -> CGRect {
        // 液态玻璃的胶囊浮起时略超出轨道；旧系统的小圆角滑块只长到轨道边。
        var rise = inset
        if #available(macOS 26, *), !staysInside { rise = inset + 2 }
        return thumb.shape(rest: rect, track: inset...max(bounds.width - inset, inset), rise: reduceMotion ? 0 : rise, give: staysInside ? 0 : 10)
    }

    /// 此刻的状态：飞行途中按时间取。
    private var current: LiquidThumb {
        guard let flight else { return liquid }
        let index = Int((CACurrentMediaTime() - flight.began) / CFTimeInterval(LiquidThumb.step))
        return flight.path[min(max(index, 0), flight.path.count - 1)]
    }

    private func land() {
        liquid = current
        flight = nil
        thumb.layer?.removeAllAnimations()
        mask.removeAllAnimations()
    }

    /// 直接停在 `target`，不带动画。
    private func place(at target: CGRect) {
        land()
        rect = target
        liquid = LiquidThumb(at: target)
        render()
    }

    /// 控件尺寸变了：停着就直接挪，飞着就带着现在的速度改飞新位置。
    private func resettle(at target: CGRect) {
        guard flight != nil, !current.isResting(at: rect, held: false) else { return place(at: target) }
        land()
        liquid.shift(from: rect, to: target)
        fly(to: target)
    }

    private func render() {
        let shape = shape(liquid)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumb.frame = shape
        mask.frame = shape
        thumb.layer?.cornerRadius = ControlCorner.radius(min(shape.width, shape.height))
        mask.cornerRadius = ControlCorner.radius(min(shape.width, shape.height))
        CATransaction.commit()
    }

    /// 从现在的位置和速度滑到 `target`。`began`：接着重建前的实例已经开始的那一段。
    private func fly(to target: CGRect, began: CFTimeInterval? = nil) {
        land()
        guard !reduceMotion else { return place(at: target) }
        let path = liquid.flight(to: target), start = began ?? CACurrentMediaTime()
        rect = target
        let shapes = path.map(shape)
        liquid = LiquidThumb(at: target)
        render()
        flight = (path, start)
        for layer in [thumb.layer, mask].compactMap({ $0 }) {
            let anchor = layer.anchorPoint
            func keyframes(_ keyPath: String, _ value: (CGRect) -> Any) {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                animation.values = shapes.map(value)
                animation.duration = CFTimeInterval(shapes.count - 1) * CFTimeInterval(LiquidThumb.step)
                animation.beginTime = layer.convertTime(start, from: nil)
                animation.fillMode = .backwards
                layer.add(animation, forKey: keyPath)
            }
            keyframes("position") { NSValue(point: CGPoint(x: $0.minX + anchor.x * $0.width, y: $0.minY + anchor.y * $0.height)) }
            keyframes("bounds") { NSValue(rect: CGRect(origin: .zero, size: $0.size)) }
            keyframes("cornerRadius") { ControlCorner.radius(min($0.width, $0.height)) }
        }
    }

    private func startTicking() {
        guard stopTicker == nil else { return }
        land()
        tickedAt = CACurrentMediaTime()
        // 按住鼠标时主循环在事件跟踪模式，要加进 common。
        if #available(macOS 14, *) {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            stopTicker = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            stopTicker = { timer.invalidate() }
        }
    }

    private func stopTicking() {
        stopTicker?()
        stopTicker = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = CGFloat(now - tickedAt)
        tickedAt = now
        if reduceMotion {
            liquid = LiquidThumb(at: rect)
        } else {
            guard !liquid.isResting(at: rect, held: true) else { return }
            liquid.advance(to: rect, held: true, by: elapsed)
        }
        render()
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let visible = shape(current)
        var press = Press(start: point)
        if point.x >= visible.minX, point.x <= visible.maxX {
            // 飞行途中也能按住：停在手里，再浮起。
            startTicking()
            press.grab = point.x - liquid.midX
            rect = dragRect(at: liquid.midX)
        }
        press.samples = [(point.x, event.timestamp)]
        self.press = press
        dim(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var press, !widths.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        press.samples.append((point.x, event.timestamp))
        if press.samples.count > 8 { press.samples.removeFirst() }
        if !press.dragging, abs(point.x - press.start.x) > 3 {
            press.dragging = true
            // 按在别的段上开始拖：滑块被牵到指针下面，之后一直跟着。
            startTicking()
        }
        if press.dragging { rect = dragRect(at: point.x - (press.grab ?? 0)) }
        self.press = press
    }

    override func mouseUp(with event: NSEvent) {
        guard let press, !widths.isEmpty else { return }
        defer { self.press = nil }
        if stopTicker != nil { tick() }
        stopTicking()
        dim(false)
        let point = convert(event.locationInWindow, from: nil)
        // 拖出去很远再松手 = 不换了。
        let cancelled = !bounds.insetBy(dx: -40, dy: -40).contains(point)
        var target = selected
        if press.dragging {
            var velocity: CGFloat = 0
            let recent = press.samples.filter { event.timestamp - $0.time < 0.1 }
            if let first = recent.first, event.timestamp - first.time > 0.005 {
                velocity = (point.x - first.x) / CGFloat(event.timestamp - first.time)
            }
            // 甩一下按惯性多走一点。
            if !cancelled { target = nearest(rect.midX + velocity * 0.08) }
        } else if !cancelled {
            target = segment(at: point.x)
        }
        let isMore = target == base.more
        let destination = segmentRect(isMore ? selected : target)
        let thumb = current
        fly(to: destination)
        if isMore {
            onPick(target)
        } else if target != selected {
            if let memoryKey {
                FullWidthSegmentedMemory.noteRelease(memoryKey, thumb: thumb, to: target)
            }
            // 动画先交给渲染进程，再换页面。
            CATransaction.flush()
            let pick = onPick
            DispatchQueue.main.async { pick(target) }
        }
    }

    private func dim(_ pressed: Bool) {
        thumb.layer?.opacity = pressed ? 0.88 : 1
    }
}

private final class SegmentThumb: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        self.shadow = shadow
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.glassHighlight.cgColor
        layer?.cornerRadius = ControlCorner.radius(min(bounds.width, bounds.height))
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class SegmentLabels: NSView {
    private let color: NSColor
    private var titles: [String] = []
    private var widths: [CGFloat] = []
    private(set) var more: Int?
    private var fontSize: CGFloat = 13
    private var inset: CGFloat = 2

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func set(titles: [String], widths: [CGFloat], more: Int?, fontSize: CGFloat, inset: CGFloat) {
        guard titles != self.titles || widths != self.widths || more != self.more
                || fontSize != self.fontSize || inset != self.inset else { return }
        (self.titles, self.widths, self.more, self.fontSize, self.inset) = (titles, widths, more, fontSize, inset)
        needsDisplay = true
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: color, .paragraphStyle: style]
        var x = inset
        for (i, width) in widths.enumerated() where titles.indices.contains(i) {
            let size = (titles[i] as NSString).size(withAttributes: attributes)
            let y = (bounds.height - ceil(size.height)) / 2
            if i == more {
                let text = min(ceil(size.width), width - 16), start = x + (width - text - 13) / 2
                (titles[i] as NSString).draw(in: NSRect(x: start, y: y, width: text, height: ceil(size.height)), withAttributes: attributes)
                drawChevron(at: NSPoint(x: start + text + 4, y: bounds.midY))
            } else {
                (titles[i] as NSString).draw(in: NSRect(x: x, y: y, width: width, height: ceil(size.height)), withAttributes: attributes)
            }
            x += width
        }
    }

    private func drawChevron(at point: NSPoint) {
        guard let symbol = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .bold)) else { return }
        let tint = color
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.draw(in: NSRect(x: point.x, y: point.y - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height),
                   from: .zero, operation: .sourceOver, fraction: 0.6, respectFlipped: true, hints: nil)
    }
}
