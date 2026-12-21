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
    @State private var tripleProgress: CGFloat = 0
    @State private var tripleDone = false
    /// 当前视频 UP 主的投稿与粉丝数。
    @State private var creator: UserViewModel?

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
            let center = VideoSidePaneCenter.shared
            model.adoptPlaylist(from: center.model?.playlist ?? center.lastPlaylist, cid: initialCID)
            center.model = model
        }
        .onReceive(model.$detail) { appState.titleOverride = model.bangumiTitle ?? $0?.title }
        .task(id: model.detail?.owner.mid) { await loadCreator() }
        .onDisappear {
            appState.titleOverride = nil
            model.isPageVisible = false
            model.stop()
            if VideoSidePaneCenter.shared.model === model {
                VideoSidePaneCenter.shared.lastPlaylist = model.playlist
                VideoSidePaneCenter.shared.model = nil
            }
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
            model.onRequestOpenVideo = { bvid in
                appState.openVideo(bvid, rememberHistory: false, continuesPlayback: true)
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

    private func loadCreator() async {
        guard let owner = model.detail?.owner else { return }
        let user = UserViewModel(mid: owner.mid)
        user.knownName = owner.name
        creator = user
        await user.loadFollowerCount()
        await user.loadVideos(reset: true)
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
        // 充电专属：播放区没有画面可放，直接在这里说明，同时盖住用不了的控制条。
        .overlay {
            if let notice = model.detail?.chargeNotice {
                VStack(spacing: 14) {
                    Image(systemName: "bolt.fill").font(.system(size: 28)).accessibilityHidden(true)
                    Text(notice).font(.system(size: 14)).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                .foregroundStyle(.white)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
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
                ownerAndActions(detail, columnWidth: columnWidth)
                if !detail.desc.isEmpty { descriptionBlock(detail.desc) }
                if let creator {
                    CreatorVideosSection(model: creator, name: detail.owner.name, currentBVID: detail.bvid, width: columnWidth)
                        .padding(.top, 8)
                }
            }
            if let error = model.errorMessage, model.detail?.chargeNotice == nil {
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
            Text(model.bangumiTitle ?? detail.title)
                .font(.system(size: 20, weight: .semibold))
                .lineSpacing(3)
                .lineLimit(3)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text("\(Formatters.count(detail.stat.view)) 次观看")
                Text("·")
                Text("\(Formatters.count(detail.stat.danmaku)) 条弹幕")
                if let pubdate = detail.pubdate {
                    Text("·")
                    Text("\(Formatters.relativeDate(pubdate))发布")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: UP 主与互动

    /// 宽度够：UP 主在左、互动在右，同一行；不够就分两行。
    @ViewBuilder private func ownerAndActions(_ detail: VideoDetailPayload, columnWidth: CGFloat) -> some View {
        if columnWidth >= 540 {
            HStack(spacing: 12) {
                ownerRow(detail)
                Spacer(minLength: 8)
                actionBar(detail)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ownerRow(detail)
                actionBar(detail)
            }
        }
    }

    private func ownerRow(_ detail: VideoDetailPayload) -> some View {
        Button { appState.openUser(detail.owner.mid) } label: {
            HStack(spacing: 10) {
                CachedAsyncImage.avatar(url: secureURL(detail.owner.face), pointSize: 40)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(detail.owner.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    if let model = creator { CreatorSummary(model: model) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开 \(detail.owner.name) 的主页")
        .accessibilityLabel("UP 主 \(detail.owner.name)，打开主页")
    }

    private func actionBar(_ detail: VideoDetailPayload) -> some View {
        HStack(spacing: 4) {
            LikeTripleButton(
                isLiked: model.isLiked,
                countText: model.likeCount > 0 ? Formatters.count(model.likeCount) : "点赞",
                isDisabled: isPerformingInteraction,
                progress: $tripleProgress,
                done: $tripleDone,
                onTap: {
                    perform { _ in
                        let liked = try await model.toggleLike()
                        return liked ? "已点赞" : "已取消点赞"
                    }
                },
                onTriple: { triple() }
            )
            actionButton("投币", VideoActionItem(
                asset: model.userCoinCount > 0 ? "IconActionCoinFill" : "IconActionCoin",
                label: model.coinCount > 0 ? Formatters.count(model.coinCount) : "投币",
                active: model.userCoinCount > 0, ring: tripleProgress, ringDone: tripleDone)) {
                guard requireUser() != nil else { return }
                isShowingCoinPicker = true
            }
            .popover(isPresented: $isShowingCoinPicker, arrowEdge: .bottom) { coinPicker }
            actionButton("收藏", VideoActionItem(
                asset: model.isFavorited ? "IconActionFavoriteFill" : "IconActionFavorite",
                label: model.favoriteCount > 0 ? Formatters.count(model.favoriteCount) : "收藏",
                active: model.isFavorited, ring: tripleProgress, ringDone: tripleDone)) {
                perform { user in
                    let favorited = try await model.toggleFavorite(user: user)
                    return favorited ? "已添加到收藏" : "已取消收藏"
                }
            }
            actionButton("复制链接", VideoActionItem(
                asset: "IconActionShare",
                label: detail.stat.share > 0 ? Formatters.count(detail.stat.share) : "转发", active: false)) {
                copyLink(detail.bvid)
            }
            actionButton("一键三连", VideoActionItem(
                asset: nil, symbol: "sparkles", label: "三连",
                active: model.isLiked && model.userCoinCount > 0 && model.isFavorited)) { triple() }
        }
        .fixedSize()
    }

    private func triple() {
        perform { user in try await model.tripleAction(user: user).summary }
    }

    private func actionButton(_ help: String, _ item: VideoActionItem, action: @escaping () -> Void) -> some View {
        Button(action: action) { item }
            .buttonStyle(.plain)
            .disabled(isPerformingInteraction)
            .help(help)
            .accessibilityLabel("\(help)，\(item.label)")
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


/// UP 主名字下面的「粉丝数 · 投稿数」，拿不到的项不显示。
private struct CreatorSummary: View {
    @ObservedObject var model: UserViewModel

    var body: some View {
        let parts = [model.stat.map { "\(Formatters.count($0.follower)) 粉丝" },
                     model.videoTotal > 0 ? "\(model.videoTotal) 个视频" : nil].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}
