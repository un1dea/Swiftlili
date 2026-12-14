import AVFoundation
import SwiftUI
import UIKit

/// 画面层：一个 `AVPlayerLayer`，上面叠弹幕画布。内联和全屏各有一个 surface，共用同一个播放器和画布。
struct PlayerSurface: UIViewRepresentable {
    let playback: PlaybackState
    let overlay: UIView
    var attachesPiP = false

    final class SurfaceView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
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

    var mask: UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom != .phone { return .all }
        return allowsLandscapeOnPhone ? .allButUpsideDown : .portrait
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

    private static func request(_ mask: UIInterfaceOrientationMask) {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
