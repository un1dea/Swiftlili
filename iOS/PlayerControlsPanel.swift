import SwiftUI
import SwiftliliKit

/// 笔记本姿态下屏的控制台。控件不压在画面上，单独排版：标题行 → 进度条 → 一排操作。
/// 按钮、菜单、进度条和画面上的控制层是同一套部件。
extension PlayerControlsView {
    var panelBody: some View {
        VStack(spacing: 0) {
            panelHeader
            Spacer(minLength: 12)
            // 直播没有进度条，下面留给聊天。
            if !isLive {
                panelProgress
                Spacer(minLength: 12)
            }
            panelDeck
            Spacer(minLength: 12)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private var panelHeader: some View {
        HStack(spacing: 14) {
            Button(action: onLeading) {
                Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                    .frame(width: 44).modifier(PlayerGlassChip())
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel("返回")
            VStack(alignment: .leading, spacing: 2) {
                Text(panelTitle).font(.headline).lineLimit(1)
                HStack(spacing: 5) {
                    if isLive {
                        Circle().fill(Color("AccentColor")).frame(width: 7, height: 7)
                        Text("直播中").foregroundStyle(Color("AccentColor"))
                    }
                    if !panelSubtitle.isEmpty { Text(panelSubtitle).foregroundStyle(.white.opacity(0.55)) }
                }
                .font(.caption).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            sleepTimerButton
            AirPlayButton().frame(width: 44, height: 44)
                .background(Color.clear.modifier(PlayerGlassChip()).allowsHitTesting(false))
        }
    }

    private var panelProgress: some View {
        VStack(spacing: 2) {
            Scrubber(playback: playback)
                .overlay(alignment: .top) { SeekPreviewCard(playback: playback, maxWidth: 208) }
            // 时间分在进度条两端，章节名居中。
            ZStack {
                HStack {
                    Text(timeText(playback.isScrubbing ? playback.scrubTime : playback.currentTime))
                    Spacer()
                    Text(timeText(playback.duration)).foregroundStyle(.white.opacity(0.55))
                }
                .monospacedDigit()
                .allowsHitTesting(false)
                if let current = playback.chapters.chapter(at: playback.currentTime) {
                    chapterMenu(current).padding(.horizontal, 72)
                }
            }
            .font(.footnote.weight(.semibold))
            .frame(height: 28)
            .opacity(playback.isScrubbing ? 0 : 1)
        }
    }

    /// 左弹幕、中播放、右画面设置：播放键固定在正中，不受两侧宽窄影响。
    private var panelDeck: some View {
        ZStack {
            HStack(spacing: 22) {
                if !isLive { panelSkip("gobackward.10", label: "后退 10 秒") { playback.skip(-10) } }
                ZStack {
                    if playback.isBuffering {
                        PlayerSpinner(size: 36)
                            .overlay(alignment: .bottom) { if !isLive { NetworkSpeedText().offset(y: 24) } }
                    } else {
                        Button { impact(.light); playback.togglePlay() } label: {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 72, height: 72)
                                .background(.white, in: Circle())
                        }
                        .buttonStyle(PlayerPressStyle())
                        .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
                    }
                }
                .frame(width: 72, height: 72)
                if !isLive { panelSkip("goforward.10", label: "快进 10 秒") { playback.skip(10) } }
            }
            HStack(spacing: 0) {
                panelGroup { DanmakuControls(danmaku: danmaku, onCompose: isLive ? onCompose : { playback.isComposing = true }) }
                Spacer(minLength: 0)
                if qualityMenu != nil || !isLive {
                    panelGroup {
                        if let qualityMenu { qualityMenu }
                        if !isLive { subtitleMenu; rateMenu }
                    }
                }
            }
            .opacity(playback.isScrubbing ? 0 : 1)
        }
    }

    private func panelSkip(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button { impact(.medium); action() } label: {
            Image(systemName: symbol).font(.system(size: 28, weight: .medium))
                .frame(width: 52, height: 52).contentShape(Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(label)
    }

    private func panelGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) { content() }
            .padding(.horizontal, 6)
            .frame(height: 48)
            .background(.white.opacity(0.1), in: Capsule())
    }
}
