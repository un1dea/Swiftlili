import SwiftUI
import SwiftliliKit

struct UpNextInfo: Equatable {
    let title: String
    let cover: URL?
    let seconds: Int
}

/// 播放快结束时右下角的「接下来播放」卡片（和 Mac 端同一套内容）。
struct UpNextOverlay: View {
    @ObservedObject var model: VideoPageModel
    /// 控制层压在画面上（笔记本姿态不是）：卡片要给它让位。
    var sharesScreenWithControls = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            // 动画挂在一直存在的容器上，出现 / 消失才有转场。
            ZStack(alignment: .bottomTrailing) {
                Color.clear.allowsHitTesting(false)
                if let info = model.upNext, let playback = model.playback {
                    UpNextCard(info: info, playback: playback, size: geo.size, lifts: sharesScreenWithControls,
                               onPlay: { model.acceptUpNext() }, onCancel: { model.cancelUpNext() })
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.82), value: model.upNext != nil)
        }
    }
}

private struct UpNextCard: View {
    let info: UpNextInfo
    @ObservedObject var playback: PlaybackState
    let size: CGSize
    let lifts: Bool
    let onPlay: () -> Void
    let onCancel: () -> Void

    var body: some View {
        // 控制层在时抬到底栏上面。
        let bottom: CGFloat = lifts && playback.controlsVisible ? (playback.isFullscreen ? 118 : 100) : 12
        // Duo 合上时画面伸到右侧系统栏下面，内嵌时也要让开。
        let right = playback.isFullscreen ? (DeviceLayout.window?.safeAreaInsets.right ?? 0)
            : SafeInsets.playerTopBarTrailing(fullscreen: false)
        // 内嵌的矮画面放不下控制层和卡片两样：控制层出来时卡片先让开，免得盖住播放键。
        let yields = lifts && !playback.isFullscreen && size.height < 340 && playback.controlsVisible
        HStack(spacing: 12) {
            if let cover = info.cover, size.width >= 500 {
                CachedImage(url: URL(string: cover.absoluteString + "@480w_270h_1c.webp"))
                    .frame(width: 112, height: 63)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("接下来播放 · \(info.seconds) 秒")
                    .font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                Text(info.title).font(.footnote.weight(.semibold)).lineLimit(2)
                HStack(spacing: 8) {
                    Button(action: onPlay) {
                        Text("立即播放").font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(Color("AccentColor"), in: Capsule())
                    }
                    Button(action: onCancel) {
                        Text("取消").font(.caption.weight(.medium))
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(.white.opacity(0.18), in: Capsule())
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(width: min(200, size.width * 0.55), alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(10)
        .modifier(FloatingGlassRounded(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
        .padding(.trailing, 12 + right)
        .padding(.bottom, bottom)
        .opacity(yields ? 0 : 1)
        .allowsHitTesting(!yields)
        .accessibilityHidden(yields)
        .animation(.easeInOut(duration: 0.2), value: playback.controlsVisible)
    }
}
