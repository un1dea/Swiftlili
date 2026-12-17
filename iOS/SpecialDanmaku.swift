import UIKit
import SwiftliliKit

/// 高级弹幕（mode 7）。正文是 JSON 数组：
/// `[起点x, 起点y, "起始透明度-结束透明度", 存活秒数, "文字", Z轴旋转, Y轴旋转, 终点x, 终点y, 移动毫秒, 移动前停留毫秒, 描边(0/1), "字体", 线性(0/1)]`
/// 坐标在 0～1 之间（不含）当作相对画面的比例，否则是作者“舞台”里的像素，字号同样是舞台像素。
struct SpecialDanmakuSpec {
    var startX = 0.0, startY = 0.0
    var alphaFrom = 1.0, alphaTo = 1.0
    var lifetime = 4.0
    var text = ""
    var rotateZ = 0.0, rotateY = 0.0
    var endX = 0.0, endY = 0.0
    var moveDuration = 0.0, moveDelay = 0.0
    var outlined = true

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
        return spec.text.isEmpty ? nil : spec
    }
}

/// 高级弹幕图层：数量很少（同屏通常 0～3 条），不用动画对象，每帧按视频时间直接算位置 / 透明度 / 旋转，
/// 所以暂停、拖动进度、倍速自然正确。
@MainActor
final class SpecialDanmakuLayer {
    private struct Live { let spec: SpecialDanmakuSpec; let layer: CATextLayer }
    private var live: [UInt64: Live] = [:]
    private var specs: [UInt64: SpecialDanmakuSpec?] = [:]
    private weak var host: CALayer?
    private(set) var messages: [DanmakuMessage] = []
    /// 网页播放器按原始像素摆放、不缩放，作者用多大的播放器排版，坐标就有多大。
    /// 默认 682×438；坐标超出时按内容实际范围扩大。
    private var stage = CGSize(width: 682, height: 438)
    private var laidOutBounds = CGRect.zero

    init(host: CALayer) { self.host = host }

    func setMessages(_ new: [DanmakuMessage]) {
        messages = new.sorted { $0.time < $1.time }
        var size = CGSize(width: 682, height: 438)
        for message in messages {
            guard let s = spec(for: message) else { continue }
            size.width = max(size.width, s.startX, s.endX)
            // 纵坐标是文字顶边，底下还要留一行标准字号。
            size.height = max(size.height, max(s.startY, s.endY) + 36)
        }
        if size != stage { stage = size; clear() }
    }

    func clear() {
        live.values.forEach { $0.layer.removeFromSuperlayer() }
        live.removeAll()
    }

    func update(at now: Double, bounds: CGRect) {
        guard let host, bounds.width > 10, bounds.height > 10 else { return }
        var active: [(DanmakuMessage, SpecialDanmakuSpec)] = []
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= now { lo = mid + 1 } else { hi = mid } }
        var i = lo - 1
        while i >= 0, messages[i].time > now - 60 {
            if let s = spec(for: messages[i]), now < messages[i].time + s.lifetime { active.append((messages[i], s)) }
            i -= 1
        }
        if bounds != laidOutBounds { laidOutBounds = bounds; clear() } // 旋转后按新尺寸重建
        let ids = Set(active.map { $0.0.id })
        for (id, item) in live where !ids.contains(id) { item.layer.removeFromSuperlayer(); live[id] = nil }

        // 舞台整体等比缩放后居中，位置关系和字号比例都与作者排版时一致。
        let scale = min(bounds.width / stage.width, bounds.height / stage.height)
        // 从旧到新添加，后发的弹幕盖在上面。
        for (message, spec) in active.prefix(64).reversed() {
            let item = live[message.id] ?? make(message, spec, scale: scale, host: host)
            live[message.id] = item
            place(item, at: now - message.time, bounds: bounds, scale: scale)
        }
    }

    private func spec(for message: DanmakuMessage) -> SpecialDanmakuSpec? {
        if let cached = specs[message.id] { return cached }
        let parsed = SpecialDanmakuSpec.parse(message.text)
        specs[message.id] = .some(parsed)
        return parsed
    }

    private func make(_ m: DanmakuMessage, _ s: SpecialDanmakuSpec, scale: CGFloat, host: CALayer) -> Live {
        let layer = CATextLayer()
        layer.contentsScale = UIScreen.main.scale
        // 普通弹幕的“字号”设置不作用于高级弹幕，否则图案会错位。
        let font = UIFont.systemFont(ofSize: max(8, CGFloat(m.fontSize) * scale), weight: .bold)
        let color = UIColor(red: CGFloat((m.color >> 16) & 255) / 255, green: CGFloat((m.color >> 8) & 255) / 255,
                            blue: CGFloat(m.color & 255) / 255, alpha: 1)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if s.outlined {
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black; shadow.shadowBlurRadius = 2; shadow.shadowOffset = .zero
            attrs[.shadow] = shadow
        }
        let text = NSAttributedString(string: s.text, attributes: attrs)
        let size = text.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin], context: nil).size
        layer.string = text
        layer.isWrapped = false
        layer.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 6, height: ceil(size.height) + 4)
        layer.anchorPoint = .zero
        host.addSublayer(layer)
        return Live(spec: s, layer: layer)
    }

    private func place(_ item: Live, at elapsed: Double, bounds: CGRect, scale: CGFloat) {
        let s = item.spec
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x > 0 && x < 1 ? x * bounds.width : (bounds.width - stage.width * scale) / 2 + x * scale,
                    y: y > 0 && y < 1 ? y * bounds.height : (bounds.height - stage.height * scale) / 2 + y * scale)
        }
        let start = point(s.startX, s.startY), end = point(s.endX, s.endY)
        var p = 0.0
        if s.moveDuration > 0 { p = min(1, max(0, (elapsed - s.moveDelay) / s.moveDuration)) }
        item.layer.position = CGPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
        let t = min(1, max(0, elapsed / s.lifetime))
        item.layer.opacity = Float(s.alphaFrom + (s.alphaTo - s.alphaFrom) * t)
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 800
        transform = CATransform3DRotate(transform, CGFloat(s.rotateY) * .pi / 180, 0, 1, 0)
        transform = CATransform3DRotate(transform, CGFloat(s.rotateZ) * .pi / 180, 0, 0, 1)
        item.layer.transform = transform
    }
}
