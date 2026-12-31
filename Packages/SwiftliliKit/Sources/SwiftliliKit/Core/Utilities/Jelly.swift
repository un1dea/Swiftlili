import CoreGraphics

/// 分段切换器滑块的果冻形变（macOS、iOS 共用）：`amount` 朝「速度对应的拉伸量」走一根欠阻尼弹簧，
/// 所以停下时会压回去再弹几下。幅度和阻尼在这里调。
public struct Jelly {
    public private(set) var amount: CGFloat = 0
    private var rate: CGFloat = 0

    public init() {}

    /// 还看得出来在动。
    public var isMoving: Bool { abs(amount) > 0.002 || abs(rate) > 0.02 }

    /// `speed` 是滑块此刻的速度（pt/s）；`time` 不要超过约 1/60，否则积分会发散。
    public mutating func advance(speed: CGFloat, by time: CGFloat) {
        let target = min(abs(speed) / 1600, 1) * 0.24
        rate += (550 * (target - amount) - 13 * rate) * time
        amount += rate * time
    }

    /// 正值沿移动方向拉长、另一边压扁，负值收窄鼓起；中心不动。很长的段按 90pt 算，免得甩出去太多。
    /// `vertical`：滑块上下移动。
    public func shape(_ rect: CGRect, vertical: Bool = false) -> CGRect {
        let along = -amount * min(vertical ? rect.height : rect.width, 90) / 2
        let across = amount * (vertical ? rect.width : rect.height) * 0.45 / 2
        return rect.insetBy(dx: vertical ? across : along, dy: vertical ? along : across)
    }

    /// 滑块用一根弹簧滑 `distance`（初速度 `velocity`，向终点为 `distance` 的同号）时，途中每 1/60 秒的形状，
    /// 最后一帧就是 `rect`。一次算好交给 Core Animation，滑动途中不占主线程。形变小到看不出时返回 nil。
    public func shapes(sliding rect: CGRect, distance: CGFloat, velocity: CGFloat,
                       stiffness: CGFloat, damping: CGFloat, vertical: Bool = false) -> [CGRect]? {
        var jelly = self, offset = -distance, speed = velocity
        var shapes = [jelly.shape(rect, vertical: vertical)]
        let step: CGFloat = 1 / 120
        for frame in 1...144 {
            speed += (-stiffness * offset - damping * speed) * step
            offset += speed * step
            jelly.advance(speed: speed, by: step)
            if frame % 2 == 0 { shapes.append(jelly.shape(rect, vertical: vertical)) }
        }
        guard shapes.contains(where: { abs($0.width - rect.width) > 0.5 || abs($0.height - rect.height) > 0.5 }) else { return nil }
        shapes[shapes.count - 1] = rect
        return shapes
    }
}
