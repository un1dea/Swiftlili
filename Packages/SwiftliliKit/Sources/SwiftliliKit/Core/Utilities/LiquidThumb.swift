import CoreGraphics

/// 分段切换器的滑块：一滴有质量的液体。位置不锁在指针上，而是被弹簧牵着走，所以起步会落后、急停会冲过头再回来；
/// 拉伸取自滑块自己的速度，按住时整个浮起变大，撞到轨道两头会被压扁。
/// 拖动（逐帧推进）和松手后的滑行（`flight` 一次算好）是同一套计算，衔接处速度连续。手感都在这里调。
public struct LiquidThumb {
    /// 一个带速度的量，朝目标走弹簧。
    private struct Spring {
        var value: CGFloat
        var speed: CGFloat = 0

        mutating func advance(to target: CGFloat, stiffness: CGFloat, damping: CGFloat, by time: CGFloat) {
            speed += (stiffness * (target - value) - damping * speed) * time
            value += speed * time
        }
        func isResting(at target: CGFloat, within slack: CGFloat) -> Bool {
            abs(value - target) < slack && abs(speed) < slack * 20
        }
    }

    /// 每步的时长，也是 `flight` 相邻两帧的间隔。
    public static let step: CGFloat = 1 / 120

    private var center: Spring
    private var width: Spring
    private var stretch = Spring(value: 0)
    private var lift = Spring(value: 0)

    public init(at rect: CGRect) {
        center = Spring(value: rect.midX)
        width = Spring(value: rect.width)
    }

    public var midX: CGFloat { center.value }

    /// 朝 `target` 推进一段时间。`held`：正被牵着走；`raised`：浮起（默认同 `held`，滑页带动时不浮起）。
    public mutating func advance(to target: CGRect, held: Bool, raised: Bool? = nil, by time: CGFloat) {
        var left = min(time, 0.1)
        while left > 0.0001 {
            let dt = min(left, Self.step)
            left -= dt
            // 按住时跟得紧一些，松手后软一些，滑得出惯性。
            center.advance(to: target.midX, stiffness: held ? 900 : 400, damping: held ? 38 : 27, by: dt)
            width.advance(to: target.width, stiffness: 400, damping: 34, by: dt)
            stretch.advance(to: min(abs(center.speed) / 1400, 1) * 0.26, stiffness: 420, damping: 21, by: dt)
            // 滑行途中也浮着，快到了才落下。
            let up: CGFloat = held ? (raised ?? true ? 1 : 0) : min(abs(target.midX - center.value) / 40, 1)
            lift.advance(to: up, stiffness: 380, damping: 26, by: dt)
        }
    }

    public func isResting(at target: CGRect, held: Bool) -> Bool {
        center.isResting(at: target.midX, within: 0.1) && width.isResting(at: target.width, within: 0.1)
            && stretch.isResting(at: 0, within: 0.002) && lift.isResting(at: held ? 1 : 0, within: 0.01)
    }

    /// 画出来的形状。`rest` 给出停稳时的上下位置，`track` 是滑块能待的范围，`rise` 是浮起时每边多出的量，
    /// `give` 是冲过两头时最多还能越出多少（0 = 贴边压扁）。
    public func shape(rest: CGRect, track: ClosedRange<CGFloat>, rise: CGFloat, give: CGFloat = 10) -> CGRect {
        let grow = lift.value * rise
        // 很长的段按 90pt 算，免得拉出去太多。
        let half = width.value / 2 + stretch.value * min(width.value, 90) / 2 + grow
        let tall = rest.height * (1 - stretch.value * 0.5) + grow * 2
        func wall(_ over: CGFloat) -> CGFloat { over > 0 ? over * give / (give + over) : over }
        let low = track.lowerBound - grow, high = track.upperBound + grow
        let left = low - wall(low - (center.value - half)), right = high + wall(center.value + half - high)
        return CGRect(x: left, y: rest.midY - tall / 2, width: max(right - left, 1), height: max(tall, 1))
    }

    /// 轨道尺寸变了：整体挪过去，速度和形变不变。
    public mutating func shift(from old: CGRect, to new: CGRect) {
        center.value += new.midX - old.midX
        width.value += new.width - old.width
    }

    /// 松手后滑到 `target` 途中的每一步，第一个是现在，直到停稳。
    public func flight(to target: CGRect) -> [LiquidThumb] {
        var thumb = self, all = [self]
        while !thumb.isResting(at: target, held: false), all.count < 240 {
            thumb.advance(to: target, held: false, by: Self.step)
            all.append(thumb)
        }
        all.append(LiquidThumb(at: target))
        return all
    }
}
