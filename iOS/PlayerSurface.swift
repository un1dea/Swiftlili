import AVFoundation
import SwiftUI
import UIKit

/// 画面层：下面是 `AVPlayerLayer`，上面叠弹幕画布。内联和全屏各有一个 surface，共用同一个播放器和画布。
///
/// 画面和弹幕必须是两个平级的视图。弹幕挂在 `AVPlayerLayer` 里面当子图层的话，从画中画返回时系统会重新插入
/// 它自己的画面图层，盖到弹幕上面。
struct PlayerSurface: UIViewRepresentable {
    let playback: PlaybackState
    let overlay: UIView
    var attachesPiP = false

    final class VideoView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    final class SurfaceView: UIView {
        private let video = VideoView()
        var playerLayer: AVPlayerLayer { video.layer as! AVPlayerLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            video.backgroundColor = .black
            video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(video)
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.backgroundColor = .black
        view.playerLayer.player = playback.player
        view.playerLayer.videoGravity = .resizeAspect
        claim(view)
        if attachesPiP { playback.attachPiP(to: view.playerLayer) }
        return view
    }

    func updateUIView(_ view: SurfaceView, context: Context) {
        if view.playerLayer.player !== playback.player { view.playerLayer.player = playback.player }
        claim(view)
        if attachesPiP { playback.attachPiP(to: view.playerLayer) }
    }

    private func claim(_ view: SurfaceView) {
        guard overlay.superview !== view else { return }
        overlay.removeFromSuperview()
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)
    }
}

/// 方向策略。iPhone：只有视频详情页允许横屏，其它页面锁竖屏；iPad：所有页面都能旋转。
@MainActor
final class OrientationPolicy {
    static let shared = OrientationPolicy()
    private(set) var allowsLandscapeOnPhone = false
    private var landscapeHolders = 0
    /// 当前视频页是竖屏视频：整个界面锁竖屏，不跟着设备旋转。
    private(set) var portraitLocked = false

    func setPortraitLocked(_ locked: Bool) {
        guard portraitLocked != locked else { return }
        portraitLocked = locked
        StatusBarStyleCenter.shared.orientationPolicyChanged()
    }

    /// 视频页可能叠着推入（相关推荐里再点一个视频）：按持有数计，最后一个离开才锁回竖屏。
    func retainLandscape() { landscapeHolders += 1; setPhoneLandscapeAllowed(true) }
    /// 返回：是否已没有任何视频页持有横屏许可。
    func releaseLandscape() -> Bool {
        landscapeHolders = max(0, landscapeHolders - 1)
        guard landscapeHolders == 0 else { return false }
        setPhoneLandscapeAllowed(false)
        return true
    }

    /// 进出全屏时临时收窄的方向。只通过"本应用支持哪些方向"表达，不向系统发几何请求：
    /// 那种请求在 iPhone Duo 展开后撤不掉，内屏会一直锁在那个方向。
    var forced: UIInterfaceOrientationMask? {
        didSet { if forced != oldValue { StatusBarStyleCenter.shared.orientationPolicyChanged() } }
    }

    var mask: UIInterfaceOrientationMask {
        if !DeviceLayout.isSmallPhone { return .all }
        return forced ?? (allowsLandscapeOnPhone && !portraitLocked ? .allButUpsideDown : .portrait)
    }

    func setPhoneLandscapeAllowed(_ allowed: Bool) {
        guard allowsLandscapeOnPhone != allowed else { return }
        allowsLandscapeOnPhone = allowed
        StatusBarStyleCenter.shared.orientationPolicyChanged()
    }
}

/// 请求界面方向（全屏时切横屏，退出时切回竖屏）。iPad 不强制。
@MainActor
enum OrientationRequest {
    static func landscape() { request(.landscape) }
    static func portrait() { request(.portrait) }

    /// 设备已经拿成要求的方向后放开限制（画面不会动）。
    static func relaxIfSatisfied() {
        guard let mask = OrientationPolicy.shared.forced else { return }
        let device = UIDevice.current.orientation
        guard mask == .portrait ? device == .portrait : device.isLandscape else { return }
        OrientationPolicy.shared.forced = nil
    }

    private static func request(_ mask: UIInterfaceOrientationMask) {
        guard DeviceLayout.isSmallPhone else { OrientationPolicy.shared.forced = nil; return }
        OrientationPolicy.shared.forced = mask
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { relaxIfSatisfied() }
    }
}
