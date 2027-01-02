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
    /// nil = 正在换下一个视频。
    let playback: PlaybackState?
    let danmaku: DanmakuSession
    let fold: CGRect
    var title = ""
    var subtitle = ""
    var isLive = false
    var qualityMenu: AnyView?
    /// 叠在上半屏画面上的「接下来播放」。
    var upNext: AnyView?
    /// 下屏底部：相关推荐，番剧是选集，直播是聊天。
    var shelf: AnyView?
    var errorMessage: String?
    let onBack: () -> Void

    var body: some View {
        // 画面比例、取色随播放状态刷新。
        if let playback { LaptopObserved(playback: playback) { stage($0) } } else { stage(nil) }
    }

    private func stage(_ playback: PlaybackState?) -> some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).minY
            let upper = max(0, fold.minY - origin)
            let lowerY = max(upper, fold.maxY - origin)
            let safe = DeviceLayout.window?.safeAreaInsets ?? .zero
            let aspect = max(playback?.ambientAspect ?? 16 / 9, 0.1)
            let videoWidth = min(geo.size.width, upper * aspect)
            let video = CGSize(width: videoWidth, height: videoWidth / aspect)
            ZStack(alignment: .top) {
                Color.black

                // 按画面比例自适应、长边铺满、不裁切；底边贴着折痕（上半屏底部对齐），上方空出的部分保持纯黑。
                Group {
                    if let playback {
                        PlayerSurface(playback: playback, overlay: danmaku.canvas, attachesPiP: true)
                            .frame(width: video.width, height: video.height)
                            .overlay(CommandDanmakuOverlay(playback: playback, controlsOverlapVideo: false))
                            .overlay { upNext }
                    } else if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center).padding(24)
                            .frame(width: video.width, height: video.height)
                    } else {
                        ProgressView().tint(.white).frame(width: video.width, height: video.height)
                    }
                }
                .frame(width: geo.size.width, height: upper, alignment: .bottom)

                ZStack(alignment: .top) {
                    if let playback {
                        Color.clear.frame(height: 0)
                            .onAppear { playback.showsPanelGlow = true }
                            .onDisappear { playback.showsPanelGlow = false }
                            .id(ObjectIdentifier(playback))       // 换视频会换播放状态，要重新登记
                    }
                    // 画面的光越过铰链，照亮面板上沿。
                    if let frame = playback?.ambientStrip {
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
                        if let playback {
                            PlayerControlsView(playback: playback, danmaku: danmaku, isFullscreen: false,
                                               onLeading: onBack, isLive: isLive, qualityMenu: qualityMenu)
                                .asPanel(title: title, subtitle: subtitle)
                                // 直播：控制台只占标题和一排按键，其余给聊天。
                                .frame(height: isLive ? 170 : nil)
                        } else {
                            Spacer(minLength: 0)
                        }
                        if let shelf {
                            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
                            shelf.padding(.top, isLive ? 0 : 14).padding(.horizontal, isLive ? 6 : 0)
                        }
                    }
                    .padding(.bottom, max(safe.bottom, 12))
                }
                .frame(width: geo.size.width, height: max(0, geo.size.height - lowerY))
                .offset(y: lowerY)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

/// 播放状态一变就重画版面（`LaptopStage` 在换视频时没有播放状态，不能直接 `@ObservedObject`）。
private struct LaptopObserved<Content: View>: View {
    @ObservedObject var playback: PlaybackState
    @ViewBuilder let content: (PlaybackState) -> Content
    var body: some View { content(playback) }
}

/// 下屏的相关推荐：横向滑动，点一下就在本页换过去。
struct LaptopRelated: View {
    let videos: [Video]
    let isLoading: Bool
    let onSelect: (Video) -> Void

    private static let width: CGFloat = 180
    private static let coverHeight: CGFloat = 101

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("相关推荐").font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 20)
            // 高度按真实文字撑好：加载中、换视频时版面不跳。
            card(title: "题\n题", creator: "题") { Color.clear }
                .frame(maxWidth: .infinity)
                .hidden()
                .overlay {
                    if isLoading {
                        ProgressView().tint(.white)
                    } else {
                        RowCollection(items: videos, axis: .horizontal, itemWidth: Self.width, margin: 20, rowSpacing: 12) { video in
                            Button { onSelect(video) } label: {
                                card(title: video.title, creator: video.creator) {
                                    CoverImage(url: video.thumbnailURL.flatMap { URL(string: $0.absoluteString + "@480w_270h_1c.webp") },
                                               radius: 12, scrimHeight: video.duration.isEmpty ? 0 : 44) {
                                        if !video.duration.isEmpty { CoverDuration(text: video.duration) }
                                    }
                                }
                                .frame(maxHeight: .infinity, alignment: .top)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
        }
    }

    private func card(title: String, creator: String, @ViewBuilder cover: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            cover().frame(width: Self.width, height: Self.coverHeight)
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(.white)
                .multilineTextAlignment(.leading).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Text(creator).font(.caption2).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                .padding(.top, 3)
        }
        .frame(width: Self.width, alignment: .leading)
    }
}
