import AppKit
import SwiftUI
import SwiftliliKit

/// `FullWidthSegmented` 的滑块和文字。用 AppKit + Core Animation：拖动时只挪图层，不重新求值、不重画文字；
/// 松手的弹簧在渲染进程里跑，切页占住主线程也不掉帧。
///
/// 滑块移动时像果冻一样顺着速度拉长压扁，停下后回弹几下（共享包的 `Jelly`）。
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
    let onPick: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> SegmentStripView { SegmentStripView() }

    func updateNSView(_ view: SegmentStripView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.onPick = onPick
        view.memoryKey = memoryKey
        view.update(titles: titles, widths: widths, selected: selected, more: more, fontSize: fontSize, inset: inset)
    }
}

final class SegmentStripView: NSView {
    var onPick: (Int) -> Void = { _ in }
    var memoryKey: String?

    private let base = SegmentLabels(color: .glassPrimary)
    private let thumb = SegmentThumb()
    private let top = SegmentLabels(color: .glassOnHighlight)
    private let mask = CALayer()

    private var widths: [CGFloat] = []
    private var inset: CGFloat = 2
    private var selected = 0
    /// 滑块现在停（或正飞向）的位置。
    private var rect = CGRect.zero
    private var placed = false

    private struct Press {
        let start: CGPoint
        /// 按在滑块上时，指针相对滑块中心的偏移。
        var grab: CGFloat?
        var dragging = false
        var samples: [(x: CGFloat, time: TimeInterval)] = []
    }
    private var press: Press?
    private var jelly = Jelly()
    /// 只在拖动时走：指针停住后没有事件了，回弹还要继续。
    private var ticker: Timer?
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
        if window == nil { stopTicking(); jelly = Jelly() }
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
        if resized { move(to: segmentRect(selected)) } else if moved, rect != segmentRect(selected) { slide(to: segmentRect(selected)) }
    }

    override func layout() {
        super.layout()
        base.frame = bounds
        top.frame = bounds
        guard bounds.width > 0, widths.indices.contains(selected) else { return }
        if !placed {
            placed = true
            appear()
        } else if press == nil, rect != segmentRect(selected) {
            move(to: segmentRect(selected))
        }
    }

    /// 第一次出现。切换会把控件整个重建时，接着上一个实例的动画走。
    private func appear() {
        let target = segmentRect(selected)
        move(to: target)
        guard let memoryKey else { return }
        let release = FullWidthSegmentedMemory.takeRelease(memoryKey)
        let from = FullWidthSegmentedMemory.take(memoryKey)
        if let release, release.to == selected {
            animate(from: release.from, velocity: release.velocity, began: release.began)
        } else if let from, from != selected, widths.indices.contains(from) {
            animate(from: segmentRect(from))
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

    /// 只改模型位置，不带动画。正在追指针的弹簧是叠加的，留着继续衰减。
    private func move(to target: CGRect) {
        rect = target
        render()
    }

    private func render() {
        let shape = jelly.shape(rect)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumb.frame = shape
        mask.frame = shape
        thumb.layer?.cornerRadius = ControlCorner.radius(min(shape.width, shape.height))
        mask.cornerRadius = ControlCorner.radius(min(shape.width, shape.height))
        CATransaction.commit()
    }

    /// 屏幕上此刻的位置（动画途中取呈现值）。
    private var shownRect: CGRect {
        mask.animationKeys()?.isEmpty == false ? mask.presentation()?.frame ?? jelly.shape(rect) : jelly.shape(rect)
    }

    private func slide(to target: CGRect, velocity: CGFloat = 0, wobbles: Bool = true) {
        // 起点去掉当前的形变：形变另外接着抖，不能算两遍。
        let shape = jelly.shape(rect)
        let from = shownRect.insetBy(dx: (shape.width - rect.width) / 2, dy: (shape.height - rect.height) / 2)
        thumb.layer?.removeAllAnimations()
        mask.removeAllAnimations()
        let state = jelly
        if wobbles { jelly = Jelly() }
        move(to: target)
        animate(from: from, velocity: velocity, jelly: wobbles ? state : nil)
    }

    /// 从 `from` 弹到当前位置。叠加动画：途中改模型位置（拖动时追指针）不会打断它。
    private func animate(from: CGRect, velocity: CGFloat = 0, began: CFTimeInterval? = nil, jelly: Jelly? = Jelly()) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let distance = rect.midX - from.midX
        let relative = abs(distance) > 1 ? max(-25, min(25, velocity / distance)) : 0
        for layer in [thumb.layer, mask].compactMap({ $0 }) {
            let anchor = layer.anchorPoint.x
            add("position.x", offset: (from.minX + anchor * from.width) - (rect.minX + anchor * rect.width), to: layer,
                velocity: relative, began: began)
            add("bounds.size.width", offset: from.width - rect.width, to: layer, velocity: 0, began: began)
        }
        if let jelly { wobble(jelly, distance: distance, velocity: relative * distance, began: began) }
    }

    private static let stiffness: CGFloat = 420, damping: CGFloat = 32

    private func add(_ keyPath: String, offset: CGFloat, to layer: CALayer, velocity: CGFloat, began: CFTimeInterval?) {
        guard offset != 0 else { return }
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.stiffness = Self.stiffness
        spring.damping = Self.damping
        spring.initialVelocity = velocity
        spring.fromValue = offset
        spring.toValue = 0
        spring.isAdditive = true
        spring.duration = spring.settlingDuration
        schedule(spring, on: layer, key: keyPath, began: began)
    }

    /// 滑动途中的形变：按和上面同一根弹簧的速度把整段抖动先算好，之后不占主线程。
    private func wobble(_ state: Jelly, distance: CGFloat, velocity: CGFloat, began: CFTimeInterval?) {
        guard let shapes = state.shapes(sliding: rect, distance: distance, velocity: velocity,
                                        stiffness: Self.stiffness, damping: Self.damping) else { return }
        for (key, layer) in [("thumb", thumb.layer), ("mask", mask as CALayer?)] {
            guard let layer else { continue }
            let anchor = layer.anchorPoint
            func keyframes(_ keyPath: String, additive: Bool = true, _ value: (CGRect) -> CGFloat) {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                animation.values = shapes.map(value)
                animation.isAdditive = additive
                animation.duration = CFTimeInterval(shapes.count - 1) / 60
                schedule(animation, on: layer, key: "jelly.\(key).\(keyPath)", began: began)
            }
            keyframes("bounds.size.width") { $0.width - self.rect.width }
            keyframes("bounds.size.height") { $0.height - self.rect.height }
            // 图层的锚点不一定在中间，补回去让它以中心为准变形。
            keyframes("position.x") { (anchor.x - 0.5) * ($0.width - self.rect.width) }
            keyframes("position.y") { (anchor.y - 0.5) * ($0.height - self.rect.height) }
            keyframes("cornerRadius", additive: false) { ControlCorner.radius(min($0.width, $0.height)) }
        }
    }

    private func schedule(_ animation: CAAnimation, on layer: CALayer, key: String, began: CFTimeInterval?) {
        if let began {
            animation.beginTime = layer.convertTime(began, from: nil)
            animation.fillMode = .backwards
        }
        layer.add(animation, forKey: key)
    }

    // MARK: - 拖动中的形变

    private func startTicking() {
        guard ticker == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        tickedAt = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        // 按住鼠标时主循环在事件跟踪模式。
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = CGFloat(min(now - tickedAt, 1.0 / 30))
        tickedAt = now
        var speed: CGFloat = 0
        if let samples = press?.samples, let last = samples.last,
           ProcessInfo.processInfo.systemUptime - last.time < 0.05,
           let first = samples.first(where: { last.time - $0.time < 0.08 }), last.time - first.time > 0.005 {
            speed = (last.x - first.x) / CGFloat(last.time - first.time)
        }
        let before = jelly.amount
        jelly.advance(speed: speed, by: elapsed / 2)
        jelly.advance(speed: speed, by: elapsed / 2)
        if abs(jelly.amount - before) > 0.0005 { render() }
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let visible = shownRect
        var press = Press(start: point)
        if point.x >= visible.minX, point.x <= visible.maxX { press.grab = point.x - visible.midX }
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
            startTicking()
            // 按在别的段上开始拖：滑块先弹到指针下面，之后一直跟着。
            if press.grab == nil {
                press.grab = 0
                slide(to: dragRect(at: point.x), wobbles: false)
            }
        }
        if press.dragging { move(to: dragRect(at: point.x - (press.grab ?? 0))) }
        self.press = press
    }

    override func mouseUp(with event: NSEvent) {
        guard let press, !widths.isEmpty else { return }
        self.press = nil
        stopTicking()
        dim(false)
        let point = convert(event.locationInWindow, from: nil)
        // 拖出去很远再松手 = 不换了。
        let cancelled = !bounds.insetBy(dx: -40, dy: -40).contains(point)
        var target = selected, velocity: CGFloat = 0
        if press.dragging {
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
        let from = shownRect
        slide(to: destination, velocity: velocity)
        if isMore {
            onPick(target)
        } else if target != selected {
            if let memoryKey {
                FullWidthSegmentedMemory.noteRelease(memoryKey, from: from, to: target, velocity: velocity)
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
