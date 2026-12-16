import AppKit
import SwiftUI
import SwiftliliKit

/// 播放控制条（视频页 / 直播间 / 全屏共用）。
///
/// 布局（从上到下）：
/// 1. 进度条：已播时间 · 可拖动的进度条（悬停变粗、显示拖动时间气泡）· 总时长；
/// 2. 按钮行：左边 播放 / 音量；中间 弹幕开关 + 发送框（弹幕开着时）+ 弹幕设置；右边 清晰度 · 倍速 · 全屏。
/// 最常用的在两端（播放在左下、全屏在右下），与系统播放器的位置一致。
struct PlayerControls: View {
    /// 控件栏从画面底部往上占用的高度（点）。手势层要把这一条让出去，否则控件点不到。
    /// 故意写死成一个偏大的上界：算错的代价是"控件偶尔点不到"这种极难复现的毛病。
    static let reservedHeight: CGFloat = 108

    @ObservedObject var controller: PlaybackController
    var onInteractionChanged: (Bool) -> Void = { _ in }
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var isShowingDanmakuSettings = false
    @State private var draft = ""
    @State private var isSending = false
    @State private var sendError: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            if controller.isLive {
                HStack(spacing: 7) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("直播中").font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                }
            } else {
                // 进度条单独成一个小视图：只有它观察进度，控件栏其它部分不会每 0.1 秒跟着重算。
                PlayerScrubber(controller: controller, onInteractionChanged: onInteractionChanged)
            }
            buttonRow
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .tint(.primary)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16).padding(.top, 30).padding(.bottom, 10)
        // 传统的整宽控制栏：贴在画面底边、铺满宽度，背景是自下而上渐深的黑色渐变（不做背景模糊，原因见 `PlayerControlSurface` 的旧注释：
        // 全屏下对视频做实时模糊是整机死机的嫌疑之一）。
        .frame(maxWidth: .infinity)
        // 控制栏的空白处也要"吃"掉点击：点歪了按钮不能漏到下层，被当成"点击画面 = 暂停/播放"。
        .contentShape(Rectangle())
        .onTapGesture {}
        .background(
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.45), .black.opacity(0.82)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
        .onChange(of: isShowingDanmakuSettings) { onInteractionChanged($0 || fieldFocused) }
        .onChange(of: fieldFocused) { focused in
            appState.isTextInputFocused = focused
            onInteractionChanged(focused || isShowingDanmakuSettings)
        }
        .onDisappear {
            if fieldFocused { appState.isTextInputFocused = false }
            onInteractionChanged(false)
        }
    }

    // MARK: 按钮行

    private var buttonRow: some View {
        GeometryReader { geo in
            // 宽度够：弹幕组居中于整条控制栏；不够：改为夹在左右按钮之间，输入框随剩余空间收缩，避免与右侧按钮重叠。
            let roomy = geo.size.width >= 780
            ZStack {
                HStack(spacing: 12) {
                    iconButton(controller.isPlaying ? "pause.fill" : "play.fill",
                               help: controller.isPlaying ? "暂停（空格）" : "播放（空格）") { controller.togglePlayback() }
                    VolumeControl(controller: controller, onPresentationChanged: onInteractionChanged)
                    if roomy {
                        Spacer(minLength: 0)
                    } else {
                        HStack(spacing: 8) { danmakuGroup(compact: true) }
                            .frame(maxWidth: .infinity)
                    }
                    qualityMenu
                    if !controller.isLive { speedMenu }
                    if controller.isPiPAvailable {
                        iconButton(controller.isPiPActive ? "pip.exit" : "pip.enter",
                                   help: controller.isPiPActive ? "退出画中画" : "画中画") { controller.togglePictureInPicture() }
                    }
                    iconButton(controller.isVideoFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               help: controller.isVideoFullscreen ? "退出全屏（F）" : "全屏（F）") { controller.toggleFullScreen() }
                }
                if roomy {
                    HStack(spacing: 12) { danmakuGroup(compact: false) }
                }
            }
            .frame(height: geo.size.height)
        }
        .menuStyle(.borderlessButton)
        .font(.system(size: 12, weight: .medium))
        // 固定行高：开 / 关弹幕时多出的发送框（28pt）不能让整条控制栏变高变矮。
        .frame(height: 28)
    }

    // MARK: 弹幕：开关 · 发送框 · 设置

    @ViewBuilder private func danmakuGroup(compact: Bool) -> some View {
        // 弹幕图标与 iOS 一致（自定义矢量）；关闭时变淡并加一道斜杠。
        Button { controller.danmakuEnabled.toggle() } label: {
            ZStack {
                Image("IconDanmaku").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 17, height: 17)
                    .opacity(controller.danmakuEnabled ? 1 : 0.55)
                if !controller.danmakuEnabled {
                    Capsule().frame(width: 1.5, height: 19).rotationEffect(.degrees(45))
                }
            }
            .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .help(controller.danmakuEnabled ? "关闭弹幕（D）" : "开启弹幕（D）")
        .accessibilityLabel(controller.danmakuEnabled ? "关闭弹幕" : "开启弹幕")

        if controller.danmakuEnabled {
            if !controller.isLive { sendField(compact: compact) }
            iconButton("slider.horizontal.3", help: "弹幕设置") { isShowingDanmakuSettings.toggle() }
                .popover(isPresented: $isShowingDanmakuSettings, arrowEdge: .top) { DanmakuSettingsPopover(controller: controller) }
        }
    }

    /// 内嵌的弹幕发送框：开着弹幕时直接在控制条里输入，回车发送；不用再点开弹窗。
    private func sendField(compact: Bool) -> some View {
        HStack(spacing: 6) {
            TextField(controller.canSendDanmaku ? (appState.user == nil ? "登录后发弹幕" : "发个弹幕…") : "暂不可发送",
                      text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($fieldFocused)
                .disabled(!controller.canSendDanmaku || appState.user == nil || isSending)
                .onSubmit { send() }
                .onExitCommand { fieldFocused = false; draft = "" }
            if isSending {
                ProgressView().controlSize(.small)
            } else if !draft.isEmpty {
                if !compact || draft.count > 100 {
                    Text("\(draft.count)/100")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(draft.count > 100 ? .red : .secondary)
                        .lineLimit(1).fixedSize()
                }
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 16))
                }
                .disabled(draft.count > 100)
                .help("发送（回车）")
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: compact ? 56 : 120, idealWidth: 220, maxWidth: compact ? .infinity : 260, minHeight: 28, maxHeight: 28)
        .background(Color.white.opacity(fieldFocused ? 0.16 : 0.10), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(sendError == nil ? 0.0 : 0.6), lineWidth: 1))
        .help(sendError ?? "")
        .onChange(of: draft) { _ in sendError = nil }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 100, !isSending else { return }
        isSending = true
        Task {
            do {
                try await controller.sendDanmaku(text)
                draft = ""
                fieldFocused = false
            } catch {
                sendError = error.localizedDescription
                draft = text
            }
            isSending = false
        }
    }

    // MARK: 菜单

    private var qualityMenu: some View {
        Menu {
            ForEach(controller.qualityOptions, id: \.0) { quality in
                Button {
                    controller.requestQuality(quality.0)
                } label: {
                    if quality.0 == controller.selectedQuality {
                        Label(quality.1, systemImage: "checkmark")
                    } else if controller.vipRequiredQualities.contains(quality.0), !controller.hasVIPAccess {
                        Label("\(quality.1) · 大会员", systemImage: "lock.fill")
                    } else { Text(quality.1) }
                }
                .disabled(controller.vipRequiredQualities.contains(quality.0) && !controller.hasVIPAccess)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "tv")
                Text(selectedQualityName).lineLimit(1)
            }
        }
        .modifier(MontereyCompactPlayerMenu())
        .fixedSize()
        .help("清晰度")
    }

    private var speedMenu: some View {
        Menu {
            ForEach(PlaybackController.speedChoices, id: \.self) { rate in
                Button { controller.setRate(rate) } label: {
                    if rate == controller.speed { Label(PlaybackController.rateLabel(rate), systemImage: "checkmark") }
                    else { Text(PlaybackController.rateLabel(rate)) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "speedometer")
                Text(PlaybackController.rateLabel(controller.speed)).monospacedDigit()
            }
        }
        .modifier(MontereyCompactPlayerMenu())
        .fixedSize()
        .help("播放速度（[ 减速 / ] 加速）")
    }

    private var selectedQualityName: String {
        controller.qualityOptions.first(where: { $0.0 == controller.selectedQuality })?.1 ?? "清晰度"
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - 进度条

/// 进度条：4pt 细条，悬停变 6pt 并显示拖动手柄；拖动时头顶显示目标时间。
/// 点击任意位置直接跳转；拖动期间画面不 seek，松手时才跳（和旧行为一致）。
struct PlayerScrubber: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject private var clock: PlaybackClock
    var onInteractionChanged: (Bool) -> Void
    @State private var isHovering = false
    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0

    init(controller: PlaybackController, onInteractionChanged: @escaping (Bool) -> Void) {
        self.controller = controller
        self.clock = controller.clock
        self.onInteractionChanged = onInteractionChanged
    }

    private var duration: Double { max(1, controller.durationSeconds) }
    private var fraction: Double { isScrubbing ? scrubFraction : min(1, max(0, clock.timeSeconds / duration)) }

    var body: some View {
        HStack(spacing: 10) {
            Text(format(isScrubbing ? scrubFraction * duration : clock.timeSeconds))
                .frame(minWidth: 40, alignment: .trailing)
            track
            Text(format(controller.durationSeconds)).frame(minWidth: 40, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .onDisappear { if isScrubbing { onInteractionChanged(false) } }
    }

    private var track: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h: CGFloat = (isHovering || isScrubbing) ? 6 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2)).frame(height: h)
                Capsule().fill(Color.white.opacity(0.28)).frame(width: max(0, w * min(1, max(0, clock.bufferedSeconds / duration))), height: h)
                Capsule().fill(Color.white).frame(width: max(0, w * fraction), height: h)
                if isHovering || isScrubbing {
                    Circle().fill(Color.white).frame(width: 13, height: 13)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: min(max(w * fraction - 6.5, 0), w - 13))
                }
                if isScrubbing {
                    Text(format(scrubFraction * duration))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .offset(x: min(max(w * scrubFraction - 22, 0), max(w - 46, 0)), y: -24)
                }
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isScrubbing { isScrubbing = true; onInteractionChanged(true) }
                        scrubFraction = min(1, max(0, value.location.x / max(w, 1)))
                    }
                    .onEnded { value in
                        let f = min(1, max(0, value.location.x / max(w, 1)))
                        controller.seek(to: f * duration)      // 先发布目标，再切回实时值，手柄不会闪回旧位置
                        isScrubbing = false
                        onInteractionChanged(false)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .accessibilityElement()
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(format(clock.timeSeconds)) / \(format(controller.durationSeconds))")
            .accessibilityAdjustableAction { direction in
                controller.seek(by: direction == .increment ? 5 : -5)
            }
        }
        .frame(height: 24)
    }

    private func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let v = Int(seconds)
        return v >= 3600 ? String(format: "%d:%02d:%02d", v / 3600, v / 60 % 60, v % 60)
                         : String(format: "%d:%02d", v / 60, v % 60)
    }
}

// MARK: - 弹幕设置

/// 弹幕设置弹层：形式（正常 / 简洁）和外观（不透明度、显示区域、字号、速度）。
/// 形式只改**本次**会话（和以前一样，全局默认在设置窗口里）；外观是全局的，调了立刻看到效果。
struct DanmakuSettingsPopover: View {
    @ObservedObject var controller: PlaybackController
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("弹幕形式").font(.system(size: 12, weight: .semibold))
                FullWidthSegmented(
                    options: [("正常", true), ("简洁", false)],
                    selection: Binding(get: { controller.flowingDanmaku }, set: { controller.flowingDanmaku = $0 }),
                    height: 24, fontSize: 12)
                Text(controller.flowingDanmaku ? "弹幕从右向左滚动，顶部和底部有固定弹幕。"
                                               : "只在画面右侧显示最近几条，安静不遮挡。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Divider()
            row("不透明度") {
                Slider(value: $settings.danmakuOpacity, in: 0.2...1)
                Text("\(Int(settings.danmakuOpacity * 100))%").frame(width: 40, alignment: .trailing)
            }
            if controller.flowingDanmaku {
                row("显示区域") {
                    FullWidthSegmented(
                        options: [("1/4", 0.25), ("半屏", 0.5), ("3/4", 0.75), ("全屏", 1.0)],
                        selection: $settings.danmakuArea, height: 24, fontSize: 12)
                }
                row("滚动速度") {
                    FullWidthSegmented(
                        options: [("慢", 0.75), ("标准", 1.0), ("快", 1.5)],
                        selection: $settings.danmakuSpeed, height: 24, fontSize: 12)
                }
            }
            row("字号") {
                FullWidthSegmented(
                    options: [("小", 0.8), ("标准", 1.0), ("大", 1.25)],
                    selection: $settings.danmakuFontScale, height: 24, fontSize: 12)
            }
        }
        .padding(16)
        .frame(width: 300)
        // 控制条是深色的，弹层是独立窗口：按应用实际外观显示，别继承深色覆盖。
        .environment(\.colorScheme, NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) { content() }.font(.system(size: 12))
        }
    }
}
