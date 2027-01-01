import Foundation
import IOSurface
import QuartzCore
#if canImport(UIKit)
import UIKit
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#else
import AppKit
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#endif

/// 高级弹幕（mode 7）。正文是 JSON 数组：
/// `[起点x, 起点y, "起始透明度-结束透明度", 存活秒数, "文字", Z轴旋转, Y轴旋转, 终点x, 终点y, 移动毫秒, 移动前停留毫秒, 描边(0/1), "字体", 线性(0/1)]`
/// 坐标在 0～1 之间（不含）当作相对画面的比例，否则是作者“舞台”里的像素，字号同样是舞台像素。
struct SpecialDanmakuSpec: Sendable {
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
            let value = (array[i] as? NSNumber)?.doubleValue ?? (array[i] as? String).flatMap(Double.init)
            return value.flatMap { $0.isFinite ? $0 : nil }
        }
        var spec = SpecialDanmakuSpec()
        spec.startX = num(0) ?? 0; spec.startY = num(1) ?? 0
        if let s = array[2] as? String {
            let parts = s.split(separator: "-").compactMap { Double($0) }
            if let a = parts.first { spec.alphaFrom = a; spec.alphaTo = parts.count > 1 ? parts[1] : a }
        }
        spec.lifetime = max(0.3, num(3) ?? 4)
        spec.text = (array[4] as? String ?? "").replacingOccurrences(of: "/n", with: "\n")
        spec.rotateZ = num(5) ?? 0; spec.rotateY = num(6) ?? 0
        spec.endX = num(7) ?? spec.startX; spec.endY = num(8) ?? spec.startY
        spec.moveDuration = max(0, num(9) ?? 500) / 1000
        spec.moveDelay = max(0, num(10) ?? 0) / 1000
        spec.outlined = (num(11) ?? 1) != 0
        return spec.text.allSatisfy(\.isWhitespace) ? nil : spec
    }
}

private extension SpecialDanmakuSpec {
    func progress(at elapsed: Double) -> Double {
        guard elapsed >= moveDelay else { return 0 }
        return moveDuration > 0 ? min(1, (elapsed - moveDelay) / moveDuration) : 1
    }

    func alpha(at elapsed: Double) -> Double { alphaFrom + (alphaTo - alphaFrom) * min(1, max(0, elapsed) / lifetime) }

    var rotation: CATransform3D {
        guard rotateY != 0 || rotateZ != 0 else { return CATransform3DIdentity }
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 800
        transform = CATransform3DRotate(transform, CGFloat(rotateY) * .pi / 180, 0, 1, 0)
        return CATransform3DRotate(transform, CGFloat(rotateZ) * .pi / 180, 0, 0, 1)
    }
}

/// 一条高级弹幕在某个大小的画面里的起点、终点和字号。
private struct SpecialDanmakuPlacement {
    let from: CGPoint, to: CGPoint
    let fontSize: CGFloat
    /// 估算的排版尺寸。
    let estimate: CGSize
    let key: SpecialDanmakuBitmap.Key

    @MainActor init(_ entry: SpecialDanmakuTimeline.Entry, stage: CGSize, size: CGSize, contentsScale: CGFloat) {
        let spec = entry.spec
        // 舞台整体等比缩放后居中，位置关系和字号比例都与作者排版时一致。
        let scale = min(size.width / stage.width, size.height / stage.height)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x > 0 && x < 1 ? x * size.width : (size.width - stage.width * scale) / 2 + x * scale,
                    y: y > 0 && y < 1 ? y * size.height : (size.height - stage.height * scale) / 2 + y * scale)
        }
        from = point(spec.startX, spec.startY)
        to = point(spec.endX, spec.endY)
        // 普通弹幕的“字号”设置不作用于高级弹幕，否则图案会错位。
        fontSize = (max(8, CGFloat(entry.fontSize) * scale) * 4).rounded() / 4
        estimate = CGSize(width: entry.extent.width * fontSize, height: entry.extent.height * fontSize)
        let pixels = size.width * size.height * contentsScale * contentsScale
        key = SpecialDanmakuBitmap.Key(text: spec.text, color: entry.color, fontSize: fontSize, outlined: spec.outlined,
                                       scale: contentsScale, maxPixels: min(pixels, 1_500_000).rounded())
    }

    func point(at progress: Double) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
    }
}

/// 解析好、按时间排好的一批高级弹幕。有的视频一段就有上万条，解析在后台做一次。
struct SpecialDanmakuTimeline: Sendable {
    struct Entry: Sendable {
        let id: UInt64
        let time: Double
        let spec: SpecialDanmakuSpec
        let color: UInt32
        let fontSize: Double
        /// 估算的排版尺寸，以字号为 1。只用来判断占多大画面，不用真的排版。
        let extent: CGSize
        var end: Double { time + spec.lifetime }
    }

    private(set) var entries: [Entry] = []
    /// 网页播放器按原始像素摆放、不缩放，作者用多大的播放器排版，坐标就有多大。
    private(set) var stage = defaultStage
    /// 存活最久的一条有多久：找某一刻在屏幕上的弹幕时，往前最多翻这么远。
    private(set) var longest = 0.0

    static let defaultStage = CGSize(width: 682, height: 438)
    /// 超过这个范围的坐标是作者用来把弹幕藏到画面外的，不代表舞台有这么大。
    private static let largestStage = CGSize(width: 1920, height: 1080)

    init() {}

    init(_ messages: [DanmakuMessage]) {
        entries = messages.compactMap { message in
            guard let spec = SpecialDanmakuSpec.parse(message.text) else { return nil }
            return Entry(id: message.id, time: message.time, spec: spec, color: message.color,
                         fontSize: Double(max(1, message.fontSize)), extent: Self.extent(of: spec.text))
        }
        .sorted { $0.time < $1.time }
        longest = entries.reduce(0) { max($0, $1.spec.lifetime) }
        // 纵坐标是文字顶边，底下还要留一行标准字号。
        stage = CGSize(
            width: Self.reach(entries.map { max($0.spec.startX, $0.spec.endX) }, from: Self.defaultStage.width, to: Self.largestStage.width),
            height: Self.reach(entries.map { max($0.spec.startY, $0.spec.endY) + 36 }, from: Self.defaultStage.height, to: Self.largestStage.height))
    }

    /// 坐标实际用到多远。弹幕很多时不让个别几条把整个画面撑大。
    private static func reach(_ values: [Double], from least: Double, to most: Double) -> Double {
        let used = values.filter { $0 <= most }.sorted()
        guard let last = used.last else { return least }
        return max(least, used.count < 50 ? last : used[used.count * 98 / 100])
    }

    private static func extent(of text: String) -> CGSize {
        var widest = 0.0, width = 0.0, lines = 1.0
        for scalar in text.unicodeScalars {
            if scalar == "\n" { widest = max(widest, width); width = 0; lines += 1 }
            else { width += scalar == " " ? 0.28 : scalar.value < 0x2000 ? 0.58 : 1 }
        }
        return CGSize(width: max(widest, width), height: lines * 1.2)
    }

    /// 第一条时间晚于 `time` 的下标。
    func firstIndex(after time: Double) -> Int {
        var lo = 0, hi = entries.count
        while lo < hi { let mid = (lo + hi) / 2; if entries[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        return lo
    }
}

/// 高级弹幕图层，三端共用。位置、透明度由视频时间直接算出，所以暂停、拖动进度、倍速自然正确。
///
/// 弹幕多的视频一段有上万条、同一刻上千条，所以：解析和画字都在后台；每次 `update` 只看新出场的、
/// 到期的和正在动的；同屏的条数和总面积有上限，超出时撤掉被压在最下面的旧弹幕。
@MainActor
public final class SpecialDanmakuStage {
    private typealias Entry = SpecialDanmakuTimeline.Entry

    private final class Item {
        let index: Int
        let entry: Entry
        let layer = CALayer()
        let placement: SpecialDanmakuPlacement
        let weight: Double
        var bitmap: SpecialDanmakuBitmap?
        var key: SpecialDanmakuBitmap.Key { placement.key }
        /// 位置和透明度都不会再变。
        var settled = false
        init(index: Int, entry: Entry, placement: SpecialDanmakuPlacement, weight: Double) {
            self.index = index; self.entry = entry; self.placement = placement; self.weight = weight
        }
    }

    private struct Job { let operation: Operation; var items: [Item] }

    #if os(macOS)
    private static let maxCount = 250, maxWeight = 24.0
    #else
    private static let maxCount = 150, maxWeight = 20.0
    #endif

    /// 一次全屏过渡最长多久（秒）。
    private static let flightLookahead = 1.5

    private let container = CALayer()
    private let contentsScale: CGFloat
    private var timeline = SpecialDanmakuTimeline()
    /// 按出场先后，后发的盖在上面。
    private var items: [Item] = []
    private var nextIndex = 0
    private var lastTime = 0.0
    private var needsSeed = true
    private var laidOutBounds = CGRect.zero
    private var loading: Task<Void, Never>?
    private var jobs: [SpecialDanmakuBitmap.Key: Job] = [:]
    private let drawQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 3)
        return queue
    }()
    /// 上一次解析的结果。进出全屏会换一块画布，弹幕还是同一批，不用重新解析。
    private static var recent: (ids: [UInt64], timeline: SpecialDanmakuTimeline)?

    /// 放在 `host` 的最下面，普通弹幕压在高级弹幕上。
    public init(host: CALayer, contentsScale: CGFloat) {
        self.contentsScale = contentsScale
        host.insertSublayer(container, at: 0)
    }

    public var opacity: Float {
        get { container.opacity }
        set { if newValue != container.opacity { withoutActions { container.opacity = newValue } } }
    }
    /// 已经按这个大小摆好，字也都画出来了。
    public func isSettled(in bounds: CGRect) -> Bool {
        timeline.entries.isEmpty ? loading == nil : !needsSeed && laidOutBounds == bounds && jobs.isEmpty
    }
    public var isEmpty: Bool { timeline.entries.isEmpty }
    /// 屏幕上有正在移动或渐变的，需要逐帧更新。
    public var isMoving: Bool { items.contains { !$0.settled } }

    public func setMessages(_ messages: [DanmakuMessage], ready: (@MainActor () -> Void)? = nil) {
        loading?.cancel()
        guard !messages.isEmpty else {
            loading = nil
            timeline = SpecialDanmakuTimeline()
            clear()
            return
        }
        let ids = messages.map(\.id)
        if let recent = Self.recent, recent.ids == ids {
            loading = nil
            timeline = recent.timeline
            clear()
            ready?()
            return
        }
        loading = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { SpecialDanmakuTimeline(messages) }.value
            guard let self, !Task.isCancelled else { return }
            self.loading = nil
            Self.recent = (ids, built)
            self.timeline = built
            self.clear()
            ready?()
        }
    }

    /// 全屏过渡用：照屏幕上现在的样子另做一份，跟着画面飞到 `size` 大小的画面里。`rate` 是视频速度，0 = 停着。
    public func makeFlight(to size: CGSize, at now: Double, rate: Double) -> SpecialDanmakuFlight? {
        // 途中要出场的也带上，落地时才和新画布对得上；放不下时撤掉最旧的，规则和 `admit` 一样。
        var all = items.filter { $0.bitmap != nil }
        if rate > 0, !needsSeed {
            let end = max(nextIndex, timeline.firstIndex(after: now + Self.flightLookahead * rate))
            all += (max(nextIndex, end - Self.maxCount * 2)..<end).compactMap(makeItem)
        }
        var leaves = all.map(\.entry.end)
        var oldest = 0, count = 0, weight = 0.0
        for (index, item) in all.enumerated() {
            count += 1
            weight += item.weight
            while oldest < index, count > Self.maxCount || weight > Self.maxWeight {
                leaves[oldest] = min(leaves[oldest], max(now, item.entry.time))
                count -= 1
                weight -= all[oldest].weight
                oldest += 1
            }
        }
        let passengers = zip(all, leaves).map { item, leave in
            SpecialDanmakuFlight.Passenger(entry: item.entry, leave: leave, old: item.placement, oldBitmap: item.bitmap,
                                           new: SpecialDanmakuPlacement(item.entry, stage: timeline.stage, size: size, contentsScale: contentsScale))
        }
        guard !passengers.isEmpty, size.width > 10, size.height > 10 else { return nil }
        return SpecialDanmakuFlight(passengers, time: now, rate: rate, opacity: opacity)
    }

    /// 撤掉屏幕上的，下一次 `update` 按当时的视频时间重新摆。
    public func clear() {
        drawQueue.cancelAllOperations()
        jobs.removeAll()
        withoutActions { items.forEach { $0.layer.removeFromSuperlayer() } }
        items.removeAll()
        needsSeed = true
    }

    public func update(at now: Double, bounds: CGRect) {
        guard now.isFinite, bounds.width > 10, bounds.height > 10, !timeline.entries.isEmpty else { return }
        if bounds != laidOutBounds { laidOutBounds = bounds; clear() }
        if now < lastTime - 0.3 || now > lastTime + 2.5 { clear() }
        lastTime = now

        let first = needsSeed ? timeline.firstIndex(after: now - timeline.longest) : nextIndex
        needsSeed = false
        nextIndex = max(first, timeline.firstIndex(after: now))

        withoutActions {
            items.removeAll { item in
                guard now >= item.entry.end else { return false }
                discard(item)
                return true
            }
            admit(first..<nextIndex, at: now)
            for item in items where !item.settled { place(item, at: now) }
        }
    }

    /// 从最新的往回收，直到画面放满；屏幕上更旧的让位。
    private func admit(_ range: Range<Int>, at now: Double) {
        guard !range.isEmpty else { return }
        var fresh: [Item] = [], weight = 0.0
        for index in range.reversed() where now < timeline.entries[index].end {
            guard let item = makeItem(index) else { continue }
            guard fresh.count < Self.maxCount, weight + item.weight <= Self.maxWeight else { break }
            fresh.append(item)
            weight += item.weight
        }
        guard !fresh.isEmpty else { return }
        weight += items.reduce(0) { $0 + $1.weight }
        var surplus = 0
        while surplus < items.count, items.count - surplus + fresh.count > Self.maxCount || weight > Self.maxWeight {
            weight -= items[surplus].weight
            discard(items[surplus])
            surplus += 1
        }
        items.removeFirst(surplus)
        for item in fresh.reversed() {
            items.append(item)
            container.addSublayer(item.layer)
            draw(item)
        }
    }

    /// 画面里看不到的返回 nil。
    private func makeItem(_ index: Int) -> Item? {
        let entry = timeline.entries[index], spec = entry.spec, bounds = laidOutBounds
        guard max(spec.alphaFrom, spec.alphaTo) > 0 else { return nil }
        let placement = SpecialDanmakuPlacement(entry, stage: timeline.stage, size: bounds.size, contentsScale: contentsScale)
        let from = placement.from, to = placement.to, size = placement.estimate
        if spec.rotateZ == 0, spec.rotateY == 0 {
            // 尺寸是估的，多留一半。
            let path = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                              width: abs(from.x - to.x) + size.width * 1.5, height: abs(from.y - to.y) + size.height * 1.5)
            guard path.intersects(CGRect(origin: .zero, size: bounds.size)) else { return nil }
        }
        let weight = Double(min(size.width, bounds.width) * min(size.height, bounds.height) / (bounds.width * bounds.height))
        let item = Item(index: index, entry: entry, placement: placement, weight: weight)
        item.layer.isHidden = true                      // 画好再显示
        item.layer.transform = spec.rotation
        return item
    }

    private func place(_ item: Item, at now: Double) {
        let spec = item.entry.spec, elapsed = max(0, now - item.entry.time)
        let progress = item.placement.from == item.placement.to ? 1 : spec.progress(at: elapsed)
        item.layer.position = item.placement.point(at: progress)
        item.layer.opacity = Float(spec.alpha(at: elapsed))
        item.settled = progress >= 1 && spec.alphaFrom == spec.alphaTo
    }

    private func discard(_ item: Item) {
        item.layer.removeFromSuperlayer()
        guard var job = jobs[item.key] else { return }
        job.items.removeAll { $0 === item }
        if job.items.isEmpty { job.operation.cancel(); jobs[item.key] = nil } else { jobs[item.key] = job }
    }

    /// 同样的字只画一次。
    private func draw(_ item: Item) {
        let key = item.key
        if let bitmap = SpecialDanmakuBitmap.existing(key) { show(bitmap, on: item); return }
        if jobs[key] != nil { jobs[key]?.items.append(item); return }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false, let bitmap = autoreleasepool(invoking: { SpecialDanmakuBitmap(key) }) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SpecialDanmakuBitmap.keep(bitmap, for: key)
                    guard let self, let operation, let job = self.jobs[key], job.operation === operation else { return }
                    self.jobs[key] = nil
                    self.withoutActions { job.items.forEach { self.show(bitmap, on: $0) } }
                }
            }
        }
        jobs[key] = Job(operation: operation, items: [item])
        drawQueue.addOperation(operation)
    }

    private func show(_ bitmap: SpecialDanmakuBitmap, on item: Item) {
        item.bitmap = bitmap
        bitmap.show(on: item.layer)
        item.layer.isHidden = false
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

/// 进出全屏时带着高级弹幕一起飞，放在全屏过渡窗口里。每条从原来的位置和大小变到目标画面里的，
/// 途中照常移动、渐变；动画都交给 Core Animation，主线程忙着排版也不会停。
@MainActor
public final class SpecialDanmakuFlight {
    fileprivate struct Passenger {
        let entry: SpecialDanmakuTimeline.Entry
        /// 消失的视频时间。
        let leave: Double
        let old: SpecialDanmakuPlacement
        /// 途中才出场的没有。
        let oldBitmap: SpecialDanmakuBitmap?
        let new: SpecialDanmakuPlacement
        let layer = CALayer()
    }

    public let container = CALayer()
    public var count: Int { passengers.count }
    private let passengers: [Passenger]
    /// 起飞时的视频时间和对应的时刻。
    private let time: Double
    private let departure = CACurrentMediaTime()
    private let rate: Double
    private var isFlying = false
    /// 目标大小的图。留着引用，落地后新画布直接用。
    private var bitmaps: [SpecialDanmakuBitmap.Key: SpecialDanmakuBitmap] = [:]
    private let drawQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        return queue
    }()

    fileprivate init(_ passengers: [Passenger], time: Double, rate: Double, opacity: Float) {
        self.passengers = passengers; self.time = time; self.rate = rate
        container.isGeometryFlipped = true
        container.masksToBounds = true
        container.opacity = opacity
        for passenger in passengers {
            passenger.layer.transform = passenger.entry.spec.rotation
            passenger.oldBitmap?.show(on: passenger.layer)
            place(passenger, in: passenger.old, at: departure)
            container.addSublayer(passenger.layer)
        }
        // 已经在屏幕上的先画，后发的在上面，看得最清楚；途中出场的按先后接着画。
        var wanted: Set<SpecialDanmakuBitmap.Key> = []
        let order = passengers.reversed().filter { $0.oldBitmap != nil } + passengers.filter { $0.oldBitmap == nil }
        for key in order.map(\.new.key) where wanted.insert(key).inserted {
            if let bitmap = SpecialDanmakuBitmap.existing(key) { bitmaps[key] = bitmap } else { draw(key) }
        }
    }

    private func draw(_ key: SpecialDanmakuBitmap.Key) {
        drawQueue.addOperation { [weak self] in
            guard let bitmap = autoreleasepool(invoking: { SpecialDanmakuBitmap(key) }) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SpecialDanmakuBitmap.keep(bitmap, for: key)
                    guard let self else { return }
                    self.bitmaps[key] = bitmap
                    guard self.isFlying else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    for passenger in self.passengers where passenger.new.key == key { bitmap.show(on: passenger.layer) }
                    CATransaction.commit()
                }
            }
        }
    }

    /// 摆在某个画面里该在的位置，并照常接着移动、渐变，到时间消失。
    private func place(_ passenger: Passenger, in placement: SpecialDanmakuPlacement, at host: CFTimeInterval) {
        let layer = passenger.layer, spec = passenger.entry.spec
        let now = time + (host - departure) * rate
        let elapsed = max(0, now - passenger.entry.time), ahead = max(0, passenger.entry.time - now)
        let progress = spec.progress(at: elapsed), alpha = spec.alpha(at: elapsed)
        layer.position = placement.point(at: progress)
        layer.opacity = Float(alpha)
        layer.removeAnimation(forKey: "move")
        guard rate > 0 else { return }
        func run(_ keyPath: String, key: String, from: Any, to: Any, after wait: Double, duration: Double) {
            let animation = Self.animation(keyPath, from: from, to: to, duration: duration / rate, timing: CAMediaTimingFunction(name: .linear))
            animation.beginTime = layer.convertTime(host, from: nil) + (ahead + wait) / rate
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: key)
        }
        if progress < 1, placement.from != placement.to {
            let wait = max(0, spec.moveDelay - elapsed)
            run("position", key: "move", from: Self.value(placement.point(at: progress)), to: Self.value(placement.to),
                after: wait, duration: spec.moveDelay + spec.moveDuration - elapsed - wait)
        }
        let remaining = max(0.01, spec.lifetime - elapsed)
        if alpha != spec.alphaTo { run("opacity", key: "fade", from: alpha, to: spec.alphaTo, after: 0, duration: remaining) }
        func hide(_ key: String, after wait: Double, duration: Double, fillMode: CAMediaTimingFillMode) {
            let animation = CABasicAnimation(keyPath: "hidden")
            animation.fromValue = true; animation.toValue = true
            animation.beginTime = layer.convertTime(host, from: nil) + wait / rate
            animation.duration = duration / rate
            animation.fillMode = fillMode
            animation.isRemovedOnCompletion = fillMode == .backwards
            layer.add(animation, forKey: key)
        }
        layer.removeAnimation(forKey: "appear")
        if ahead > 0 { hide("appear", after: 0, duration: ahead, fillMode: .backwards) }
        hide("vanish", after: max(0.001, passenger.leave - now), duration: 0.01, fillMode: .forwards)
    }

    /// 和画面同一条曲线飞到目标画面。`frame` 是目标画面在过渡窗口里的位置。
    public func fly(to frame: CGRect, duration: CFTimeInterval, delay: CFTimeInterval, timing: CAMediaTimingFunction) {
        let now = CACurrentMediaTime()
        func run(_ layer: CALayer, _ keyPath: String, from: Any, to: Any, additive: Bool = false) {
            let animation = Self.animation(keyPath, from: from, to: to, duration: duration, timing: timing)
            animation.isAdditive = additive
            // 生效前停在起点，不然会闪一下终点的画面。
            animation.fillMode = .backwards
            if delay > 0 { animation.beginTime = layer.convertTime(now, from: nil) + delay }
            layer.add(animation, forKey: "fly." + keyPath)
        }
        isFlying = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let oldPosition = container.position, oldBounds = container.bounds
        container.frame = frame
        run(container, "position", from: Self.value(oldPosition), to: Self.value(container.position))
        run(container, "bounds", from: Self.value(oldBounds), to: Self.value(container.bounds))
        for passenger in passengers {
            let layer = passenger.layer, spec = passenger.entry.spec, inset = SpecialDanmakuBitmap.inset
            let ratio = passenger.new.fontSize / passenger.old.fontSize
            if let bitmap = bitmaps[passenger.new.key] {
                bitmap.show(on: layer)
            } else if let oldBitmap = passenger.oldBitmap {
                // 目标大小的图还没画好，先把原来的图放大。
                let old = oldBitmap.size
                layer.bounds = CGRect(x: 0, y: 0, width: old.width * ratio, height: old.height * ratio)
                layer.anchorPoint = CGPoint(x: inset / old.width, y: inset / old.height)
            }
            let progress = spec.progress(at: time + (now - departure) * rate - passenger.entry.time)
            let old = passenger.old.point(at: progress), new = passenger.new.point(at: progress)
            place(passenger, in: passenger.new, at: now)
            // 自己的移动换成目标画面里的，起点和终点之差用一段叠加的动画走完。叠加的要排在后面才加得上。
            run(layer, "position", from: Self.value(CGPoint(x: old.x - new.x, y: old.y - new.y)), to: Self.value(CGPoint.zero), additive: true)
            let rotation = layer.transform
            run(layer, "transform", from: NSValue(caTransform3D: CATransform3DConcat(CATransform3DMakeScale(1 / ratio, 1 / ratio, 1), rotation)),
                to: NSValue(caTransform3D: rotation))
        }
        CATransaction.commit()
    }

    public func remove() {
        drawQueue.cancelAllOperations()
        container.removeFromSuperlayer()
    }

    private static func value(_ point: CGPoint) -> NSValue {
        #if canImport(UIKit)
        NSValue(cgPoint: point)
        #else
        NSValue(point: point)
        #endif
    }

    private static func value(_ rect: CGRect) -> NSValue {
        #if canImport(UIKit)
        NSValue(cgRect: rect)
        #else
        NSValue(rect: rect)
        #endif
    }

    private static func animation(_ keyPath: String, from: Any, to: Any, duration: CFTimeInterval, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        return animation
    }
}

/// 一段画好的高级弹幕文字。
private final class SpecialDanmakuBitmap: @unchecked Sendable {
    final class Key: NSObject, @unchecked Sendable {
        let text: String
        let color: UInt32
        let fontSize: CGFloat
        let outlined: Bool
        let scale: CGFloat
        let maxPixels: CGFloat
        init(text: String, color: UInt32, fontSize: CGFloat, outlined: Bool, scale: CGFloat, maxPixels: CGFloat) {
            self.text = text; self.color = color; self.fontSize = fontSize
            self.outlined = outlined; self.scale = scale; self.maxPixels = maxPixels
        }
        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(text); hasher.combine(color); hasher.combine(fontSize)
            return hasher.finalize()
        }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return color == other.color && fontSize == other.fontSize && outlined == other.outlined && scale == other.scale
                && maxPixels == other.maxPixels && text == other.text
        }
    }

    @MainActor private static let cache: NSCache<Key, SpecialDanmakuBitmap> = {
        let cache = NSCache<Key, SpecialDanmakuBitmap>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()
    /// 还有图层在用的。大图多的时候缓存放不下，但只要屏幕上还有就不用重画。
    @MainActor private static let alive = NSMapTable<Key, SpecialDanmakuBitmap>.strongToWeakObjects()

    @MainActor static func existing(_ key: Key) -> SpecialDanmakuBitmap? { cache.object(forKey: key) ?? alive.object(forKey: key) }
    @MainActor static func keep(_ bitmap: SpecialDanmakuBitmap, for key: Key) {
        cache.setObject(bitmap, forKey: key, cost: bitmap.surface.allocationSize)
        alive.setObject(bitmap, forKey: key)
    }

    /// 位置和旋转都以文字左上角为准，图四周多出来的一圈是描边的余量。
    @MainActor func show(on layer: CALayer) {
        layer.anchorPoint = CGPoint(x: Self.inset / size.width, y: Self.inset / size.height)
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.contents = surface
    }

    static let inset: CGFloat = 4
    /// 直接画在显卡能用的内存里。换成 `CGImage` 的话，交给图层时主线程要同步拷贝一遍像素，大图多了会卡几百毫秒。
    let surface: IOSurface
    let size: CGSize

    /// 在后台线程调用。很大的字按 `maxPixels` 降低精度，免得一条就占几十 MB。
    init?(_ key: Key) {
        let color = PlatformColor(red: CGFloat((key.color >> 16) & 255) / 255, green: CGFloat((key.color >> 8) & 255) / 255,
                                  blue: CGFloat(key.color & 255) / 255, alpha: 1)
        var attributes: [NSAttributedString.Key: Any] = [.font: PlatformFont.systemFont(ofSize: key.fontSize, weight: .bold), .foregroundColor: color]
        if key.outlined {
            let shadow = NSShadow()
            shadow.shadowColor = PlatformColor.black; shadow.shadowBlurRadius = 2; shadow.shadowOffset = .zero
            attributes[.shadow] = shadow
        }
        let text = NSAttributedString(string: key.text, attributes: attributes)
        let measured = text.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin], context: nil).size
        let content = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        size = CGSize(width: content.width + Self.inset * 2, height: content.height + Self.inset * 2)
        let scale = key.scale * min(1, sqrt(key.maxPixels / (size.width * size.height * key.scale * key.scale)))
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
        guard content.width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB), let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: UInt32(0x4247_5241)   // BGRA
        ]) else { return nil }
        // 不标明色彩空间的话，广色域屏会把颜色显示得过艳。
        if let profile = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile) }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        memset(surface.baseAddress, 0, surface.allocationSize)
        guard let context = CGContext(
            data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let rect = CGRect(x: Self.inset, y: Self.inset, width: content.width + 1, height: content.height)
        #if canImport(UIKit)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(context)
        text.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
        UIGraphicsPopContext()
        #else
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        text.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
        NSGraphicsContext.restoreGraphicsState()
        #endif
        context.flush()
        self.surface = surface
    }
}
