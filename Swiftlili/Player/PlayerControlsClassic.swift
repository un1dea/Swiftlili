import SwiftUI

/// 传统样式的控制栏（设置里可选），版式照 B 站网页版：通栏细进度条，下面一排无底色的图标。
///
/// 只有排版在这里；按钮、菜单、发送框、进度条都是 `PlayerControls` 的同一套部件，加功能改那边，
/// 两种排版各放一次位置即可。
extension PlayerControls {
    var classicBar: some View {
        VStack(spacing: 0) {
            if !controller.isLive {
                PlayerScrubber(controller: controller, part: .track, onInteractionChanged: onInteractionChanged)
            }
            classicRow
        }
        .buttonStyle(PlayerChipButtonStyle())
        .foregroundStyle(Color.glassPrimary)
        .padding(.horizontal, 12).padding(.top, 28).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        // 空白处也要吃掉点击，不能漏到画面上变成暂停 / 播放。
        .contentShape(Rectangle())
        .onTapGesture {}
        .background(
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.45), .black.opacity(0.78)],
                           startPoint: .top, endPoint: .bottom)
                .stageCorners(top: false)
                .allowsHitTesting(false)
        )
        // 直接画在画面和黑色渐变上：固定浅色。弹层里会换回 App 的外观。
        .environment(\.colorScheme, .dark)
        .environment(\.isClassicControls, true)
    }

    /// 左：播放 · 时间 · 章节；中：弹幕开关 · 设置 · 发送框；右：清晰度 · 倍速 · 字幕 · 音量 · 画中画 · 全屏。
    private var classicRow: some View {
        GeometryReader { geo in
            let (needFull, needCompact) = rowThresholds()
            // 时间比玻璃样式多占一段。
            let timeWidth: CGFloat = controller.isLive ? 70 : 100
            let tight = geo.size.width < needCompact + timeWidth
            let compact = tight || geo.size.width < needFull + timeWidth
            ZStack {
                if composing && compact && controller.danmakuEnabled {
                    HStack(spacing: 8) {
                        sendField(maxWidth: .infinity)
                        iconButton("xmark", help: "收起") { composing = false; fieldFocused = false }
                    }
                    .onAppear { fieldFocused = true }
                } else {
                    HStack(spacing: 14) {
                        HStack(spacing: 8) {
                            playButton
                            if controller.isLive {
                                HStack(spacing: 6) {
                                    Circle().fill(Color.red).frame(width: 7, height: 7)
                                    Text("直播中").font(.system(size: 12, weight: .semibold))
                                }
                                .fixedSize()
                            } else {
                                // 窗口够宽才带章节名。
                                PlayerScrubber(controller: controller,
                                               part: .info(showsChapter: geo.size.width >= needFull + 320),
                                               onInteractionChanged: onInteractionChanged)
                                    .frame(maxWidth: 260, alignment: .leading)
                                    .fixedSize()
                            }
                        }
                        HStack(spacing: 4) { danmakuGroup(compact: compact) }
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            if !controller.episodeChoices.isEmpty { episodeMenu }
                            if tight {
                                moreMenu
                            } else {
                                qualityMenu
                                if !controller.isLive { speedMenu }
                                if !controller.subtitleOptions.isEmpty { subtitleMenu }
                            }
                            VolumeControl(controller: controller, onPresentationChanged: onInteractionChanged)
                            if controller.isPiPAvailable, !tight {
                                iconButton(controller.isPiPActive ? "pip.exit" : "pip.enter",
                                           help: controller.isPiPActive ? "退出画中画" : "画中画") { controller.togglePictureInPicture() }
                            }
                            iconButton(controller.isVideoFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                       help: controller.isVideoFullscreen ? "退出全屏（F）" : "全屏（F）") { controller.toggleFullScreen() }
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .menuStyle(.borderlessButton)
        .font(.system(size: 12, weight: .medium))
        .frame(height: 36)
    }
}
