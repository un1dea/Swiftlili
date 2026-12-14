import SwiftUI
import AppKit
import SwiftliliKit

/// 高级弹幕（mode 7）。正文是 JSON 数组：
/// `[起点x, 起点y, "起始透明度-结束透明度", 存活秒数, "文字", Z轴旋转, Y轴旋转, 终点x, 终点y, 移动毫秒, 移动前停留毫秒, 描边(0/1), "字体", 线性(0/1)]`
/// 坐标 ≤ 1 当作相对画面的比例，否则是 680×438 参考画面里的像素。
/// 数量很少（同屏通常 0~3 条），所以不用动画对象：每个 tick 按视频时间直接算位置和透明度，暂停 / 拖动 / 倍速自然正确。
struct SpecialDanmakuSpec {
    var startX = 0.0, startY = 0.0
    var alphaFrom = 1.0, alphaTo = 1.0
    var lifetime = 4.0
    var text = ""
    var rotateZ = 0.0, rotateY = 0.0
    var endX = 0.0, endY = 0.0
    var moveDuration = 0.0, moveDelay = 0.0
    var outlined = true
    var linear = true

    static func parse(_ raw: String) -> SpecialDanmakuSpec? {
        guard let data = raw.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any], array.count >= 5 else { return nil }
        func num(_ i: Int) -> Double? {
            guard i < array.count else { return nil }
            if let n = array[i] as? NSNumber { return n.doubleValue }
            if let s = array[i] as? String { return Double(s) }
            return nil
        }
        var spec = SpecialDanmakuSpec()
        spec.startX = num(0) ?? 0; spec.startY = num(1) ?? 0
        if array.count > 2, let s = array[2] as? String {
            let parts = s.split(separator: "-").compactMap { Double($0) }
            if let a = parts.first { spec.alphaFrom = a; spec.alphaTo = parts.count > 1 ? parts[1] : a }
        }
        spec.lifetime = max(0.3, num(3) ?? 4)
        spec.text = (array[4] as? String ?? "").replacingOccurrences(of: "/n", with: "\n")
        spec.rotateZ = num(5) ?? 0; spec.rotateY = num(6) ?? 0
        spec.endX = num(7) ?? spec.startX; spec.endY = num(8) ?? spec.startY
        spec.moveDuration = (num(9) ?? 500) / 1000
        spec.moveDelay = (num(10) ?? 0) / 1000
        spec.outlined = (num(11) ?? 1) != 0
        spec.linear = (num(13) ?? 1) != 0
        return spec.text.isEmpty ? nil : spec
    }
}

@MainActor
final class SpecialDanmakuView: NSView {
    var messages: [DanmakuMessage] = [] { didSet { if messages.count != oldValue.count || messages.first?.id != oldValue.first?.id { needsRebuild = true } } }
    var currentTime: () -> Double = { 0 }
    var seekGeneration: () -> Int = { 0 }
    var isPlaying: () -> Bool = { false }
    /// 拖动进度条后，等视频恢复播放再过这么久才重新渲染高级弹幕。
    private static let resumeDelay: TimeInterval = 0.5
    private var suppressed = false
    private var resumeAt: Date?

    private struct Live { let message: DanmakuMessage; let spec: SpecialDanmakuSpec; let layer: CATextLayer }
    private var live: [UInt64: Live] = [:]
    private var specs: [UInt64: SpecialDanmakuSpec?] = [:]
    private var timer: Timer?
    private var needsRebuild = true
    private var lastSeek = -1

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func spec(for message: DanmakuMessage) -> SpecialDanmakuSpec? {
        if let cached = specs[message.id] { return cached }
        let parsed = SpecialDanmakuSpec.parse(message.text)
        specs[message.id] = .some(parsed)
        return parsed
    }

    private func tick() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let now = currentTime()
        let seek = seekGeneration()
        if seek != lastSeek {
            if lastSeek != -1 { suppressed = true }
            lastSeek = seek; needsRebuild = true; resumeAt = nil
        }
        if suppressed {
            // 拖动后：先清空；视频真正恢复播放（缓冲结束）后再等 500ms 才重新显示。中途又暂停 / 缓冲就重新计时。
            if isPlaying() {
                if resumeAt == nil { resumeAt = Date().addingTimeInterval(Self.resumeDelay) }
                if let at = resumeAt, Date() >= at { suppressed = false; resumeAt = nil }
            } else { resumeAt = nil }
        }
        if needsRebuild { needsRebuild = false; live.values.forEach { $0.layer.removeFromSuperlayer() }; live.removeAll() }

        if suppressed { live.values.forEach { $0.layer.removeFromSuperlayer() }; live.removeAll(); return }

        // 当前时刻应该在屏幕上的（二分定位 + 向前回溯最长 60 秒的存活期）。
        var active: [(DanmakuMessage, SpecialDanmakuSpec)] = []
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= now { lo = mid + 1 } else { hi = mid } }
        var i = lo - 1
        while i >= 0, messages[i].time > now - 60 {
            if let s = spec(for: messages[i]), now < messages[i].time + s.lifetime { active.append((messages[i], s)) }
            i -= 1
        }
        let activeIDs = Set(active.map { $0.0.id })
        for (id, item) in live where !activeIDs.contains(id) { item.layer.removeFromSuperlayer(); live[id] = nil }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (message, spec) in active.prefix(12) {
            let item = live[message.id] ?? makeLayer(message, spec)
            live[message.id] = item
            update(item, at: now - message.time)
        }
        CATransaction.commit()
    }

    private var scale: CGFloat { min(bounds.width / 680, bounds.height / 438) }

    private func makeLayer(_ m: DanmakuMessage, _ s: SpecialDanmakuSpec) -> Live {
        let layer = CATextLayer()
        layer.contentsScale = window?.backingScaleFactor ?? 2
        let fontSize = 25 * scale
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let color = NSColor(red: CGFloat((m.color >> 16) & 255) / 255, green: CGFloat((m.color >> 8) & 255) / 255,
                            blue: CGFloat(m.color & 255) / 255, alpha: 1)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if s.outlined {
            let shadow = NSShadow()
            shadow.shadowColor = .black; shadow.shadowBlurRadius = 2; shadow.shadowOffset = .zero
            attrs[.shadow] = shadow
        }
        let text = NSAttributedString(string: s.text, attributes: attrs)
        let size = text.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin]).size
        layer.string = text
        layer.isWrapped = false
        layer.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 6, height: ceil(size.height) + 4)
        layer.anchorPoint = .zero
        self.layer?.addSublayer(layer)
        return Live(message: m, spec: s, layer: layer)
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: (x <= 1 ? x * bounds.width : x * scale), y: (y <= 1 ? y * bounds.height : y * scale))
    }

    private func update(_ item: Live, at elapsed: Double) {
        let s = item.spec
        let start = point(s.startX, s.startY), end = point(s.endX, s.endY)
        var p = 0.0
        if s.moveDuration > 0 { p = min(1, max(0, (elapsed - s.moveDelay) / s.moveDuration)) }
        let pos = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
        item.layer.position = pos
        let t = min(1, max(0, elapsed / s.lifetime))
        item.layer.opacity = Float(s.alphaFrom + (s.alphaTo - s.alphaFrom) * t)
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 800
        transform = CATransform3DRotate(transform, CGFloat(s.rotateY) * .pi / 180, 0, 1, 0)
        transform = CATransform3DRotate(transform, CGFloat(s.rotateZ) * .pi / 180, 0, 0, 1)
        item.layer.transform = transform
    }
}

struct SpecialDanmaku: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: PlaybackController

    func makeNSView(context: Context) -> SpecialDanmakuView { configure(SpecialDanmakuView(frame: .zero)) }
    func updateNSView(_ view: SpecialDanmakuView, context: Context) { _ = configure(view) }

    private func configure(_ view: SpecialDanmakuView) -> SpecialDanmakuView {
        view.currentTime = { [weak controller] in controller?.timeSeconds ?? 0 }
        view.seekGeneration = { [weak controller] in controller?.playbackSeekGeneration ?? 0 }
        view.isPlaying = { [weak controller] in controller?.isPlaying ?? false }
        view.messages = messages
        return view
    }
}
