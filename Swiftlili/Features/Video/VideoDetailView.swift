import AppKit
import SwiftUI
import SwiftliliKit

/// 视频页。
///
/// - 播放器是页面里的一个普通视图（随页面宽度变化，高度按视频比例，见 `PlayerLayout`），
///   不再是悬浮在页面上方、靠几何偏好值对齐的一层。
/// - 评论 / 相关推荐 / 选集在窗口右侧栏（`InspectorRoot`），这里只有信息区：
///   标题、UP 主与互动、数据与简介。
/// - 互动结果用页面底部的短暂提示，不再弹"操作成功"的警告框。
struct VideoDetailView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model: VideoDetailViewModel
    @ObservedObject private var controller = PlaybackController.shared
    @State private var isShowingCoinPicker = false
    @State private var isPerformingInteraction = false
    @State private var toast: String?
    @State private var toastWork: DispatchWorkItem?
    @State private var tripleProgress: CGFloat = 0
    @State private var tripleDone = false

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
        _model = StateObject(wrappedValue: VideoDetailViewModel.make(bvid: bvid, cid: initialCID, seasonID: seasonID))
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = PlayerLayout(available: proxy.size, padding: sideInset, topInset: pagePadding, maxWidth: maxColumnWidth,
                                      aspect: controller.videoAspect ?? 16 / 9)
            // 内容不长，不显示滚动条。
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    player(layout)
                    info(columnWidth: layout.width).padding(.top, 18)
                        .environment(\.isCoveredByPlayer, controller.isVideoFullscreen)
                }
                .frame(width: layout.width, alignment: .leading)
                .padding(.vertical, pagePadding)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottom) { toastView }
        }
        .background(AppTheme.background)
        .onAppear {
            model.pageDidAppear()
            let center = VideoSidePaneCenter.shared
            model.adoptPlaylist(from: center.model?.playlist ?? center.lastPlaylist, cid: initialCID)
            center.model = model
        }
        .onReceive(model.$detail) { appState.titleOverride = model.bangumiTitle ?? $0?.title }
        .task(id: model.detail?.owner.mid) { await model.loadCreator(isLoggedIn: appState.user != nil, userID: appState.user?.id) }
        .onDisappear {
            appState.titleOverride = nil
            model.pageDidDisappear()
            if VideoSidePaneCenter.shared.model === model {
                VideoSidePaneCenter.shared.lastPlaylist = model.playlist
                if !model.isSuspended { VideoSidePaneCenter.shared.model = nil }
            }
        }
        .onChange(of: settings.rememberProgress) { model.vlcController.reportsProgress = $0 }
        .onChange(of: appState.user) { user in
            model.vlcController.hasVIPAccess = user?.isVIP == true
        }
        // 在设置里切换"简洁弹幕模式"时**立刻生效**，不必退出视频页重进。
        .onChange(of: settings.danmakuSimpleMode) { simple in
            model.appliedSimpleMode = simple
            model.vlcController.flowingDanmaku = !simple
        }
        .task {
            // 依赖注入：view model 不自己抓单例，队列的"播完要不要续"由页面把设置与换集动作告诉它。
            model.settings = settings
            // 自动连播不记导航历史（见 `openVideo` 的参数说明）。
            // 只捕获 appState：捕获整个页面会和 model 互相持有，看过的视频页都不会释放。
            model.onRequestPlay = { [appState] entry in
                // 续播（自动连播或用户点队列选集）：必须起播，不受自动播放开关影响。
                appState.openVideo(entry.bvid, cid: entry.cid, rememberHistory: false, continuesPlayback: true)
            }
            model.onRequestOpenVideo = { [appState] bvid in
                appState.openVideo(bvid, rememberHistory: false, continuesPlayback: true)
            }
            model.vlcController.hasVIPAccess = appState.user?.isVIP == true
            model.vlcController.reportsProgress = settings.rememberProgress
            // 从小窗接回来：弹幕开关、形式和倍速都保持离开时的样子。
            if !model.isResumed {
                model.vlcController.danmakuEnabled = settings.defaultDanmakuEnabled && !settings.lowPowerMode
                model.setRate(Float(settings.defaultSpeed))
            }
            // 全局的"简洁弹幕模式"决定弹幕形式；视频页控制栏里的切换是本次会话的临时覆盖。
            if model.appliedSimpleMode != settings.danmakuSimpleMode {
                model.appliedSimpleMode = settings.danmakuSimpleMode
                model.vlcController.flowingDanmaku = !settings.danmakuSimpleMode
            }
            await model.load(quality: settings.defaultQuality,
                             autoplay: initialContinuesPlayback || settings.autoplay,
                             resumeTime: settings.rememberProgress ? initialResumeSeconds.map(Double.init) : nil,
                             preferredCID: initialCID)
            if appState.user != nil { await model.loadInteractionState() }
        }
    }

    // MARK: - 播放器

    /// 播放区尺寸：占满页面内容宽度（与工具栏对齐），高度按视频比例。
    /// 画面从不裁切：高度到上限后，画面两侧留黑边。
    /// - 横屏（含 4:3）：整块画面要能在窗口里一次看全，上限是视口高度减去上边距。
    /// - 竖屏：不超过视口的 74%，让下面的信息露出来。
    private struct PlayerLayout {
        let width: CGFloat
        let height: CGFloat
        init(available: CGSize, padding: CGFloat, topInset: CGFloat, maxWidth: CGFloat, aspect: CGFloat) {
            let columnWidth = max(min(available.width - padding * 2, maxWidth), 320)
            let limit = aspect >= 1 ? available.height - topInset - 8 : available.height * 0.74
            height = min(columnWidth / aspect, max(limit, 200)).rounded()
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
                ZStack {
                    PlayerCoverBackdrop(url: controller.loadingCover)
                    PlayerLoadingOverlay(message: "正在加载视频…")
                }
                    .clipShape(RoundedRectangle(cornerRadius: PlaybackController.playerCornerRadius, style: .continuous))
            }
        }
        // 充电专属、地区没有版权：播放区没有画面可放，直接在这里说明，同时盖住用不了的控制条。
        .overlay {
            if let notice = model.detail?.chargeNotice ?? (model.isRegionLocked ? model.errorMessage : nil) {
                VStack(spacing: 14) {
                    Image(systemName: model.isRegionLocked ? "globe" : "bolt.fill").font(.system(size: 28)).accessibilityHidden(true)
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
                VStack(alignment: .leading, spacing: 8) {
                    VideoStats(detail: detail)
                    if let description = VideoDescription(detail.desc) { description.id(detail.bvid) }
                }
                if let creator = model.creator {
                    CreatorVideosSection(model: creator, name: detail.owner.name, currentBVID: detail.bvid, width: columnWidth, isLoading: model.isLoadingCreator, onMessage: show)
                        .padding(.top, 8)
                }
            } else if model.isLoading {
                VideoInfoSkeleton(columnWidth: columnWidth)
            }
            if let error = model.errorMessage, model.detail?.chargeNotice == nil, !model.isRegionLocked {
                banner(error, retry: { Task { await model.load() } })
            }
            if let error = model.vlcController.errorMessage {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.red)
            }
        }
    }

    private func header(_ detail: VideoDetailPayload) -> some View {
        Text(model.bangumiTitle ?? detail.title)
            .font(.system(size: 20, weight: .semibold))
            .lineSpacing(3)
            .lineLimit(3)
            .textSelection(.enabled)
    }

    // MARK: UP 主与互动

    /// 互动按钮和名字都是常见长度时，排得下一行的宽度。骨架屏还不知道内容，用它判断。
    static let singleRowWidth: CGFloat = 600

    /// UP 主和互动按钮能不能排在一行，按实际文字宽度算：名字、数字长短不一，固定一个宽度要么浪费地方要么挤。
    private func fitsSingleRow(_ detail: VideoDetailPayload, columnWidth: CGFloat) -> Bool {
        func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]).width)
        }
        let labels = [likeLabel, coinLabel, favoriteLabel]
        let actions = labels.reduce(0) { $0 + width($1, 13, .medium) + VideoActionItem.iconSize + 5 + VideoActionItem.inset * 2 }
            + VideoActionItem.height + 8 * 3
        // 头像 + 间距、关注按钮 + 间距、左右两组之间的空隙。
        let fixed: CGFloat = 50 + 14 + 68 + 32 + actions
        // 名字很长时允许截断，不为它换行。
        let name = min(width(detail.owner.name, 14, .semibold) + 14, 130)
        return columnWidth >= fixed + max(name, width("100.0万 粉丝 · 100 个视频", 12, .regular))
    }

    /// 宽度够：UP 主在左、互动在右，同一行。不够：分两行，关注按钮靠右，互动胶囊等宽铺满。
    @ViewBuilder private func ownerAndActions(_ detail: VideoDetailPayload, columnWidth: CGFloat) -> some View {
        if fitsSingleRow(detail, columnWidth: columnWidth) {
            HStack(spacing: 12) {
                ownerRow(detail, fillsWidth: false)
                Spacer(minLength: 8)
                actionBar(detail).fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ownerRow(detail, fillsWidth: true)
                actionBar(detail).environment(\.videoActionsFillWidth, true)
            }
        }
    }

    private var likeLabel: String { model.likeCount > 0 ? Formatters.count(model.likeCount) : "点赞" }
    private var coinLabel: String { model.coinCount > 0 ? Formatters.count(model.coinCount) : "投币" }
    private var favoriteLabel: String { model.favoriteCount > 0 ? Formatters.count(model.favoriteCount) : "收藏" }

    private func ownerRow(_ detail: VideoDetailPayload, fillsWidth: Bool) -> some View {
        HStack(spacing: 14) {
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
                        if let creator = model.creator { CreatorSummary(model: creator, isLoading: model.isLoadingCreator) }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pageHelp("打开 \(detail.owner.name) 的主页")
            .accessibilityLabel("UP 主 \(detail.owner.name)，打开主页")
            if fillsWidth { Spacer(minLength: 0) }
            // 番剧分集：这个位置给「追番 / 追剧」（和网页端一样，不是关注上传账号）。
            if let seasonID = model.seasonID {
                if let type = model.seasonType {
                    BangumiFollowButton(seasonID: seasonID, seasonType: type) { show($0) }
                }
            } else if let creator = model.creator, creator.mid == detail.owner.mid, appState.user?.id != creator.mid {
                CreatorFollowButton(model: creator, isLoggedIn: appState.user != nil) { follow(creator) }
            }
        }
    }

    private func follow(_ creator: UserViewModel) {
        guard requireUser() != nil else { return }
        Task {
            await creator.toggleFollow()
            if let message = creator.relationMessage { show(message) }
        }
    }

    private func actionBar(_ detail: VideoDetailPayload) -> some View {
        HStack(spacing: 8) {
            LikeTripleButton(
                isLiked: model.isLiked,
                countText: likeLabel,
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
                label: coinLabel,
                active: model.userCoinCount > 0, progress: tripleProgress, progressDone: tripleDone)) {
                guard requireUser() != nil else { return }
                isShowingCoinPicker = true
            }
            .popover(isPresented: $isShowingCoinPicker, arrowEdge: .bottom) { coinPicker }
            actionButton("收藏", VideoActionItem(
                asset: model.isFavorited ? "IconActionFavoriteFill" : "IconActionFavorite",
                label: favoriteLabel,
                active: model.isFavorited, progress: tripleProgress, progressDone: tripleDone)) {
                guard requireUser() != nil else { return }
                FavoriteSheets.pick(bvid: detail.bvid, aid: detail.aid) { was, now in
                    model.favoritesChanged(was: was, now: now)
                    show(now ? (was ? "已更新收藏夹" : "已添加到收藏") : "已取消收藏")
                }
            }
            CopyLinkButton { copyLink(detail.bvid) }
        }
    }

    private func triple() {
        perform { user in try await model.tripleAction(user: user).summary }
    }

    private func actionButton(_ help: String, _ item: VideoActionItem, action: @escaping () -> Void) -> some View {
        Button(action: action) { item }
            .buttonStyle(.plain)
            .disabled(isPerformingInteraction)
            .pageHelp(help)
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
                    .font(.system(size: 12)).foregroundStyle(Color.glassSecondary)
            }
            HStack(spacing: 10) { coinChoice(1); coinChoice(2) }
        }
        .padding(16)
        .frame(width: 240)
        .glassPopover()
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
        .buttonStyle(.pillTile)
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

    private func copyLink(_ bvid: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        let copied = board.setString("https://www.bilibili.com/video/\(bvid)", forType: .string)
        show(copied ? "视频链接已复制" : "无法写入剪贴板")
        return copied
    }

    // MARK: 提示

    private func banner(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 13))
            Spacer()
            Button("重试", action: retry).buttonStyle(.pill)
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
                .glassSurface(.panel, in: .capsule)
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
    let isLoading: Bool

    var body: some View {
        let parts = [model.stat.map { "\(Formatters.count($0.follower)) 粉丝" },
                     model.videoTotal > 0 ? "\(model.videoTotal) 个视频" : nil].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        } else if isLoading {
            SkeletonBar(width: 130, height: 10).frame(height: 15).skeletonShimmer()
        }
    }
}

/// UP 主旁边的「关注 / 已关注」。登录后要等关注状态查回来才显示，免得先闪一下「关注」。
private struct CreatorFollowButton: View {
    @ObservedObject var model: UserViewModel
    let isLoggedIn: Bool
    let action: () -> Void

    var body: some View {
        if !isLoggedIn || model.relation != nil {
            let isFollowing = isLoggedIn && model.relation?.isFollowing == true
            Button(isFollowing ? "已关注" : "关注", action: action)
                .buttonStyle(PillButtonStyle(kind: isFollowing ? .normal : .prominent, fixedHeight: VideoActionItem.height, fill: .glassFillQuiet))
                .fixedSize()
                .disabled(model.isUpdatingRelation)
                .pageHelp(isFollowing ? "取消关注" : "关注")
        }
    }
}

/// 播放量、弹幕数、发布时间：图标 + 数字，鼠标停留显示完整数字和日期。
private struct VideoStats: View {
    let detail: VideoDetailPayload

    var body: some View {
        HStack(spacing: 16) {
            item("IconMetaViews", Formatters.count(detail.stat.view), "\(detail.stat.view.formatted()) 次观看")
            item("IconMetaDanmaku", Formatters.count(detail.stat.danmaku), "\(detail.stat.danmaku.formatted()) 条弹幕")
            if let pubdate = detail.pubdate {
                item("IconMetaTime", Formatters.relativeDate(pubdate),
                     Date(timeIntervalSince1970: TimeInterval(pubdate)).formatted(date: .long, time: .shortened) + " 发布")
            }
        }
    }

    private func item(_ icon: String, _ text: String, _ help: String) -> some View {
        HStack(spacing: 5) {
            Image(icon).renderingMode(.template).resizable().scaledToFit().frame(width: 16, height: 16).foregroundStyle(.secondary)
            Text(text).font(.system(size: 13, weight: .medium).monospacedDigit())
        }
        .contentShape(Rectangle())
        .pageHelp(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }
}
