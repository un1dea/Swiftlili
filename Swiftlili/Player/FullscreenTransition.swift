import AppKit
import AVFoundation
import SwiftliliKit

/// 进出视频全屏的过渡动画。
///
/// 系统默认的全屏动画缩放的是窗口快照，画面会停住。这里接管它：一个盖在最上面的透明过渡窗口里，
/// 用播放画面的另一份（`PlayerMirror`）和一块黑底做动画，主窗口在下面隐藏着重新排版。
/// 画布本身不能跨窗口搬：搬过去要重新出画，会黑一两帧。
/// 时机与状态切换在 `PlaybackController`，这里只管过渡窗口。
@MainActor
final class FullscreenTransition {
    private(set) var window: NSWindow?
    private let backdrop = CALayer()
    private var mirror: PlayerMirror?
    private(set) var danmaku: DanmakuFlight?
    private(set) var specialDanmaku: SpecialDanmakuFlight?
    private var video: AVSampleBufferDisplayLayer? { mirror?.layer }
    /// 进出共用：缓起缓停。一上来就冲的减速曲线显得急，退出时起步几帧系统还在切桌面空间，也会跳。
    private let timing = CAMediaTimingFunction(controlPoints: 0.35, 0, 0.15, 1)

    /// 旧系统退出用：更匀。默认曲线尾巴长，时长拉长后画面早早看着到位，亮灯也像一下蹦出来。
    static let evenTiming = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.4, 1)

    var isActive: Bool { window != nil }


    /// 建好过渡窗口：画面原地盖在现在的画面上，黑底此时看不见。`videoRect`、`backdropRect`、`danmakuRect`（弹幕画布）是屏幕坐标。
    func prepare(_ mirror: PlayerMirror, on screen: NSScreen, videoRect: CGRect, backdropRect: CGRect,
                 cornerRadius: CGFloat, danmaku: DanmakuFlight? = nil, specialDanmaku: SpecialDanmakuFlight? = nil, danmakuRect: CGRect = .zero) {
        cancel()
        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: false)
        let content = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        content.wantsLayer = true
        window.contentView = content
        self.window = window
        self.mirror = mirror
        let layer = mirror.layer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.backgroundColor = NSColor.black.cgColor
        backdrop.opacity = 0
        backdrop.cornerRadius = 0
        backdrop.frame = local(backdropRect)
        layer.videoGravity = .resizeAspectFill     // 图层本身按画面比例摆放，铺满即可
        layer.frame = local(videoRect)
        layer.masksToBounds = true
        layer.cornerRadius = cornerRadius          // 盖在页面的播放区上，圆角要对得上
        content.layer?.addSublayer(backdrop)
        content.layer?.addSublayer(layer)
        if let specialDanmaku {
            self.specialDanmaku = specialDanmaku
            specialDanmaku.container.frame = local(danmakuRect)
            content.layer?.addSublayer(specialDanmaku.container)
        }
        if let danmaku {
            self.danmaku = danmaku
            danmaku.container.frame = local(danmakuRect)
            content.layer?.addSublayer(danmaku.container)
        }
        CATransaction.commit()
        window.orderFrontRegardless()
    }

    /// 画面图层出画之后回调；最多等 0.4 秒。
    /// 请求系统全屏之前用（`presented`）时，画面已经有了也不能当场回调：过渡窗口要先上屏，再请求系统全屏。同一轮里就请求的话，之后提交的动画
    /// 有一半几率被压到主窗口排完版才显示，看到的是桌面滑走、画面不动、最后一下跳成全屏。
    func whenReady(presented: Bool = true, _ action: @escaping @MainActor () -> Void) {
        if !presented, mirror?.hasFrame == true { action() } else { poll(mirror, tries: 0, action) }
    }

    private func poll(_ waiting: PlayerMirror?, tries: Int, _ action: @escaping @MainActor () -> Void) {
        guard let waiting, waiting === mirror else { return }
        if waiting.hasFrame || tries >= 40 {
            // 再让一帧：出画标记置位时这一帧可能还没提交到屏幕。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { if waiting === self.mirror { action() } }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { self.poll(waiting, tries: tries + 1, action) }
        }
    }

    func setBackdrop(opacity: Float, duration: CFTimeInterval = 0, timing: CAMediaTimingFunction? = nil) {
        let old = backdrop.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.opacity = opacity
        if duration > 0 { run(backdrop, "opacity", from: old, to: opacity, duration: duration, timing: timing) }
        CATransaction.commit()
    }

    /// 图层直接按终点摆好，再从起点的位置和大小变换过来。
    /// `danmakuRect`：弹幕画布最后的位置。
    /// `delay`：画面和黑底的位移晚这么久出发，之前停在起点。
    func animate(videoRect: CGRect, danmakuRect: CGRect, backdropRect: CGRect, cornerRadius: CGFloat, duration: CFTimeInterval,
                 delay: CFTimeInterval = 0, timing: CAMediaTimingFunction? = nil) {
        guard let video else { return }
        let start = video.frame, goal = local(videoRect)
        let oldPosition = backdrop.position, oldBounds = backdrop.bounds, oldRadius = backdrop.cornerRadius
        let oldVideoRadius = video.cornerRadius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = goal
        video.masksToBounds = true
        video.cornerRadius = cornerRadius
        run(video, "cornerRadius", from: oldVideoRadius, to: cornerRadius, duration: duration, delay: delay, timing: timing)
        let scale = goal.width > 0 ? start.width / goal.width : 1
        var from = CATransform3DMakeTranslation(start.midX - goal.midX, start.midY - goal.midY, 0)
        from = CATransform3DScale(from, scale, scale, 1)
        run(video, "transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity), duration: duration, delay: delay, timing: timing)
        backdrop.frame = local(backdropRect)
        backdrop.cornerRadius = cornerRadius
        run(backdrop, "position", from: NSValue(point: oldPosition), to: NSValue(point: backdrop.position), duration: duration, delay: delay, timing: timing)
        run(backdrop, "bounds", from: NSValue(rect: oldBounds), to: NSValue(rect: backdrop.bounds), duration: duration, delay: delay, timing: timing)
        run(backdrop, "cornerRadius", from: oldRadius, to: cornerRadius, duration: duration, delay: delay, timing: timing)
        danmaku?.fly(to: local(danmakuRect), duration: duration, delay: delay, timing: timing ?? self.timing)
        specialDanmaku?.fly(to: local(danmakuRect), duration: duration, delay: delay, timing: timing ?? self.timing)
        CATransaction.commit()
    }

    /// 看不见了但还在屏幕上。
    func hide() { window?.alphaValue = 0 }

    func cancel() {
        video?.removeAllAnimations()
        video?.removeFromSuperlayer()
        mirror?.stop()
        mirror = nil
        danmaku?.remove()
        danmaku = nil
        specialDanmaku?.remove()
        specialDanmaku = nil
        backdrop.removeAllAnimations()
        backdrop.removeFromSuperlayer()
        window?.orderOut(nil)
        window = nil
    }

    private func run(_ layer: CALayer, _ keyPath: String, from: Any, to: Any, duration: CFTimeInterval,
                     delay: CFTimeInterval = 0, timing custom: CAMediaTimingFunction? = nil) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = custom ?? timing
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        // 图层已经摆在终点，动画生效前那一帧要停在起点，不然会闪一下终点的画面。
        animation.fillMode = .backwards
        if delay > 0 { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
        layer.add(animation, forKey: keyPath)
    }

    private func local(_ rect: CGRect) -> CGRect {
        guard let origin = window?.frame.origin else { return rect }
        return rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }
}
