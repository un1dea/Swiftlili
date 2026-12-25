import SwiftUI
import UIKit
import SwiftliliKit

/// iPhone Duo 半折叠、铰链横着（像笔记本）时：返回铰链占的区域（窗口坐标），否则 nil。
struct LaptopFoldReader: UIViewRepresentable {
    @Binding var fold: CGRect?

    final class Sentinel: UIView {
        var report: ((CGRect?) -> Void)?
        private var last: CGRect??
        override func layoutSubviews() {
            super.layoutSubviews()
            var rect: CGRect?
            if #available(iOS 27.1, *) {
                rect = reservedRegions(kind: .division)
                    .first { $0.isActive && $0.frame.width > $0.frame.height }?.frame
            }
            guard last != .some(rect) else { return }
            last = .some(rect)
            DispatchQueue.main.async { [report] in report?(rect) }
        }
    }

    /// 挂一个铺满窗口的哨兵：保留区是按视图坐标给的，铺满窗口即窗口坐标。
    final class Anchor: UIView {
        let sentinel = Sentinel()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { sentinel.removeFromSuperview(); return }
            sentinel.isUserInteractionEnabled = false
            sentinel.frame = window.bounds
            sentinel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.insertSubview(sentinel, at: 0)
            if #available(iOS 27.1, *) {
                // 铰链角度变化时补一次布局。
                sentinel.addInteraction(UIHingeInteraction { [weak sentinel] _, _ in sentinel?.setNeedsLayout() })
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.sentinel.report = { fold = $0 }
        return anchor
    }
    func updateUIView(_ view: Anchor, context: Context) { view.sentinel.report = { fold = $0 } }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.sentinel.removeFromSuperview() }
}

/// 笔记本姿态：上半屏放画面（长边铺满，上下留黑，画面的光只照到下半屏），下半屏是常驻的控制面板。
struct LaptopStage: View {
    @ObservedObject var playback: PlaybackState
    let danmaku: DanmakuSession
    let fold: CGRect
    var title = ""
    var isLive = false
    var qualityMenu: AnyView?
    let onBack: () -> Void

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).minY
            let upper = max(0, fold.minY - origin)
            let lowerY = max(upper, fold.maxY - origin)
            let safe = DeviceLayout.window?.safeAreaInsets ?? .zero
            let aspect = max(playback.ambientAspect, 0.1)
            let videoWidth = min(geo.size.width, upper * aspect)
            let video = CGSize(width: videoWidth, height: videoWidth / aspect)
            ZStack(alignment: .top) {
                Color.black

                // 按画面比例自适应、长边铺满、不裁切；底边贴着折痕（上半屏底部对齐），上方空出的部分保持纯黑。
                PlayerSurface(playback: playback, overlay: danmaku.canvas, attachesPiP: true)
                    .frame(width: video.width, height: video.height)
                    .overlay(CommandDanmakuOverlay(playback: playback, controlsOverlapVideo: false))
                    .frame(width: geo.size.width, height: upper, alignment: .bottom)

                ZStack(alignment: .top) {
                    // 画面的光越过铰链，照亮面板上沿。
                    if let frame = playback.ambientStrip {
                        CrossfadingImage(image: frame)
                            // 比面板宽出一截再虚化：虚化出的软边落在屏幕外，不露矩形轮廓。
                            .frame(width: geo.size.width * 1.4, height: 200)
                            .scaleEffect(x: 1, y: -1)
                            .blur(radius: 40)
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                         .init(color: .black, location: 0.3),
                                                         .init(color: .clear, location: 1)],
                                                 startPoint: .top, endPoint: .bottom))
                            .opacity(0.55)
                            .frame(width: geo.size.width)
                            .allowsHitTesting(false)
                    }
                    VStack(spacing: 0) {
                        if !title.isEmpty {
                            Text(title).font(.headline).foregroundStyle(.white).lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.top, 16)
                        }
                        PlayerControlsView(playback: playback, danmaku: danmaku, isFullscreen: false,
                                           onLeading: onBack, isLive: isLive, qualityMenu: qualityMenu)
                            .asPanel()
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, safe.bottom)
                }
                .frame(width: geo.size.width, height: max(0, geo.size.height - lowerY))
                .offset(y: lowerY)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}
