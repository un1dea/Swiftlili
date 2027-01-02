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
    /// 故意写死成一个偏大的上界：算错的代价是"控件偶尔点不到"这种极难复现的毛病。两种样式的栏高不同。
    static var reservedHeight: CGFloat { SettingsStore.shared.playerControlStyle == .classic ? 88 : 116 }

    /// 底部渐变：所有系统、所有玻璃样式一个标准，轻压到够托住时间和章节名。
    private static let scrim: [Color] = [.black.opacity(0), .black.opacity(0.3), .black.opacity(0.35)]

    @ObservedObject var controller: PlaybackController
    var onInteractionChanged: (Bool) -> Void = { _ in }
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var isShowingDanmakuSettings = false
    @State private var draft = ""
    /// 窄窗口里点了「发弹幕」，输入框盖住整行。
    @State var composing = false
    @State private var isSending = false
    @State private var sendError: String?
    @FocusState var fieldFocused: Bool
    /// 输入框里有字，包括输入法还没选定的拼音。
    @State private var fieldHasText = false

    /// 玻璃样式。传统样式在 `PlayerControlsClassic.swift`，两者只是排版不同，部件是同一套。
    private var glassBar: some View {
        VStack(spacing: 8) {
            if controller.isLive {
                HStack(spacing: 7) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("直播中").font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .environment(\.colorScheme, .dark)      // 直接写在画面上，下面是黑色渐变：固定浅色
            } else {
                // 进度条单独成一个小视图：只有它观察进度，控件栏其它部分不会每 0.1 秒跟着重算。
                PlayerScrubber(controller: controller, onInteractionChanged: onInteractionChanged)
            }
            buttonRow
        }
        .buttonStyle(PlayerChipButtonStyle())
        .foregroundStyle(Color.glassPrimary)
        .padding(.horizontal, 16).padding(.top, 30).padding(.bottom, 10)
        // 不用卡片 / 容器：控件直接浮在画面上，只靠底部渐变保证可读。
        .frame(maxWidth: .infinity)
        // 控制栏的空白处也要"吃"掉点击：点歪了按钮不能漏到下层，被当成"点击画面 = 暂停/播放"。
        .contentShape(Rectangle())
        .onTapGesture {}
        .background(
            LinearGradient(colors: Self.scrim, startPoint: .top, endPoint: .bottom)
                .stageCorners(top: false)
                .allowsHitTesting(false)
        )
        // 玻璃的深浅由公共方法决定（`GlassAdaptation`）；每个控件（`.sampledGlass()`）各看各的，弹出的菜单一起变。
        .samplesBackdrop()
    }

    var body: some View {
        Group {
            if settings.playerControlStyle == .classic { classicBar } else { glassBar }
        }
        .onAppear { openComposerIfRequested() }
        .onReceive(controller.$wantsDanmakuComposer) { wants in
            if wants { openComposerIfRequested() }
        }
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

    /// 三组：播放（左）· 弹幕（中左，输入框吃掉余下宽度）· 画面（右）。组内 4pt，组间至少 20pt。
    /// 变窄时依次让位：输入框收成图标（点开盖住整行）→ 清晰度 / 倍速 / 画中画收进「⋯」。
    /// 阈值按右侧实际有几个按钮算（番剧多了「选集」、有字幕多了字幕钮，固定阈值会让按钮挤出画面）。
    /// 估算宽度（pt）：文字钮约 72（清晰度 88），图标钮 36，间距 8；左侧播放 + 音量 + 弹幕开关 / 设置 + 组间距约 202。
    private var isClassic: Bool { settings.playerControlStyle == .classic }

    func rowThresholds() -> (full: CGFloat, compact: CGFloat) {
        var right: CGFloat = 70 + 34                                // 清晰度 + 全屏
        var rightCount = 2
        if !controller.episodeChoices.isEmpty { right += 52; rightCount += 1 }
        if !controller.isLive { right += 52; rightCount += 1 }
        if !controller.subtitleOptions.isEmpty { right += 34; rightCount += 1 }
        if controller.isPiPAvailable { right += 34; rightCount += 1 }
        right += CGFloat(rightCount - 1) * 8
        let left: CGFloat = 202 + 12                               // 12：余量
        return (left + 104 + right,                                // 发送框最窄 100 + 间距
                left + 36 + right)                                 // 发送框收成一个铅笔图标
    }

    private var buttonRow: some View {
        GeometryReader { geo in
            let (needFull, needCompact) = rowThresholds()
            let tight = geo.size.width < needCompact
            let compact = tight || geo.size.width < needFull
            ZStack {
                if composing && compact && controller.danmakuEnabled {
                    HStack(spacing: 8) {
                        sendField(maxWidth: .infinity)
                        iconButton("xmark", help: "收起") { composing = false; fieldFocused = false }
                    }
                    .onAppear { fieldFocused = true }
                } else {
                    HStack(spacing: 20) {
                        HStack(spacing: 8) {
                            playButton
                            VolumeControl(controller: controller, onPresentationChanged: onInteractionChanged)
                                .sampledGlass()
                        }
                        HStack(spacing: 8) { danmakuGroup(compact: compact) }
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            if tight {
                                // 选集常常很长，独立成一个按钮，不放进「⋯」。
                                if !controller.episodeChoices.isEmpty { episodeMenu }
                                moreMenu
                            } else {
                                if !controller.episodeChoices.isEmpty { episodeMenu }
                                qualityMenu
                                if !controller.isLive { speedMenu }
                                if !controller.subtitleOptions.isEmpty { subtitleMenu }
                                if controller.isPiPAvailable {
                                    iconButton(controller.isPiPActive ? "pip.exit" : "pip.enter",
                                               help: controller.isPiPActive ? "退出画中画" : "画中画") { controller.togglePictureInPicture() }
                                }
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
        // 固定行高：开 / 关弹幕时多出的发送框（28pt）不能让整条控制栏变高变矮。
        .frame(height: 32)
    }

    var moreMenu: some View {
        var items: [PopupItem] = []
        items += [.header("清晰度")] + qualityPopupItems
        if !controller.isLive { items += [.header("播放速度")] + speedPopupItems }
        if !controller.subtitleOptions.isEmpty { items += [.header("字幕")] + subtitlePopupItems }
        if controller.isPiPAvailable {
            items.append(PopupItem(id: "pip", title: controller.isPiPActive ? "退出画中画" : "画中画") { controller.togglePictureInPicture() })
        }
        return PlayerPopupMenu(items: items, circle: true, trailingEdge: true, onPresentationChanged: onInteractionChanged) {
            Image(systemName: "ellipsis")
        }
        .help("更多")
        .accessibilityLabel("更多")
    }

    // MARK: 弹幕：开关 · 发送框 · 设置

    @ViewBuilder func danmakuGroup(compact: Bool) -> some View {
        // 弹幕图标与 iOS 一致（自定义矢量）；关闭时变淡并加一道斜杠。
        Button { controller.danmakuEnabled.toggle() } label: {
            ZStack {
                Image("IconDanmaku").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 16, height: 16)
                    .opacity(controller.danmakuEnabled ? 1 : 0.55)
                if !controller.danmakuEnabled {
                    Capsule().frame(width: 1.5, height: 19).rotationEffect(.degrees(45))
                }
            }
            .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .help(controller.danmakuEnabled ? "关闭弹幕（D）" : "开启弹幕（D）")
        .accessibilityLabel(controller.danmakuEnabled ? "关闭弹幕" : "开启弹幕")
        .sampledGlass()

        if controller.danmakuEnabled {
            danmakuSettingsButton
            if compact {
                Button { composing = true } label: {
                    sendIcon.frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .help("发弹幕")
                .accessibilityLabel("发弹幕")
                .sampledGlass()
            } else {
                sendField(maxWidth: 260).padding(.leading, 4)
            }
        }
    }

    /// 「弹」字加小齿轮：一眼看出是弹幕的设置，不是通用调节。
    private var danmakuSettingsButton: some View {
        Button { isShowingDanmakuSettings.toggle() } label: {
            ZStack(alignment: .bottomTrailing) {
                Text("弹").font(.system(size: 12, weight: .semibold)).padding(.trailing, 3.5).padding(.bottom, 1)
                Image(systemName: "gearshape.fill").font(.system(size: 7, weight: .bold))
            }
            .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .help("弹幕设置")
        .accessibilityLabel("弹幕设置")
        .popover(isPresented: $isShowingDanmakuSettings, arrowEdge: .top) { DanmakuSettingsPopover(controller: controller) }
        .sampledGlass()
    }

    /// 发弹幕：弹幕横线 + 铅笔。图形约占画框的 3/4，18pt 时与这一排 12pt 的系统图标看起来一样大。
    private var sendIcon: some View {
        Image("IconDanmakuSend").renderingMode(.template).resizable().scaledToFit()
            .frame(width: 18, height: 18)
    }

    /// 内嵌的弹幕发送框：开着弹幕时直接在控制条里输入，回车发送；不用再点开弹窗。
    func sendField(maxWidth: CGFloat) -> some View {
        let canType = controller.canSendDanmaku && appState.user != nil
        // 从长到短，取放得下的第一个。
        let placeholders = controller.canSendDanmaku
            ? (appState.user == nil ? ["登录后发弹幕", "需登录"] : ["发个弹幕…", "发弹幕"])
            : ["暂不可发送", "不可发送"]
        return HStack(spacing: 6) {
            sendIcon
                .foregroundStyle(fieldFocused ? Color.glassPrimary : Color.glassSecondary)
            // 占位符自己画：系统占位符在画面上发灰、对比不够，且颜色改不了。
            ZStack(alignment: .leading) {
                if draft.isEmpty, !fieldHasText {
                    FittingPlaceholder(options: placeholders)
                        .foregroundStyle(Color.glassSecondary.opacity(canType ? 1 : 0.6))
                        .allowsHitTesting(false)
                }
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.glassPrimary)
                    .focused($fieldFocused)
                    .disabled(!canType || isSending)
                    .onSubmit { send() }
                    .onExitCommand { draft = ""; closeComposer() }
            }
            if isSending {
                ProgressView().controlSize(.small)
            } else if !draft.isEmpty {
                Text("\(draft.count)/\(controller.danmakuLimit)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(draft.count > controller.danmakuLimit ? Color.red : Color.glassSecondary)
                    .lineLimit(1).fixedSize()
                if !isClassic {
                    Button { send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
                            .foregroundStyle(draft.count > controller.danmakuLimit ? Color.glassSecondary : Color.glassHighlight)
                    }
                    .buttonStyle(.plain)
                    .disabled(draft.count > controller.danmakuLimit)
                    .help("发送（回车）")
                }
            }
            // 传统样式：发送钮一直贴在框的右端。
            if isClassic {
                Button { send() } label: {
                    Text("发送").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.glassOnHighlight)
                        .frame(width: 48, height: 28)
                        .background(Color.glassHighlight)
                }
                .buttonStyle(.plain)
                .disabled(!canType || isSending || draft.isEmpty || draft.count > controller.danmakuLimit)
                .opacity(!canType || draft.isEmpty || draft.count > controller.danmakuLimit ? 0.55 : 1)
                .help("发送（回车）")
            }
        }
        .padding(.leading, isClassic ? 9 : 12)
        .padding(.trailing, isClassic ? 0 : 12)
        // 点输入框以外的任何地方都退出输入（草稿保留）。
        .background(ClickOutsideMonitor(isActive: fieldFocused, onClickOutside: closeComposer))
        .background(EditorTextMonitor(isActive: fieldFocused, hasText: $fieldHasText))
        .frame(minWidth: 100, idealWidth: 220, maxWidth: maxWidth,
               minHeight: isClassic ? 28 : 32, maxHeight: isClassic ? 28 : 32)
        .modifier(SendFieldSurface(classic: isClassic, focused: fieldFocused, failed: sendError != nil))
        .animation(.easeOut(duration: 0.15), value: fieldFocused)
        .help(sendError ?? "")
        .onChange(of: draft) { _ in sendError = nil }
        .sampledGlass()
    }

    /// 回车唤起：展开（窄窗口）并聚焦输入框。控制栏刚出现时要等一拍，焦点才接得住。
    private func openComposerIfRequested() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard controller.wantsDanmakuComposer else { return }
            controller.wantsDanmakuComposer = false
            composing = true
            fieldFocused = true
        }
    }

    /// 退出输入：交还焦点，控制栏恢复定时收起，方向键 / 空格也回到播放器。
    private func closeComposer() {
        fieldFocused = false
        composing = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // 没打字直接回车 = 不发了。
        if text.isEmpty { draft = ""; closeComposer(); return }
        guard text.count <= controller.danmakuLimit, !isSending else { return }
        isSending = true
        Task {
            do {
                try await controller.sendDanmaku(text)
                draft = ""
                closeComposer()
            } catch {
                sendError = error.localizedDescription
                draft = text
            }
            isSending = false
        }
    }

    // MARK: 菜单

    /// 番剧选集：当前集打勾，点哪集播哪集。
    var episodeMenu: some View {
        let items = controller.episodeChoices.map { choice in
            PopupItem(id: "ep\(choice.id)", title: choice.title, isSelected: choice.isCurrent) {
                controller.selectEpisodeHandler?(choice.id)
            }
        }
        return PlayerPopupMenu(items: items, onPresentationChanged: onInteractionChanged) {
            Text("选集").lineLimit(1)
        }
        .help("选集")
        .accessibilityLabel("选集")
    }

    var qualityMenu: some View {
        PlayerPopupMenu(items: qualityPopupItems, onPresentationChanged: onInteractionChanged) {
            Text(shortQualityName).lineLimit(1)
        }
        .help("清晰度：\(selectedQualityName)")
    }

    private var qualityPopupItems: [PopupItem] {
        controller.qualityOptions.map { quality in
            let needsVIP = controller.vipRequiredQualities.contains(quality.0) && !controller.hasVIPAccess
            return PopupItem(id: "q\(quality.0)", title: quality.1,
                             trailingNote: needsVIP ? "大会员" : nil,
                             isSelected: quality.0 == controller.selectedQuality,
                             isDisabled: needsVIP) { controller.requestQuality(quality.0) }
        }
    }

    var subtitleMenu: some View {
        PlayerPopupMenu(items: subtitlePopupItems, circle: true, onPresentationChanged: onInteractionChanged) {
            Image(systemName: controller.selectedSubtitle == nil ? "captions.bubble" : "captions.bubble.fill")
        }
        .help("字幕")
    }

    private var subtitlePopupItems: [PopupItem] {
        [PopupItem(id: "sub-off", title: "关闭", isSelected: controller.selectedSubtitle == nil) { controller.selectSubtitle(nil) }]
        + controller.subtitleOptions.map { option in
            PopupItem(id: "sub-\(option.id)", title: option.name, isSelected: controller.selectedSubtitle == option.id) { controller.selectSubtitle(option.id) }
        }
    }

    var speedMenu: some View {
        PlayerPopupMenu(items: speedPopupItems, onPresentationChanged: onInteractionChanged) {
            Text(controller.speed == 1 ? "倍速" : PlaybackController.rateLabel(controller.speed)).monospacedDigit()
        }
        .help("播放速度（[ 减速 / ] 加速）")
    }

    private var speedPopupItems: [PopupItem] {
        PlaybackController.speedChoices.map { rate in
            PopupItem(id: "r\(rate)", title: PlaybackController.rateLabel(rate), isSelected: rate == controller.speed) { controller.setRate(rate) }
        }
    }

    /// 栏上用短名，完整名称在菜单和悬停提示里。
    private var shortQualityName: String {
        let name = selectedQualityName
        if name.contains("杜比") { return "杜比" }
        // "1080P 高码率" → "1080P+"，"1080P 60帧" 保留帧率，其余只取分辨率（"4K 超高清" → "4K"）。
        if name.contains("帧") { return name }
        let head = name.split(separator: " ").first.map(String.init) ?? name
        return name.contains("高码率") ? head + "+" : head
    }

    private var selectedQualityName: String {
        controller.qualityOptions.first(where: { $0.0 == controller.selectedQuality })?.1 ?? "清晰度"
    }

    /// 主按钮：品牌粉实心圆，是控制条上唯一的强调色元素。
    var playButton: some View {
        Button { controller.togglePlayback() } label: {
            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: isClassic ? 17 : 13, weight: .bold))
                .foregroundStyle(isClassic ? Color.glassPrimary : Color.glassOnHighlight)
                .frame(width: 34, height: isClassic ? 30 : 34)
                .background(Circle().fill(isClassic ? Color.clear : Color.glassHighlight))
                .shadow(color: isClassic ? .clear : Color.glassHighlight.opacity(0.45), radius: 6, y: 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(controller.isPlaying ? "暂停（空格）" : "播放（空格）")
        .accessibilityLabel(controller.isPlaying ? "暂停" : "播放")
    }

    func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: isClassic ? 14 : 12, weight: .medium))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .help(help)
        .accessibilityLabel(help)
        .sampledGlass()
    }
}

// MARK: - 进度条

/// 拖动进度条时的触控板震动（鼠标拖动时系统自动忽略）：每跨 5 秒一下，到头尾加重一下。
private final class ScrubHaptics {
    private var lastBucket = 0
    private var lastTick = Date.distantPast
    private var atEdge = false

    func begin(at time: Double) { lastBucket = Int(time / 5); atEdge = false }

    func move(to time: Double, duration: Double) {
        if time <= 0.01 || time >= duration - 0.01 {
            if !atEdge { atEdge = true; perform(.levelChange) }
            return
        }
        atEdge = false
        let bucket = Int(time / 5)
        // 长视频拖得快时一下跨很多格：限到每秒最多 20 下，免得变成持续嗡鸣。
        guard bucket != lastBucket, Date().timeIntervalSince(lastTick) >= 0.05 else { return }
        lastBucket = bucket
        lastTick = Date()
        perform(.alignment)
    }

    private func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// 进度条：4pt 细条，悬停变 6pt 并显示拖动手柄；拖动时头顶显示目标时间。
/// 点击任意位置直接跳转；拖动期间画面不 seek，松手时才跳（和旧行为一致）。
struct PlayerScrubber: View {
    /// `full`：时间和章节在轨道上面一行（玻璃样式）；传统样式把两者分开放。
    enum Part { case full, track, info(showsChapter: Bool) }
    var part: Part = .full
    @ObservedObject var controller: PlaybackController
    @ObservedObject private var clock: PlaybackClock
    var onInteractionChanged: (Bool) -> Void
    @ObservedObject private var preview = SeekPreviewStore.shared
    @State private var hoverX: CGFloat?
    @State private var isScrubbing = false
    @State private var scrubFraction: Double = 0
    @State private var haptics = ScrubHaptics()
    @State private var showingChapters = false
    @Environment(\.isClassicControls) private var classic

    init(controller: PlaybackController, part: Part = .full, onInteractionChanged: @escaping (Bool) -> Void) {
        self.part = part
        self.controller = controller
        self.clock = controller.clock
        self.onInteractionChanged = onInteractionChanged
    }

    private var isHovering: Bool { hoverX != nil }
    private var duration: Double { max(1, controller.durationSeconds) }
    private var fraction: Double { isScrubbing ? scrubFraction : min(1, max(0, clock.timeSeconds / duration)) }

    private var chapters: [VideoChapter] { controller.chapters }
    /// 鼠标指着（或正在拖到）的时间。
    private func pointedTime(trackWidth w: CGFloat) -> Double? {
        if isScrubbing { return scrubFraction * duration }
        return hoverX.map { min(1, max(0, Double($0 / max(w, 1)))) * duration }
    }

    var body: some View {
        Group {
            switch part {
            case .full:
                // 进度条独占一行，上面一行「时间 · 章节名」。信息行是悬浮层，不参与进度条的布局。
                timeline
                    .padding(.top, 16)
                    .overlay(alignment: .topLeading) { infoLine(chapters.chapter(at: fraction * duration)).padding(.leading, 10) }
            case .track:
                timeline
            case .info(let showsChapter):
                infoLine(showsChapter ? chapters.chapter(at: fraction * duration) : nil)
            }
        }
        .onDisappear { if isScrubbing || showingChapters { onInteractionChanged(false) } }
    }

    /// 左缘对齐下面首个按钮的图标边缘。
    private func infoLine(_ current: VideoChapter?) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(format(isScrubbing ? scrubFraction * duration : clock.timeSeconds))
                Text("/ \(format(controller.durationSeconds))").foregroundStyle(Color.glassPrimary.opacity(0.6))
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .allowsHitTesting(false)
            if let current {
                Text("·").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.glassPrimary.opacity(0.5))
                    .padding(.leading, 3).accessibilityHidden(true)
                chapterButton(current)
            }
        }
        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)      // 亮画面上也要看得清
        .frame(height: 20)
        .environment(\.colorScheme, .dark)      // 直接写在画面上，下面是黑色渐变：固定浅色
    }

    /// 当前章节名，点开是章节列表。
    private func chapterButton(_ current: VideoChapter) -> some View {
        Button { showingChapters.toggle() } label: {
            HStack(spacing: 4) {
                Text(current.title).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.7)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.glassPrimary.opacity(0.88))
            .padding(.horizontal, 6).frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChapterChipStyle())
        .help("视频章节")
        .accessibilityLabel("章节：\(current.title)")
        .popover(isPresented: $showingChapters, arrowEdge: .top) {
            ChapterList(chapters: chapters, current: current, format: format) { chapter in
                controller.seek(to: chapter.start)
                showingChapters = false
            }
        }
        .onChange(of: showingChapters) { onInteractionChanged($0) }
        .sampledGlass()
    }

    private var timeline: some View {
        // 两端对齐下面首尾按钮的图标边缘（按钮热区 28pt，图标两侧各留约 9pt）。
        track.padding(.horizontal, classic ? 4 : 10)
    }

    private var track: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h: CGFloat = (isHovering || isScrubbing) ? (classic ? 5 : 6) : (classic ? 3 : 4)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.glassPrimary.opacity(0.2))
                    Rectangle().fill(Color.glassPrimary.opacity(0.28)).frame(width: max(0, w * min(1, max(0, clock.bufferedSeconds / duration))))
                    Rectangle().fill(Color.glassHighlight).frame(width: max(0, w * fraction))
                }
                // 按章节切成几段；鼠标指着的那一段再高一点。
                .frame(width: w, height: h + 4)
                .mask(ChapterTrackShape(starts: chapters.map { $0.start / duration }, height: h,
                                        highlighted: pointedTime(trackWidth: w).flatMap { t in chapters.firstIndex { $0 == chapters.chapter(at: t) } }))
                // 手柄一直在视图树里、只改透明度：条件插入的视图在 ZStack 里淡出时会掉到轨道下面。
                Circle().fill(Color.white).frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: min(max(w * fraction - 6.5, 0), w - 13))
                    .opacity(isHovering || isScrubbing ? 1 : 0)
            }
            .frame(height: 24)
            .environment(\.colorScheme, .dark)      // 同上
            .overlay(alignment: .topLeading) {
                // 拖动时跟手柄，否则跟鼠标。
                if let f = isScrubbing ? scrubFraction : hoverX.map({ min(1, max(0, Double($0 / max(w, 1)))) }) {
                    previewBubble(at: f * duration, x: w * f, trackWidth: w)
                }
            }
            .overlay(HoverTracker { x in
                if x != nil { preview.prepare(bvid: controller.bvid, cid: controller.cid) }
                hoverX = x
            })
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let f = min(1, max(0, value.location.x / max(w, 1)))
                        if !isScrubbing { isScrubbing = true; onInteractionChanged(true); haptics.begin(at: f * duration) }
                        scrubFraction = f
                        haptics.move(to: f * duration, duration: duration)
                    }
                    .onEnded { value in
                        let f = min(1, max(0, value.location.x / max(w, 1)))
                        controller.seek(to: f * duration)      // 先发布目标，再切回实时值，手柄不会闪回旧位置
                        isScrubbing = false
                        onInteractionChanged(false)
                        // 按住拖动时收不到鼠标移动事件，`hoverX` 还停在按下的位置：按松手点重置，松在进度条外就收起预览。
                        let inside = (0...w).contains(value.location.x) && (0...24).contains(value.location.y)
                        hoverX = inside ? value.location.x : nil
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

    /// 轨道上方的预览：有缩略图时画面 + 时间，没有时只有时间。
    @ViewBuilder private func previewBubble(at time: Double, x: CGFloat, trackWidth: CGFloat) -> some View {
        let image = preview.image(at: time)
        let width: CGFloat = image == nil ? 56 : 168
        let height: CGFloat = image.map { width * CGFloat($0.height) / CGFloat(max($0.width, 1)) } ?? 20
        let label = Text(format(time))
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 7).padding(.vertical, 2)
            .modifier(PreviewBadge(classic: classic))
        // 有章节时，时间上面再标出这一点属于哪一章；气泡加宽，两端同样不越过轨道。
        let chapter = chapters.chapter(at: time)
        let outer: CGFloat = chapter == nil ? width : max(width, 200)
        VStack(spacing: 4) {
        if let chapter {
            Text(chapter.title)
                .font(.system(size: 11, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .modifier(PreviewBadge(classic: classic))
        }
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                    .overlay(alignment: .bottom) { label.padding(.bottom, 4) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            } else {
                label.frame(width: width, height: height)
            }
        }
        }
        .frame(width: outer)
        .offset(x: min(max(x - outer / 2, 0), max(trackWidth - outer, 0)), y: -height - 2 - (chapter == nil ? 0 : 23))
        .allowsHitTesting(false)
    }

    private func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let v = Int(seconds)
        return v >= 3600 ? String(format: "%d:%02d:%02d", v / 3600, v / 60 % 60, v % 60)
                         : String(format: "%d:%02d", v / 60, v % 60)
    }
}

// MARK: - 随样式换的表面

private struct SendFieldSurface: ViewModifier {
    let classic: Bool
    let focused: Bool
    let failed: Bool

    private var stroke: Color {
        failed ? Color.red.opacity(0.8) : focused ? Color.glassHighlight : classic ? .clear : Color.glassStroke
    }
    private var lineWidth: CGFloat { focused || failed ? 1.5 : 1 }

    func body(content: Content) -> some View {
        if classic {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            content.background(Color.white.opacity(focused ? 0.2 : 0.14))
                .clipShape(shape)
                .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
        } else {
            // 用**不可交互**的玻璃：可交互的会随鼠标 / 按压泛光，在文字输入框上就是"发棕、发亮"。
            // 聚焦时再垫深一层，打字更清楚。
            content.background(Capsule().fill(Color.glassUnderlay.opacity(focused ? 1 : 0)))
                .glassSurface(.control, in: .capsule)
                .overlay(Capsule().strokeBorder(stroke, lineWidth: lineWidth))
        }
    }
}

/// 拖动预览上的时间和章节名。
private struct PreviewBadge: ViewModifier {
    let classic: Bool

    func body(content: Content) -> some View {
        if classic {
            content.foregroundStyle(Color.white)
                .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            content.glassSurface(.badge, in: .capsule)
        }
    }
}

// MARK: - 章节

/// 进度条的分段轮廓：章节之间留 3pt 缝。没有章节时就是一整根胶囊。
private struct ChapterTrackShape: Shape {
    let starts: [Double]
    let height: CGFloat
    let highlighted: Int?

    func path(in rect: CGRect) -> Path {
        let edges = (starts.isEmpty ? [0] : [0] + starts.dropFirst()) + [1]
        var path = Path()
        for i in 0..<(edges.count - 1) {
            let left = rect.width * CGFloat(min(1, max(0, edges[i]))) + (i == 0 ? 0 : 1.5)
            let right = rect.width * CGFloat(min(1, max(0, edges[i + 1]))) - (i == edges.count - 2 ? 0 : 1.5)
            let h = height + (highlighted == i && edges.count > 2 ? 4 : 0)
            guard right > left else { continue }
            path.addRoundedRect(in: CGRect(x: left, y: rect.midY - h / 2, width: right - left, height: h),
                                cornerSize: CGSize(width: min(h / 2, (right - left) / 2), height: h / 2))
        }
        return path
    }
}

private struct ChapterChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration) }
    private struct Chip: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(Capsule().fill(Color.glassPrimary.opacity(configuration.isPressed ? 0.25 : hovering ? 0.16 : 0)))
                .onHover { hovering = $0 }
        }
    }
}

private struct ChapterList: View {
    let chapters: [VideoChapter]
    let current: VideoChapter
    let format: (Double) -> String
    let choose: (VideoChapter) -> Void
    @State private var hovered: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("章节").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.glassSecondary)
                .padding(.horizontal, 10).padding(.bottom, 4)
            // 章节只有十来条，固定高度的滚动列表即可。
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(chapters) { chapter in row(chapter) }
                }
            }
            .frame(height: min(CGFloat(chapters.count) * 34, 306))
        }
        .padding(8)
        .frame(width: 280)
        .glassPopover()
    }

    private func row(_ chapter: VideoChapter) -> some View {
        let selected = chapter == current
        return Button { choose(chapter) } label: {
            HStack(spacing: 10) {
                Text(chapter.title).lineLimit(1)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                Text(format(chapter.start)).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(selected ? Color.glassOnHighlight.opacity(0.85) : Color.glassSecondary)
            }
            .foregroundStyle(selected ? Color.glassOnHighlight : Color.glassPrimary)
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.glassHighlight : hovered == chapter.id ? Color.glassHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? chapter.id : (hovered == chapter.id ? nil : hovered) }
        .help(chapter.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .font(.system(size: 11)).foregroundStyle(Color.glassSecondary)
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
        .glassPopover()
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) { content() }.font(.system(size: 12))
        }
    }
}

/// 激活时监听本窗口的左键按下，落在自己范围外就回调。
/// 点在播放画面上的那一下只用来退出输入，不再传下去（否则会顺手暂停 / 播放）。
private struct ClickOutsideMonitor: NSViewRepresentable {
    let isActive: Bool
    let onClickOutside: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) {
        view.onClickOutside = onClickOutside
        view.setActive(isActive)
    }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.setActive(false) }

    final class MonitorView: NSView {
        var onClickOutside: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func setActive(_ active: Bool) {
            if active, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                    let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
                    return consumed ? nil : event
                }
            } else if !active, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window,
                  !bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
            let onPicture = window.contentView.map { isOnPicture(event.locationInWindow, in: $0) } ?? false
            onClickOutside()
            return onPicture
        }

        private func isOnPicture(_ location: NSPoint, in view: NSView) -> Bool {
            if let stage = view as? PlayerHoldGestureView, !stage.isHiddenOrHasHiddenAncestor {
                let point = stage.convert(location, from: nil)
                let fromTop = stage.isFlipped ? point.y : stage.bounds.height - point.y
                if stage.bounds.contains(point), fromTop < stage.bounds.height - PlayerControls.reservedHeight { return true }
            }
            return view.subviews.contains { isOnPicture(location, in: $0) }
        }
    }
}

/// 单行占位符：按现有宽度取第一个放得下的文案，都放不下就不显示。（`ViewThatFits` 要 macOS 13。）
private struct FittingPlaceholder: View {
    let options: [String]
    private static let fontSize: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            if let text = options.first(where: { Self.width($0) <= geo.size.width }) {
                Text(text)
                    .font(.system(size: Self.fontSize))
                    .lineLimit(1).fixedSize()
                    .frame(maxHeight: .infinity, alignment: .center)
            }
        }
    }

    private static func width(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width)
    }
}
