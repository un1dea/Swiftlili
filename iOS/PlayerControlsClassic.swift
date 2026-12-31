import SwiftUI
import SwiftliliKit

/// 播放界面的样式（设置里可选），键名和 macOS 相同。
enum PlayerControlStyle: String, CaseIterable, Identifiable {
    case glass, classic
    static let key = "playerControlStyle"
    var id: String { rawValue }
    var title: String { self == .glass ? "玻璃" : "传统" }
}

private struct ClassicControlsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// 传统版：图标不带玻璃底，进度条是细线。
    var isClassicControls: Bool {
        get { self[ClassicControlsKey.self] }
        set { self[ClassicControlsKey.self] = newValue }
    }
}

/// 传统版底栏，版式照 B 站客户端：通栏细进度条，下面一排无底色的图标。
///
/// 只有排版在这里；按钮、菜单、进度条都是 `PlayerControlsView` 的同一套部件，加功能改那边，
/// 两种排版各放一次位置即可。
extension PlayerControlsView {
    /// 够宽（横屏全屏、iPad、Duo 展开）时时间和发送框进按钮行；窄时时间在进度条上方，发弹幕是图标。
    private var isWideRow: Bool { bottomBarWidth >= 560 }

    var classicBottomBar: some View {
        VStack(spacing: 0) {
            if !isLive {
                if !isWideRow { timeLine }
                Scrubber(playback: playback)
                    .overlay(alignment: .top) { SeekPreviewCard(playback: playback, maxWidth: isFullscreen ? 224 : 152) }
                    .padding(.horizontal, 14)
            }
            classicRow
                .padding(.horizontal, 6)
                // 拖动时按钮行让位给预览卡（只隐藏、不移除，进度条位置不动）。
                .opacity(playback.isScrubbing ? 0 : 1)
        }
        .padding(.bottom, 4)
        .padding(.trailing, hidesLeading ? topBarTrailing : 0)
        .shadow(color: .black.opacity(0.4), radius: 2)
    }

    private var classicRow: some View {
        HStack(spacing: 0) {
            barButton(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "暂停" : "播放") {
                impact(.light)
                playback.togglePlay()
            }
            if isLive {
                HStack(spacing: 6) {
                    Circle().fill(Color("AccentColor")).frame(width: 8, height: 8)
                    Text("直播").font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 6)
            } else if isWideRow {
                HStack(spacing: 6) {
                    timeLabel.fixedSize()
                    if let current = playback.chapters.chapter(at: playback.currentTime) {
                        Text("·").opacity(0.5).accessibilityHidden(true)
                        chapterMenu(current)
                    }
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                // 章节名先排，发送框用剩下的宽度。
                .layoutPriority(1)
            }
            DanmakuControls(danmaku: danmaku, onCompose: isWideRow ? nil : compose)
            if isWideRow, danmaku.isEnabled, let compose {
                Button(action: compose) {
                    Text("发个弹幕…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: 240, minHeight: 32, alignment: .leading)
                        .background(Color.white.opacity(0.18), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.leading, 6)
                .accessibilityLabel("发弹幕")
            }
            Spacer(minLength: 0)
            if let qualityMenu { qualityMenu }
            subtitleMenu
            if !isLive { rateMenu }
            fullscreenButton
        }
    }

    /// 发弹幕：直播间用页面给的入口，点播弹输入框（会暂停）。
    private var compose: (() -> Void)? {
        isLive ? onCompose : { playback.isComposing = true }
    }
}
