import AppKit
import SwiftUI
import SwiftliliKit

/// 视频页。
///
/// - 播放器是页面里的一个普通视图（16:9，随页面宽度变化，高度不超过视口的 74%，让下面的信息露出来），
///   不再是悬浮在页面上方、靠几何偏好值对齐的一层。
/// - 评论 / 相关推荐 / 选集在窗口右侧栏（`InspectorRoot`），这里只有信息区：
///   标题、数据、UP 主、互动、简介。
/// - 互动结果用页面底部的短暂提示，不再弹"操作成功"的警告框。
struct VideoDetailView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model: VideoDetailViewModel
    @ObservedObject private var controller = PlaybackController.shared
    @State private var isDescriptionExpanded = false
    @State private var isShowingCoinPicker = false
    @State private var isPerformingInteraction = false
    @State private var toast: String?
    @State private var toastWork: DispatchWorkItem?

    /// 进入页面时指定要播的分P。多分P 稿件从队列点进来时带上它。
    private let initialCID: Int64?
    /// 这次进入页面是否属于"续播"（自动连播 / 点队列另一集）。续播要无视"自动播放"开关直接起播。
    private let initialContinuesPlayback: Bool
    /// 从历史记录进入时接口给的上次位置（秒）。
    private let initialResumeSeconds: Int?

    private let pagePadding: CGFloat = 24
    /// 左右边距：与右侧栏内容的边距一致。
    private let sideInset: CGFloat = 16
    private let maxColumnWidth: CGFloat = 1280

    init(bvid: String, initialCID: Int64? = nil, initialContinuesPlayback: Bool = false, initialResumeSeconds: Int? = nil, seasonID: Int64? = nil) {
        self.initialResumeSeconds = initialResumeSeconds
        self.initialCID = initialCID
        self.initialContinuesPlayback = initialContinuesPlayback
        _model = StateObject(wrappedValue: VideoDetailViewModel(bvid: bvid, seasonID: seasonID))
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = PlayerLayout(available: proxy.size, padding: sideInset, maxWidth: maxColumnWidth)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    player(layout)
                    info(columnWidth: layout.width).padding(.top, 18)
                }
                .frame(width: layout.width, alignment: .leading)
                .padding(.vertical, pagePadding)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottom) { toastView }
        }
        .background(AppTheme.background)
        .onAppear {
            model.isPageVisible = true
            VideoSidePaneCenter.shared.model = model
        }
        .onReceive(model.$detail) { appState.titleOverride = $0?.title }
        .onDisappear {
            appState.titleOverride = nil
            model.isPageVisible = false
            model.stop()
            if VideoSidePaneCenter.shared.model === model { VideoSidePaneCenter.shared.model = nil }
        }
        .onChange(of: settings.rememberProgress) { model.vlcController.reportsProgress = $0 }
        .onChange(of: appState.user) { user in
            model.vlcController.hasVIPAccess = user?.isVIP == true
        }
        // 在设置里切换"简洁弹幕模式"时**立刻生效**，不必退出视频页重进。
        .onChange(of: settings.danmakuSimpleMode) { simple in
            model.vlcController.flowingDanmaku = !simple
        }
        .task {
            // 依赖注入：view model 不自己抓单例，队列的"播完要不要续"由页面把设置与换集动作告诉它。
            model.settings = settings
            // 自动连播不记导航历史（见 `openVideo` 的参数说明）。
            model.onRequestPlay = { entry in
                // 续播（自动连播或用户点队列选集）：必须起播，不受自动播放开关影响。
                appState.openVideo(entry.bvid, cid: entry.cid, rememberHistory: false, continuesPlayback: true)
            }
            model.vlcController.hasVIPAccess = appState.user?.isVIP == true
            model.vlcController.reportsProgress = settings.rememberProgress
            model.vlcController.danmakuEnabled = settings.defaultDanmakuEnabled && !settings.lowPowerMode
            // 全局的"简洁弹幕模式"决定弹幕形式；视频页控制栏里的切换是本次会话的临时覆盖。
            model.vlcController.flowingDanmaku = !settings.danmakuSimpleMode
            model.setRate(Float(settings.defaultSpeed))
            await model.load(quality: settings.defaultQuality,
                             autoplay: initialContinuesPlayback || settings.autoplay,
                             resumeTime: settings.rememberProgress ? initialResumeSeconds.map(Double.init) : nil,
                             preferredCID: initialCID)
            if appState.user != nil { await model.loadInteractionState() }
        }
    }

    // MARK: - 播放器

    /// 播放区尺寸：占满页面内容宽度（与工具栏对齐），高度不超过视口的 74%。
    private struct PlayerLayout {
        let width: CGFloat
        let height: CGFloat
        init(available: CGSize, padding: CGFloat, maxWidth: CGFloat) {
            let columnWidth = max(min(available.width - padding * 2, maxWidth), 320)
            let maxHeight = max(available.height * 0.74, 200)
            height = min(columnWidth * 9 / 16, maxHeight)
            // 宽度始终占满内容列，与工具栏对齐；窗口矮时只限制高度（画面在黑底里等比居中）。
            width = columnWidth
        }
    }

    @ViewBuilder private func player(_ layout: PlayerLayout) -> some View {
        Group {
            if controller.isVideoFullscreen {
                // 全屏时播放器在 `DetailRoot` 的全屏层里；这里留一块黑底占位，页面布局不跳。
                Color.black
            } else {
                PlayerStage(controller: controller, isMini: false).equatable()
            }
        }
        .frame(width: layout.width, height: layout.height)
        .clipShape(RoundedRectangle(cornerRadius: PlaybackController.playerCornerRadius, style: .continuous))
        .overlay {
            if model.isLoading {
                PlayerLoadingOverlay(message: "正在加载视频…")
                    .clipShape(RoundedRectangle(cornerRadius: PlaybackController.playerCornerRadius, style: .continuous))
            }
        }
        // 键盘"按住方向键"也在加速：徽标与鼠标长按同款。
        .overlay(alignment: .top) { PlayerSpeedBoostBadge(keyMonitor: PlayerKeyMonitor.shared) }
    }

    // MARK: - 信息区

    @ViewBuilder private func info(columnWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let detail = model.detail {
                header(detail)
                ownerRow(detail)
                actionBar(detail, columnWidth: columnWidth)
                if !detail.desc.isEmpty { descriptionBlock(detail.desc) }
            }
            if let error = model.errorMessage {
                banner(error, retry: { Task { await model.load() } })
            }
            if let error = model.vlcController.errorMessage {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.red)
            }
        }
    }

    private func header(_ detail: VideoDetailPayload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail.title)
                .font(.system(size: 20, weight: .semibold))
                .lineSpacing(3)
                .lineLimit(3)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text("\(Formatters.count(detail.stat.view)) 次观看")
                Text("·")
                Text("\(Formatters.count(detail.stat.danmaku)) 条弹幕")
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
    }

    private func ownerRow(_ detail: VideoDetailPayload) -> some View {
        Button { appState.openUser(detail.owner.mid) } label: {
            HStack(spacing: 10) {
                CachedAsyncImage.avatar(url: secureURL(detail.owner.face), pointSize: 36)
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                Text(detail.owner.name).font(.system(size: 14, weight: .semibold))
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开 \(detail.owner.name) 的主页")
        .accessibilityLabel("UP 主 \(detail.owner.name)，打开主页")
    }

    // MARK: 互动

    /// 互动栏。宽度够就排成一行（右端是一键三连）；不够就让一键三连换到下一行，数字永远不被截断。
    @ViewBuilder private func actionBar(_ detail: VideoDetailPayload, columnWidth: CGFloat) -> some View {
        // 四个互动按钮 + 一键三连一行大约要 520pt（`ViewThatFits` 要 macOS 13，这里按已知的列宽判断）。
        if columnWidth >= 560 {
            HStack(spacing: 8) {
                primaryActions(detail)
                Spacer(minLength: 12)
                tripleButton
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { primaryActions(detail) }
                tripleButton
            }
        }
    }

    @ViewBuilder private func primaryActions(_ detail: VideoDetailPayload) -> some View {
        actionButton(model.isLiked ? "IconActionLikeFill" : "IconActionLike",
                     Formatters.count(model.likeCount), "点赞", active: model.isLiked) {
            perform { _ in
                let liked = try await model.toggleLike()
                return liked ? "已点赞" : "已取消点赞"
            }
        }
        actionButton(model.userCoinCount > 0 ? "IconActionCoinFill" : "IconActionCoin",
                     Formatters.count(model.coinCount), "投币", active: model.userCoinCount > 0) {
            guard requireUser() != nil else { return }
            isShowingCoinPicker = true
        }
        .popover(isPresented: $isShowingCoinPicker, arrowEdge: .bottom) { coinPicker }
        actionButton(model.isFavorited ? "IconActionFavoriteFill" : "IconActionFavorite",
                     Formatters.count(model.favoriteCount), "收藏", active: model.isFavorited) {
            perform { user in
                let favorited = try await model.toggleFavorite(user: user)
                return favorited ? "已添加到收藏" : "已取消收藏"
            }
        }
        actionButton("IconActionShare", Formatters.count(detail.stat.share), "复制链接", active: false) {
            copyLink(detail.bvid)
        }
    }

    private var tripleButton: some View {
        Button {
            perform { user in try await model.tripleAction(user: user).summary }
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    svgIcon("IconActionLike", Self.actionIconSize)
                    svgIcon("IconActionCoin", Self.actionIconSize)
                    svgIcon("IconActionFavorite", Self.actionIconSize)
                }
                Text("一键三连").font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.actionHeight)
            .fixedSize()
        }
        .buttonStyle(ActionPillStyle(prominent: true))
        .disabled(isPerformingInteraction)
        .help("点赞 + 投币 + 收藏")
    }

    /// 互动图标统一的视觉尺寸（各 SVG 自带留白不同，统一放进同一个方框里按比例缩放）。
    private static let actionIconSize: CGFloat = 18
    private static let actionHeight: CGFloat = 36

    private func actionButton(_ icon: String, _ value: String, _ label: String, active: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                svgIcon(icon, Self.actionIconSize)
                Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.actionHeight)
            .fixedSize()
            .foregroundStyle(active ? Color.accentColor : Color.primary)
        }
        .buttonStyle(ActionPillStyle(prominent: false, active: active))
        .disabled(isPerformingInteraction)
        .help(label)
        .accessibilityLabel("\(label)，\(value)")
    }

    private func svgIcon(_ name: String, _ size: CGFloat) -> some View {
        Image(name).renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size)
    }

    private var coinPicker: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("投币支持一下").font(.system(size: 15, weight: .semibold))
                Text(model.userCoinCount > 0 ? "已为这个视频投过 \(model.userCoinCount) 个币" : "请选择投币数量")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) { coinChoice(1); coinChoice(2) }
        }
        .padding(16)
        .frame(width: 240)
    }

    private func coinChoice(_ count: Int) -> some View {
        let disabled = model.userCoinCount + count > 2
        return Button {
            isShowingCoinPicker = false
            perform { _ in
                try await model.addCoins(count)
                return "已投 \(count) 个币"
            }
        } label: {
            VStack(spacing: 5) {
                svgIcon("IconActionCoinFill", 24)
                Text("\(count) 个币").font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 58)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(disabled)
    }

    private func perform(_ action: @escaping (AuthenticatedUser) async throws -> String) {
        guard !isPerformingInteraction, let user = requireUser() else { return }
        isPerformingInteraction = true
        Task {
            defer { isPerformingInteraction = false }
            do { show(try await action(user)) } catch { show("操作失败：\(error.localizedDescription)") }
        }
    }

    @discardableResult private func requireUser() -> AuthenticatedUser? {
        guard let user = appState.user else {
            show("请先登录后再操作")
            appState.isShowingLogin = true
            return nil
        }
        return user
    }

    private func copyLink(_ bvid: String) {
        let board = NSPasteboard.general
        board.clearContents()
        show(board.setString("https://www.bilibili.com/video/\(bvid)", forType: .string) ? "视频链接已复制" : "无法写入剪贴板")
    }

    // MARK: 简介 / 提示

    private func descriptionBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(4)
                .lineLimit(isDescriptionExpanded ? nil : 3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.count > 100 {
                Button(isDescriptionExpanded ? "收起" : "展开") { isDescriptionExpanded.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func banner(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 13))
            Spacer()
            Button("重试", action: retry).buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: 提示条

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .padding(.bottom, 24)
                .transition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private func show(_ text: String) {
        toastWork?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { toast = text }
        let work = DispatchWorkItem { withAnimation(.easeOut(duration: 0.25)) { toast = nil } }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    private func secureURL(_ value: String) -> URL? {
        URL(string: value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://"))
    }
}


/// 互动栏的胶囊按钮：统一高度，普通态淡灰底，激活态淡强调色底，主按钮为实心强调色。
private struct ActionPillStyle: ButtonStyle {
    var prominent: Bool
    var active: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = prominent
            ? Color.accentColor
            : (active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
        configuration.label
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(Capsule().fill(fill))
            .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.12 : 0)))
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(Capsule())
    }
}
