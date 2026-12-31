import CoreHaptics
import SwiftUI
import UIKit

/// 启动页：应用图标里的小电视蹲一下跳起、落地，天线长出、屏幕点亮、眨一只眼。
///
/// 画面全部用图层按图标的几何（1024 画布）现画，动画交给 Core Animation，启动时主线程忙也不掉帧；
/// 震动是一段 Core Haptics 图案，和动画用同一个起点、同一套时间（`SplashTimeline`）。
/// 开演前的那一帧（渐变 + 熄屏、没有天线的小电视）就是系统启动画面：`Splash.storyboard` 里的
/// `SplashGradient.png` 和 `SplashTV@3x.png`。改这一帧的颜色、形状、大小或位置，要两处一起改。
/// 这两张图必须是包里的散图：真机生成启动画面时读不到 Assets.car 里的图（整屏发黑，模拟器上看不出来）。
/// 散图分不了深浅色，所以开屏在深色模式下也是同一套粉色。
struct SplashView: UIViewRepresentable {
    /// 动画演完，可以收起启动页。
    var onFinished: () -> Void

    func makeUIView(context: Context) -> SplashAnimationView {
        let view = SplashAnimationView()
        view.onFinished = onFinished
        return view
    }

    func updateUIView(_ view: SplashAnimationView, context: Context) {}
}

/// 各个节点的时刻（秒）。画面和震动都从这里取。
private enum SplashTimeline {
    static let takeoff = 0.20
    static let airtime = 0.46
    static let land = 0.66          // takeoff + airtime
    static let bounce = 0.83        // 第二下落地
    static let settle = 0.91        // 第三下
    static let leftBead = 0.84
    static let rightBead = 0.96
    static let power = 1.28
    static let lit = 1.44
    static let eyes = 1.48
    static let mouth = 1.58
    static let wink = 1.98
    static let winkLand = 2.13
    static let sheen = 2.08
    static let finish = 2.70
}

/// 阻尼弹簧：`w` 是固有角频率（越大越硬），`z` 是阻尼比（越小晃得越久）。
private struct Spring {
    var x = 0.0
    var v = 0.0
    mutating func step(to target: Double, w: Double, z: Double, dt: Double) {
        v += (w * w * (target - x) - 2 * z * w * v) * dt
        x += v * dt
    }
}

final class SplashAnimationView: UIView {
    var onFinished: (() -> Void)?

    private let background = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let floor = CAShapeLayer()
    private var tv = CALayer()
    private var side: CGFloat = 0
    private var started = false
    private var haptics: CHHapticEngine?
    private var waitingForActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if side == 0 { build() }
        position()
        startWhenActive()
    }

    // MARK: - 图层

    private var unit: CGFloat { side / 1024 }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
    /// 图标里的部件先平移 (-40, 40) 再整体旋转，这里直接把平移算进坐标。
    private func art(_ x: CGFloat, _ y: CGFloat) -> CGPoint { point(x - 40, y + 40) }
    private func artRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(origin: art(x, y), size: CGSize(width: w * unit, height: h * unit))
    }

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha).cgColor
    }

    private static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        let r = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private func shape(_ path: CGPath, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 0) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = fill
        layer.strokeColor = stroke
        layer.lineWidth = width * unit
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.contentsScale = UIScreen.main.scale
        return layer
    }

    /// 圆角矩形上的竖向渐变，带一道上亮下暗的玻璃高光边。
    private func glassSlab(_ rect: CGRect, radius: CGFloat, colors: [CGColor], rim: CGFloat) -> CALayer {
        let holder = CALayer()
        holder.frame = rect
        let local = CGRect(origin: .zero, size: rect.size)
        let path = Self.rounded(local, radius * unit)

        let fill = CAGradientLayer()
        fill.frame = local
        fill.colors = colors
        fill.mask = shape(path, fill: UIColor.black.cgColor)
        holder.addSublayer(fill)

        let edge = CAGradientLayer()
        edge.frame = local
        edge.colors = [Self.color(0xFFFFFF, rim), Self.color(0xFFFFFF, 0.05), Self.color(0xFFFFFF, rim * 0.45)]
        edge.locations = [0, 0.55, 1]
        edge.mask = shape(Self.rounded(local.insetBy(dx: 6 * unit, dy: 6 * unit), (radius - 6) * unit),
                          stroke: UIColor.black.cgColor, width: 12)
        holder.addSublayer(edge)
        return holder
    }

    private func castShadow(_ layer: CALayer, path: CGPath, opacity: Float, radius: CGFloat, y: CGFloat, color: CGColor = UIColor.black.cgColor) {
        layer.shadowPath = path
        layer.shadowColor = color
        layer.shadowOpacity = opacity
        layer.shadowRadius = radius * unit
        layer.shadowOffset = CGSize(width: 0, height: y * unit)
    }

    private var stems: [CAShapeLayer] = []
    private var beads: [CALayer] = []
    private var ripples: [CAShapeLayer] = []
    private var antennae: [CALayer] = []
    private var litScreen = CALayer()
    private var scanLine = CAShapeLayer()
    private var flash = CAShapeLayer()
    private var leftEye = CAShapeLayer()
    private var rightEye = CAShapeLayer()
    private var winkArc = CAShapeLayer()
    private var mouth = CAShapeLayer()
    private var face = CALayer()
    private var sheen = CAGradientLayer()

    private func build() {
        // 图案在 1024 画布里约占 937 宽。
        side = min(min(bounds.width, bounds.height) * 0.56, 270) * 1024 / 937
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        background.colors = [Self.color(0xFF5E97), Self.color(0xB30F5A)]
        layer.addSublayer(background)

        glow.type = .radial
        glow.colors = [Self.color(0xFFFFFF, 0.30), Self.color(0xFFFFFF, 0)]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glow)

        floor.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 620 * unit, height: 70 * unit), transform: nil)
        floor.bounds = CGRect(x: 0, y: 0, width: 620 * unit, height: 70 * unit)
        floor.fillColor = Self.color(0x3A0020, 0.22)
        castShadow(floor, path: floor.path!, opacity: 0.35, radius: 30, y: 0, color: Self.color(0x3A0020))
        layer.addSublayer(floor)

        let canvas = CGRect(x: 0, y: 0, width: side, height: side)
        // 外层负责下落和弹跳（以底边为支点），内层是图标里那个倾斜角度。
        tv.bounds = canvas
        tv.anchorPoint = CGPoint(x: 517.0 / 1024, y: 1040.0 / 1024)
        layer.addSublayer(tv)

        let tilt = CALayer()
        tilt.bounds = canvas
        tilt.anchorPoint = CGPoint(x: 512.0 / 1024, y: 620.0 / 1024)
        tilt.position = point(512, 620)
        tilt.transform = CATransform3DMakeRotation(-9 * .pi / 180, 0, 0, 1)
        tv.addSublayer(tilt)

        buildAntennae(in: tilt, canvas: canvas)

        // 机身
        let bodyRect = artRect(96, 306, 916, 690)
        let body = glassSlab(bodyRect, radius: 292, colors: [Self.color(0xFFF8FB), Self.color(0xFF97BF)], rim: 1)
        castShadow(body, path: Self.rounded(CGRect(origin: .zero, size: bodyRect.size), 292 * unit), opacity: 0.34, radius: 34, y: 30)
        tilt.addSublayer(body)

        // 屏幕：先是熄灭的深色，点亮时亮的那层从一条横线撑开。
        let screenRect = artRect(204, 410, 700, 470)
        let off = glassSlab(screenRect, radius: 196, colors: [Self.color(0x1E0524), Self.color(0x3B0B35)], rim: 0.35)
        castShadow(off, path: Self.rounded(CGRect(origin: .zero, size: screenRect.size), 196 * unit), opacity: 0.25, radius: 16, y: 10)
        tilt.addSublayer(off)
        litScreen = glassSlab(screenRect, radius: 196, colors: [Self.color(0x5B1466), Self.color(0xC0207A)], rim: 0.55)
        tilt.addSublayer(litScreen)

        let screenPath = Self.rounded(screenRect, 196 * unit)
        flash = shape(screenPath, fill: Self.color(0xFFFFFF))
        flash.opacity = 0
        tilt.addSublayer(flash)

        let line = CGRect(x: screenRect.minX + 70 * unit, y: screenRect.midY - 8 * unit,
                          width: screenRect.width - 140 * unit, height: 16 * unit)
        scanLine = shape(Self.rounded(CGRect(origin: .zero, size: line.size), line.height / 2), fill: Self.color(0xFFFFFF))
        scanLine.frame = line
        castShadow(scanLine, path: scanLine.path!, opacity: 1, radius: 16, y: 0, color: Self.color(0xFF9BD0))
        scanLine.opacity = 0
        tilt.addSublayer(scanLine)

        buildSheen(in: tilt, bodyRect: bodyRect)
        buildFace(in: tilt, canvas: canvas)
        setOpening(true)
    }

    /// 开演前只有熄屏的机身，和系统启动画面一样；天线、屏幕里的内容和光晕先藏起来。
    private func setOpening(_ opening: Bool) {
        for part in antennae + [litScreen, face, glow] { part.isHidden = opening }
    }

    private func buildAntennae(in tilt: CALayer, canvas: CGRect) {
        let ends: [(base: (CGFloat, CGFloat), tip: (CGFloat, CGFloat))] = [((470, 340), (300, 116)), ((640, 340), (790, 116))]
        for end in ends {
            let base = art(end.base.0, end.base.1), tip = art(end.tip.0, end.tip.1)
            // 整根天线绕根部摆动。
            let antenna = CALayer()
            antenna.bounds = canvas
            antenna.anchorPoint = CGPoint(x: base.x / side, y: base.y / side)
            antenna.position = base
            tilt.addSublayer(antenna)
            antennae.append(antenna)

            let path = CGMutablePath()
            path.move(to: base)
            path.addLine(to: tip)
            let stem = shape(path, stroke: Self.color(0xFFD9E8), width: 82)
            castShadow(stem, path: path.copy(strokingWithWidth: 82 * unit, lineCap: .round, lineJoin: .round, miterLimit: 10),
                       opacity: 0.2, radius: 18, y: 14)
            antenna.addSublayer(stem)
            stems.append(stem)

            let ring = shape(CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 140 * unit, height: 140 * unit), transform: nil),
                             stroke: Self.color(0x9BE4FF), width: 14)
            ring.bounds = CGRect(x: 0, y: 0, width: 140 * unit, height: 140 * unit)
            ring.position = tip
            ring.opacity = 0
            antenna.addSublayer(ring)
            ripples.append(ring)

            // 哔哩蓝珠子：偏左上的径向渐变加一点高光。
            let bead = CALayer()
            bead.bounds = CGRect(x: 0, y: 0, width: 140 * unit, height: 140 * unit)
            bead.position = tip
            castShadow(bead, path: CGPath(ellipseIn: bead.bounds, transform: nil), opacity: 0.3, radius: 18, y: 14)
            let ball = CAGradientLayer()
            ball.frame = bead.bounds
            ball.type = .radial
            ball.colors = [Self.color(0xB8EEFF), Self.color(0x00AEEC), Self.color(0x007DB8)]
            ball.locations = [0, 0.55, 1]
            ball.startPoint = CGPoint(x: 48.0 / 140, y: 42.0 / 140)
            ball.endPoint = CGPoint(x: 168.0 / 140, y: 162.0 / 140)
            ball.cornerRadius = 70 * unit
            ball.masksToBounds = true
            bead.addSublayer(ball)
            let shine = shape(CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 44 * unit, height: 30 * unit), transform: nil),
                              fill: Self.color(0xFFFFFF, 0.85))
            shine.bounds = CGRect(x: 0, y: 0, width: 44 * unit, height: 30 * unit)
            shine.position = CGPoint(x: 46 * unit, y: 44 * unit)
            shine.transform = CATransform3DMakeRotation(-35 * .pi / 180, 0, 0, 1)
            bead.addSublayer(shine)
            antenna.addSublayer(bead)
            beads.append(bead)
        }
    }

    /// 扫过机身的一道反光。
    private func buildSheen(in tilt: CALayer, bodyRect: CGRect) {
        let clip = CALayer()
        clip.frame = bodyRect
        clip.mask = shape(Self.rounded(CGRect(origin: .zero, size: bodyRect.size), 292 * unit), fill: UIColor.black.cgColor)
        sheen.colors = [Self.color(0xFFFFFF, 0), Self.color(0xFFFFFF, 0.6), Self.color(0xFFFFFF, 0)]
        sheen.startPoint = CGPoint(x: 0, y: 0.5)
        sheen.endPoint = CGPoint(x: 1, y: 0.5)
        sheen.bounds = CGRect(x: 0, y: 0, width: 240 * unit, height: bodyRect.height * 1.6)
        sheen.position = CGPoint(x: -260 * unit, y: bodyRect.height / 2)
        sheen.transform = CATransform3DMakeRotation(22 * .pi / 180, 0, 0, 1)
        clip.addSublayer(sheen)
        tilt.addSublayer(clip)
    }

    private func buildFace(in tilt: CALayer, canvas: CGRect) {
        face.frame = canvas
        tilt.addSublayer(face)

        func eye(_ x: CGFloat) -> CAShapeLayer {
            let rect = artRect(x, 500, 94, 170)
            let layer = shape(Self.rounded(CGRect(origin: .zero, size: rect.size), 47 * unit), fill: Self.color(0xFFFFFF))
            layer.frame = rect
            face.addSublayer(layer)
            return layer
        }
        leftEye = eye(356)
        rightEye = eye(633)
        rightEye.opacity = 0   // 最后停在眨眼的弧线上

        let arc = CGMutablePath()
        arc.move(to: art(616, 610))
        arc.addQuadCurve(to: art(744, 610), control: art(680, 526))
        winkArc = shape(arc, stroke: Self.color(0xFFFFFF), width: 58)
        face.addSublayer(winkArc)

        let smile = CGMutablePath()
        smile.move(to: art(476, 730))
        smile.addQuadCurve(to: art(550, 730), control: art(512, 778))
        smile.addQuadCurve(to: art(624, 730), control: art(588, 778))
        mouth = shape(smile, stroke: Self.color(0xFFFFFF), width: 40)
        face.addSublayer(mouth)
    }

    private func position() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        background.frame = bounds
        // 图案的视觉中心 (517, 567) 放在屏幕中心稍偏上。
        let center = CGPoint(x: bounds.midX, y: bounds.midY - bounds.height * 0.02)
        tv.position = CGPoint(x: center.x, y: center.y + (1040 - 567) * unit)
        floor.position = CGPoint(x: center.x + 6 * unit, y: center.y + (1100 - 567) * unit)
        glow.bounds = CGRect(x: 0, y: 0, width: side * 2.1, height: side * 2.1)
        glow.position = center
    }

    // MARK: - 播放

    /// 冷启动时视图常在 App 进入前台之前就排好了版，那时放的动画看不全、震动也发不出来。
    private func startWhenActive() {
        guard !started, window != nil else { return }
        if UIApplication.shared.applicationState == .active {
            started = true
            DispatchQueue.main.async { [weak self] in self?.play() }
        } else if !waitingForActive {
            waitingForActive = true
            NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
        }
    }

    @objc private func appBecameActive() { startWhenActive() }

    private func play() {
        // 系统启动画面淡出要一小会儿，等它走完再动，否则两层画面叠出重影。
        let lead = 0.3
        defer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            setOpening(false)
            CATransaction.commit()
        }
        if UIAccessibility.isReduceMotionEnabled {
            // 减弱动态效果：直接淡入成品，停一会儿淡出。
            let fade = CATransition()
            fade.duration = 0.25
            layer.add(fade, forKey: "fade")
            finish(after: 0.9)
            return
        }
        prepareHaptics(lead: lead)
        animate(from: CACurrentMediaTime() + lead)
        finish(after: lead + SplashTimeline.finish)
    }

    private func finish(after delay: Double) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugSplashHold") { return }   // 调试：一直停在启动页
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.onFinished?() }
    }

    /// 按时刻排关键帧，用于光效这类不需要物理的部分；每个属性只能排一段。
    private func keys(_ layer: CALayer, _ path: String, at start: CFTimeInterval, _ frames: [(Double, Any)],
                      ease: CAMediaTimingFunctionName = .easeInEaseOut) {
        guard let first = frames.first?.0, let last = frames.last?.0, last > first else { return }
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = frames.map { $0.1 }
        animation.keyTimes = frames.map { NSNumber(value: ($0.0 - first) / (last - first)) }
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: ease), count: frames.count - 1)
        animation.beginTime = start + first
        animation.duration = last - first
        animation.fillMode = .backwards
        layer.add(animation, forKey: path)
    }

    /// 模拟出来的逐帧数值。
    private struct Track {
        var height: [Double] = [], squashX: [Double] = [], squashY: [Double] = [], tilt: [Double] = []
        var floorScale: [Double] = [], floorOpacity: [Double] = []
        var antennaScale: [[Double]] = [[], []], antennaAngle: [[Double]] = [[], []], beadScale: [[Double]] = [[], []]
        var faceDrop: [Double] = [], screenScale: [Double] = [], mouthDraw: [Double] = []
        var leftEyeX: [Double] = [], leftEyeY: [Double] = [], rightEyeY: [Double] = [], winkLift: [Double] = []
    }

    /// 整段动作按物理算一遍：起跳走抛物线，挤压、歪头、天线、表情都是受冲击的弹簧，
    /// 所以落地会连弹几下，天线和眼睛会比机身慢半拍跟着甩。
    private static func simulate(jump: Double) -> Track {
        typealias T = SplashTimeline
        let dt = 1.0 / 480
        // 三段腾空：(起点, 时长, 高度)。弹跳高度按比例衰减，时长跟着开方缩短。
        let hops: [(Double, Double, Double)] = [
            (T.takeoff, T.airtime, jump), (T.land, T.bounce - T.land, jump * 0.14),
            (T.bounce, T.settle - T.bounce, jump * 0.035), (T.wink, T.winkLand - T.wink, jump * 0.11)
        ]
        var track = Track()
        var squash = Spring(), tilt = Spring(), swing = Spring(), lag = Spring(), face = Spring()
        var grow = [Spring(), Spring()], bead = [Spring(x: 0.3), Spring(x: 0.3)]
        var screen = Spring(x: 0.03), leftEye = Spring(), rightEye = Spring(), leftPop = Spring(x: 1), lift = Spring(x: 26)
        var time = 0.0
        var step = 0

        /// 只在跨过 `moment` 的那一步返回真，用来给弹簧一记冲量。
        func hit(_ moment: Double) -> Bool { time <= moment && moment < time + dt }

        while time <= T.finish {
            var height = 0.0, speed = 0.0
            for hop in hops where time >= hop.0 && time < hop.0 + hop.1 {
                let u = (time - hop.0) / hop.1
                height = 4 * hop.2 * u * (1 - u)
                speed = 4 * hop.2 * (1 - 2 * u) / hop.1
            }

            // 挤压拉伸：正数拉长、负数压扁。
            if time < T.takeoff {
                squash.step(to: -0.15, w: 26, z: 0.75, dt: dt)
            } else {
                let stretch = min(abs(speed) / (4 * jump / T.airtime), 1) * 0.075
                squash.step(to: height > 1 ? stretch : 0, w: 28, z: 0.22, dt: dt)
            }
            if hit(T.takeoff) { squash.v += 4.8; tilt.v -= 0.8; swing.v -= 4 }
            if hit(T.land) { squash.v = -4.8; tilt.v += 1.5; swing.v += 6; face.v += 700 }
            if hit(T.bounce) { squash.v -= 2.2; tilt.v -= 0.6; swing.v += 2.5; face.v += 260 }
            if hit(T.settle) { squash.v -= 1.0; swing.v += 1.2 }
            if hit(T.lit) { squash.v += 1.2; swing.v -= 1.8 }
            if hit(T.wink) { squash.v += 2.2; tilt.v += 1.8; swing.v -= 3.5; leftPop.v += 4.5; face.v -= 380 }
            if hit(T.winkLand) { squash.v -= 2.6; swing.v += 4; face.v += 340 }

            tilt.step(to: time > T.takeoff && time < T.land ? -0.1 : 0, w: 17, z: 0.2, dt: dt)
            swing.step(to: 0, w: 29, z: 0.11, dt: dt)
            lag.step(to: -tilt.x, w: 24, z: 0.16, dt: dt)
            face.step(to: 0, w: 27, z: 0.2, dt: dt)

            // 天线带着珠子从头顶弹出来，两根软硬略有不同，晃起来不会完全对称。
            for (index, moment) in [T.leftBead, T.rightBead].enumerated() {
                if time >= moment {
                    grow[index].step(to: 1, w: index == 0 ? 25 : 28, z: 0.3, dt: dt)
                    bead[index].step(to: 1, w: 36, z: 0.22, dt: dt)
                }
                if hit(moment) { swing.v += 2 }
            }

            if time >= T.power + 0.09 { screen.step(to: 1, w: 36, z: 0.6, dt: dt) }
            if time >= T.eyes { leftEye.step(to: 1, w: 32, z: 0.28, dt: dt) }
            if time >= T.eyes + 0.04 { rightEye.step(to: time < T.wink ? 1 : 0.12, w: time < T.wink ? 32 : 55, z: time < T.wink ? 0.28 : 0.8, dt: dt) }
            leftPop.step(to: 1, w: 30, z: 0.25, dt: dt)
            if time >= T.wink + 0.05 { lift.step(to: 0, w: 34, z: 0.22, dt: dt) }

            if step % 4 == 0 {   // 120 帧
                let y = 1 + max(-0.18, min(0.18, squash.x))
                let x = pow(y, -0.85)   // 压扁就变宽，看起来体积不变
                let air = height / jump
                track.height.append(height)
                track.squashX.append(x)
                track.squashY.append(y)
                track.tilt.append(tilt.x)
                track.floorScale.append((1 - 0.45 * air) * x)
                track.floorOpacity.append(1 - 0.6 * air)
                for index in 0..<2 {
                    let outward = index == 0 ? -1.0 : 1.0
                    track.antennaScale[index].append(max(grow[index].x, 0.001))
                    track.antennaAngle[index].append(outward * swing.x * (index == 0 ? 1 : 0.85) + (lag.x + tilt.x) * 0.9)
                    track.beadScale[index].append(bead[index].x)
                }
                track.faceDrop.append(face.x)
                track.screenScale.append(max(0.03, min(screen.x, 1.03)))   // 胀出屏幕框会穿帮
                let drawn = max(0, min(1, (time - T.mouth) / 0.22))
                track.mouthDraw.append(1 - (1 - drawn) * (1 - drawn))
                let eye = max(leftEye.x, 0.02)
                track.leftEyeX.append(leftPop.x * min(1, 0.5 + eye / 2))
                track.leftEyeY.append(eye * leftPop.x)
                track.rightEyeY.append(max(rightEye.x, 0.02))
                track.winkLift.append(lift.x)
            }
            time += dt
            step += 1
        }
        return track
    }

    private func add(_ layer: CALayer, _ path: String, at start: CFTimeInterval, _ values: [Double]) {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.beginTime = start
        animation.duration = SplashTimeline.finish
        animation.fillMode = .backwards
        layer.add(animation, forKey: path)
    }

    private func animate(from t0: CFTimeInterval) {
        typealias T = SplashTimeline
        let track = Self.simulate(jump: Double(min(bounds.height * 0.17, 160)))
        let unit = Double(self.unit)

        add(tv, "transform.translation.y", at: t0, track.height.map { -$0 })
        add(tv, "transform.scale.x", at: t0, track.squashX)
        add(tv, "transform.scale.y", at: t0, track.squashY)
        add(tv, "transform.rotation.z", at: t0, track.tilt)
        add(floor, "transform.scale", at: t0, track.floorScale)
        add(floor, "opacity", at: t0, track.floorOpacity)
        for index in 0..<2 {
            add(antennae[index], "transform.scale", at: t0, track.antennaScale[index])
            add(antennae[index], "transform.rotation.z", at: t0, track.antennaAngle[index])
            add(beads[index], "transform.scale", at: t0, track.beadScale[index])
        }
        add(face, "transform.translation.y", at: t0, track.faceDrop.map { $0 * unit })
        add(litScreen, "transform.scale.y", at: t0, track.screenScale)
        add(leftEye, "transform.scale.x", at: t0, track.leftEyeX)
        add(leftEye, "transform.scale.y", at: t0, track.leftEyeY)
        add(rightEye, "transform.scale.y", at: t0, track.rightEyeY)
        add(mouth, "strokeEnd", at: t0, track.mouthDraw)
        add(winkArc, "transform.translation.y", at: t0, track.winkLift.map { $0 * unit })

        keys(glow, "opacity", at: t0, [(0, 0), (T.land - 0.04, 0.25), (T.land + 0.08, 1), (T.lit - 0.1, 0.55),
                                       (T.lit + 0.06, 1), (T.finish, 0.8)])
        keys(glow, "transform.scale", at: t0, [(0, 0.5), (T.land + 0.18, 1), (T.lit - 0.1, 0.94), (T.lit + 0.15, 1.12), (T.finish, 1.04)])

        // 珠子弹出时发一圈信号波。
        for (index, moment) in [T.leftBead, T.rightBead].enumerated() {
            keys(ripples[index], "transform.scale", at: t0, [(moment, 1), (moment + 0.5, 3)], ease: .easeOut)
            keys(ripples[index], "opacity", at: t0, [(moment, 0), (moment + 0.06, 0.9), (moment + 0.5, 0)])
        }

        // 开机：中间亮起一条横线，上下弹开，闪一下。
        keys(scanLine, "opacity", at: t0, [(T.power, 0), (T.power + 0.03, 1), (T.lit - 0.04, 1), (T.lit + 0.04, 0)])
        keys(scanLine, "transform.scale.x", at: t0, [(T.power, 0.04), (T.power + 0.1, 1)], ease: .easeOut)
        keys(scanLine, "transform.scale.y", at: t0, [(T.power + 0.1, 1), (T.lit + 0.04, 7)], ease: .easeIn)
        keys(litScreen, "opacity", at: t0, [(T.power, 0), (T.power + 0.09, 0), (T.power + 0.11, 1)])
        keys(flash, "opacity", at: t0, [(T.lit - 0.08, 0), (T.lit - 0.02, 0.35), (T.lit + 0.18, 0)])

        keys(leftEye, "opacity", at: t0, [(T.eyes, 0), (T.eyes + 0.03, 1)])
        keys(rightEye, "opacity", at: t0, [(T.eyes + 0.04, 0), (T.eyes + 0.07, 1), (T.wink + 0.03, 1), (T.wink + 0.08, 0)])
        keys(mouth, "opacity", at: t0, [(T.mouth, 0), (T.mouth + 0.02, 1)])
        keys(winkArc, "opacity", at: t0, [(T.wink + 0.03, 0), (T.wink + 0.08, 1)])
        keys(sheen, "position.x", at: t0, [(T.sheen, -260 * self.unit), (T.sheen + 0.42, 1180 * self.unit)])
    }

    // MARK: - 震动

    private func prepareHaptics(lead: Double) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true   // 不碰音频会话，别打断正在放的音乐
            engine.isAutoShutdownEnabled = true
            try engine.start()
            let player = try engine.makePlayer(with: Self.pattern())
            try player.start(atTime: engine.currentTime + lead)
            haptics = engine
        } catch {
            // 震动只是锦上添花，起不来就只放动画。
        }
    }

    private static func pattern() throws -> CHHapticPattern {
        typealias T = SplashTimeline
        func tap(_ time: Double, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: intensity),
                .init(parameterID: .hapticSharpness, value: sharpness)
            ], relativeTime: time)
        }
        func hum(_ time: Double, _ duration: Double, _ intensity: Float, _ sharpness: Float,
                 attack: Float = 0, decay: Float = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: intensity),
                .init(parameterID: .hapticSharpness, value: sharpness),
                .init(parameterID: .attackTime, value: attack),
                .init(parameterID: .decayTime, value: decay),
                .init(parameterID: .sustained, value: 0)
            ], relativeTime: time, duration: duration)
        }
        var events: [CHHapticEvent] = [
            hum(0.02, T.takeoff - 0.02, 0.45, 0.15, attack: 0.18),   // 下蹲蓄力
            tap(T.takeoff, 0.6, 0.55),                               // 蹬地
            tap(T.land, 1.0, 0.3),                                   // 落地
            hum(T.land + 0.01, 0.15, 0.65, 0.08, decay: 0.15),       // 果冻一样的余震
            tap(T.bounce, 0.55, 0.3),                                // 弹跳越来越轻
            tap(T.settle, 0.3, 0.3),
            hum(T.power, T.lit - T.power, 0.5, 0.75, attack: 0.14, decay: 0.2),   // 通电
            tap(T.lit, 0.75, 0.6),                                   // 点亮
            tap(T.eyes + 0.04, 0.45, 0.5),
            tap(T.wink + 0.04, 0.85, 0.85),                          // 眨眼时的小跳
            tap(T.winkLand, 0.6, 0.35),
            hum(T.sheen, 0.4, 0.22, 0.4, attack: 0.15, decay: 0.25)  // 反光掠过
        ]
        // 两颗珠子弹出来，各带两下越来越轻的颤动。
        for moment in [T.leftBead, T.rightBead] {
            events += [tap(moment + 0.04, 0.7, 0.95), tap(moment + 0.11, 0.35, 0.85), tap(moment + 0.17, 0.18, 0.8)]
        }
        // 嘴巴的波浪线：随笔画轻轻点几下。
        events += [0.03, 0.09, 0.15, 0.21].map { tap(T.mouth + $0, 0.28, 0.7) }
        return try CHHapticPattern(events: events, parameters: [])
    }
}
