import AppKit
import SwiftUI

private struct VideoInteractionFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct VideoDetailView: View {
    private static let topAnchor = "video-detail-top"

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model: VideoDetailViewModel
    @State private var isDescriptionExpanded = false
    /// 播放队列面板是否展开。默认收起：剧集列表只在合集/分P 视频上出现，
    /// 而且 61 集全摊开会把页面顶得很难看。
    @State private var isPlaylistExpanded = false
    @State private var isShowingCoinPicker = false
    @State private var isPerformingInteraction = false
    @State private var interactionFeedback: VideoInteractionFeedback?
    private let playerWidth: CGFloat
    private let commentsWidth: CGFloat
    /// 进入页面时指定要播的分P。多分P 稿件从队列点进来时带上它。
    private let initialCID: Int64?
    /// 这次进入页面是否属于"续播"（自动连播 / 点队列另一集）。
    /// 续播要无视"打开自动播放"开关直接起播，见 `AppState.openVideo`。
    private let initialContinuesPlayback: Bool

    init(bvid: String, initialCID: Int64? = nil, initialContinuesPlayback: Bool = false,
         playerWidth: CGFloat, commentsWidth: CGFloat) {
        self.playerWidth = playerWidth
        self.commentsWidth = commentsWidth
        self.initialCID = initialCID
        self.initialContinuesPlayback = initialContinuesPlayback
        _model = StateObject(wrappedValue: VideoDetailViewModel(bvid: bvid))
    }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if #available(macOS 13.0, *) {
                    ScrollViewReader { scrollProxy in
                        page(scrollProxy: scrollProxy)
                    }
                } else {
                    // SwiftUI 3's ScrollViewReader re-anchors a ScrollView whose
                    // content grows asynchronously. The only thing on this page that
                    // wants the proxy is the retry button's scroll-to-top, which is
                    // not worth that risk on Monterey.
                    page(scrollProxy: nil)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 侧栏固定在右侧时，视口右边预留"间距 + 卡片 + 卡片右边距"（`RootView` 按同样的数算播放区宽度）。
            .padding(.trailing, appState.isCommentsCollapsed
                     ? 0
                     : Metrics.pagePadding + commentsWidth + Metrics.sidePaneTrailingMargin)
        }
        .onAppear {
            model.isPageVisible = true
            // 右侧卡片由 `RootView` 在播放器上方画（见 `VideoSidePaneCenter`），这里只告诉它用哪个 view model。
            VideoSidePaneCenter.shared.model = model
        }
        .onDisappear {
            model.isPageVisible = false
            model.stop()
            if VideoSidePaneCenter.shared.model === model { VideoSidePaneCenter.shared.model = nil }
        }
        .onChange(of: appState.user) { user in
            model.vlcController.hasVIPAccess = user?.isVIP == true
        }
        // 在设置里切换"简洁弹幕模式"时**立刻生效**，不必退出视频页重进。
        .onChange(of: settings.danmakuSimpleMode) { simple in
            model.vlcController.flowingDanmaku = !simple
        }
        .alert(item: $interactionFeedback) { feedback in
            Alert(
                title: Text(feedback.title),
                message: Text(feedback.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    @ViewBuilder
    private func page(scrollProxy: ScrollViewProxy?) -> some View {
            // 不显示滚动条：播放区旁边那根滚动条在浮动播放器和卡片之间很难看。
            ScrollView(showsIndicators: false) {
                        // The column is centred with spacers and sized to an
                        // explicit width, not with `.frame(maxWidth:)`.
                        //
                        // Every `.frame(maxWidth:…)` carries an `alignment`, and
                        // its vertical component applies whenever the frame ends
                        // up taller than its child. On SwiftUI 3 inside a
                        // ScrollView that happens once the detail sections are
                        // inserted, and the child gets pushed down by a
                        // content-dependent amount - which is exactly the bug:
                        // the reserved black box slid down while nothing in the
                        // scroll view itself moved. A fixed width cannot do that.
                        HStack(alignment: .top, spacing: 0) {
                            // 侧栏展开：播放区贴左（留一份 pagePadding），右缘由 `RootView` 算好的宽度保证；
                            // 侧栏收起：居中。
                            if appState.isCommentsCollapsed {
                                Spacer(minLength: 0)
                            } else {
                                Color.clear.frame(width: Metrics.pagePadding)
                            }
                            VStack(alignment: .leading, spacing: 0) {

                            RoundedRectangle(cornerRadius: MPVPlaybackController.playerCornerRadius, style: .continuous)
                                .fill(Color.black)
                                // Do not ask SwiftUI 3 to infer this aspect ratio
                                // inside a ScrollView. Its proposed height can
                                // change after asynchronous detail sections are
                                // inserted, leaving an extra black document-flow
                                // area below an otherwise correctly sized player.
                                .frame(width: playerWidth, height: playerWidth * 9 / 16)
                                .overlay {
                            // Overlay content does not participate in the base
                            // view's size proposal. This matters on SwiftUI 3:
                            // putting ProgressView beside Color in a ZStack can
                            // leave the stack with its loading-time height after
                            // the async detail request finishes.
                            if model.isLoading {
                                PlayerLoadingOverlay(message: "正在加载视频…")
                                    .clipShape(RoundedRectangle(cornerRadius: MPVPlaybackController.playerCornerRadius, style: .continuous))
                            }
                                }
                                .reportsPlayerBounds()
                                // 键盘"按住方向键"也在加速：徽标与鼠标长按同款，
                                // 否则用户按住方向键时看不出倍速已经改了。
                                .overlay(alignment: .top) {
                                    PlayerSpeedBoostBadge(keyMonitor: PlayerKeyMonitor.shared)
                                }
                    if let playlist = model.playlist, playlist.isPresentable {
                        playlistPanel(playlist)
                    }
                    if let detail = model.detail {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(detail.title)
                                .font(.system(size: 24, weight: .semibold, design: .default))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                // 选中高亮跟随 tint。App 全局 tint 是哔哩哔哩粉，
                                // 于是"选中"看着跟没选中差不多；这里显式换回系统强调色。
                                // 与项目既有的 `insertionPointColor = .controlAccentColor`
                                // / `trackFillColor = .controlAccentColor` 同一个思路。
                                .tint(systemSelectionTint)

                            HStack(spacing: 7) {
                                Text("\(Formatters.count(detail.stat.view)) 次观看")
                                metadataSeparator
                                Text("\(Formatters.count(detail.stat.danmaku)) 条弹幕")
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.secondaryText)
                        }
                        .padding(.top, 20)

                        Button { appState.openUser(detail.owner.mid) } label: {
                            HStack(spacing: 13) {
                                CachedAsyncImage.avatar(url: secureURL(detail.owner.face), pointSize: 44)
                                    .frame(width: 44, height: 44)
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(detail.owner.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text("视频作者")
                                        .font(.system(size: 12))
                                        .foregroundStyle(AppTheme.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                .pointerCursor()
                        .padding(.top, 18)

                        HStack(spacing: 10) {
                            engagementButton(
                                model.isLiked ? "IconActionLikeFill" : "IconActionLike",
                                Formatters.count(model.likeCount),
                                "点赞",
                                isActive: model.isLiked
                            ) {
                                performAuthenticatedInteraction { _ in
                                    let isLiked = try await model.toggleLike()
                                    return isLiked ? "已点赞" : "已取消点赞"
                                }
                            }
                            engagementButton(
                                model.userCoinCount > 0 ? "IconActionCoinFill" : "IconActionCoin",
                                Formatters.count(model.coinCount),
                                "投币",
                                isActive: model.userCoinCount > 0
                            ) {
                                guard requireAuthenticatedUser() != nil else { return }
                                isShowingCoinPicker = true
                            }
                            .popover(isPresented: $isShowingCoinPicker, arrowEdge: .bottom) {
                                coinPicker
                            }
                            engagementButton(
                                model.isFavorited ? "IconActionFavoriteFill" : "IconActionFavorite",
                                Formatters.count(model.favoriteCount),
                                "收藏",
                                isActive: model.isFavorited
                            ) {
                                performAuthenticatedInteraction { user in
                                    let isFavorited = try await model.toggleFavorite(user: user)
                                    return isFavorited ? "已添加到收藏" : "已取消收藏"
                                }
                            }
                            engagementButton(
                                "IconActionShare",
                                Formatters.count(detail.stat.share),
                                "分享"
                            ) {
                                copyVideoLink(detail.bvid)
                            }

                            Spacer(minLength: 12)

                            tripleActionButton
                        }
                        .padding(.top, 18)

                        if !detail.desc.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("简介")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text(detail.desc)
                                    .font(.system(size: 14))
                                    .foregroundStyle(AppTheme.secondaryText)
                                    .lineSpacing(5)
                                    .lineLimit(isDescriptionExpanded ? nil : 4)
                                    .textSelection(.enabled)
                                    .tint(systemSelectionTint)
                                if detail.desc.count > 120 {
                                    Button(isDescriptionExpanded ? "收起" : "展开") {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            isDescriptionExpanded.toggle()
                                        }
                                    }
                                    .buttonStyle(.plain)
                .pointerCursor()
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.top, 18)
                        }
                    }
                    if let error = model.errorMessage {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.red)
                            Text(error).font(.system(size: 13)).foregroundStyle(.red)
                            Spacer()
                            Button("重试") {
                                Task {
                                    scrollProxy?.scrollTo(Self.topAnchor, anchor: .top)
                                    await model.load()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    }
                    if let error = model.vlcController.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                    }
                            }
                            .frame(width: playerWidth)
                            .background(alignment: .top) {
                                // Debug-only, and absent entirely otherwise: the
                                // probe observes scroll notifications, which is
                                // not something to pay for on every wheel tick.
                                // "outer" sits above the vertical padding and
                                // "column" below it, so together they say whether
                                // anything inserts space between them.
                                if PlayerGeometryDebug.isEnabled {
                                    DetailScrollGeometry(label: "column").frame(height: 0)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Metrics.pagePadding)
                        .id(Self.topAnchor)
                        .background(alignment: .top) {
                            if PlayerGeometryDebug.isEnabled {
                                DetailScrollGeometry(label: "outer").frame(height: 0)
                            }
                        }
            }
            .reportsPlayerViewportBounds()
            .task {
                // 依赖注入：view model 不自己抓单例，队列的"播完要不要续"
                // 由页面把设置与换集动作告诉它。
                model.settings = settings
                // 自动连播不记导航历史（见 `openVideo` 的参数说明）。
                model.onRequestPlay = { entry in
                    // 续播（自动连播或用户点队列选集）：必须起播，不受自动播放开关影响。
                    appState.openVideo(entry.bvid, cid: entry.cid,
                                       rememberHistory: false, continuesPlayback: true)
                }
                model.vlcController.hasVIPAccess = appState.user?.isVIP == true
                model.vlcController.danmakuEnabled = settings.defaultDanmakuEnabled && !settings.lowPowerMode
                // 全局的"简洁弹幕模式"决定弹幕形式；视频页控制栏里的切换是本次会话的临时覆盖。
                model.vlcController.flowingDanmaku = !settings.danmakuSimpleMode
                model.setRate(Float(settings.defaultSpeed))
                // 续播时强制起播；否则按用户的"自动播放"设置。
                await model.load(quality: settings.defaultQuality,
                                 autoplay: initialContinuesPlayback || settings.autoplay,
                                 rememberProgress: settings.rememberProgress,
                                 preferredCID: initialCID)
                if appState.user != nil { await model.loadInteractionState() }
            }
    }

    private var metadataSeparator: some View {
        Circle()
            .fill(AppTheme.secondaryText.opacity(0.55))
            .frame(width: 3, height: 3)
    }

    // MARK: - 播放队列面板（分P / 合集）

    /// 剧集列表。
    ///
    /// 单选一个稿件的分P 或 UP 主的合集，两者**不会同时**出现（构造队列时
    /// 分P 优先）。默认折叠，但当前这一集的位置始终显示在标题里 ——
    /// 用户一眼能看出"这是第几集、还剩几集"，不需要先展开。
    private func playlistPanel(_ playlist: PlaybackPlaylist) -> some View {
        let currentIndex = currentPlaylistIndex(playlist)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isPlaylistExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 13, weight: .medium))
                    Text(playlist.panelTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text("第 \(currentIndex) / \(playlist.count) 集")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Image(systemName: isPlaylistExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            if isPlaylistExpanded {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(playlist.entries) { entry in
                            playlistRow(
                                entry,
                                isCurrent: entry.bvid == model.bvid
                                    && entry.cid == model.currentPartCID
                            )
                        }
                    }
                }
                // 61 集全摊开会把页面顶得很难看，所以面板自身滚动，
                // 高度只给够看几集。
                .frame(maxHeight: 280)
            }
        }
        .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 16)
    }

    /// 当前集在队列里的序号（从 1 开始）。
    ///
    /// **不能只按 bvid 找**：分P 队列里所有项 bvid 相同，只比 bvid 永远返回第 1 项。
    private func currentPlaylistIndex(_ playlist: PlaybackPlaylist) -> Int {
        guard let cid = model.currentPartCID,
              let index = playlist.position(ofBVID: model.bvid, cid: cid) else { return 1 }
        return index + 1
    }

    private func playlistRow(_ entry: PlaylistEntry, isCurrent: Bool) -> some View {
        Button {
            guard !isCurrent else { return }
            // 用户主动点某一集：算一次明确的跳转，记进导航历史（与自动连播不同）。
            appState.openVideo(entry.bvid, cid: entry.cid)
        } label: {
            HStack(spacing: 10) {
                Text("\(entry.index)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isCurrent ? Color.accentColor : AppTheme.secondaryText)
                    .frame(width: 26, alignment: .trailing)
                Text(entry.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : AppTheme.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if entry.duration > 0 {
                    Text(Formatters.duration(entry.duration))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(isCurrent ? Color.accentColor.opacity(0.10) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }



    /// 可选中文本的选中高亮色。
    ///
    /// SwiftUI 的选中高亮跟随 tint，而 App 全局 tint 是哔哩哔哩粉 ——
    /// 在深色文字上几乎看不出来，用户会以为"没选中"。
    /// 这里只给可选中的文本换回系统强调色，自定义 UI 的粉色照旧。
    /// 与项目既有的 `insertionPointColor = .controlAccentColor`
    /// / `trackFillColor = .controlAccentColor` 是同一个思路。
    private var systemSelectionTint: Color { Color(nsColor: .controlAccentColor) }

    // MARK: - 互动区

    /// SVG 图标（模板图，颜色跟随 `foregroundStyle`）。源文件在 `Design/Icons/`。
    private func svgIcon(_ name: String, size: CGFloat) -> some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }

    /// 互动区统一规格：一排等高（38pt）的胶囊，图标 18pt + 数字。
    /// 普通状态是中性底，已点亮是品牌粉描边 + 淡粉底；一键三连是这一排里唯一的实心粉色。
    private let engagementHeight: CGFloat = 38

    private func engagementButton(
        _ icon: String,
        _ value: String,
        _ label: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                svgIcon(icon, size: 18)
                Text(value)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(isActive ? Color.accentColor : AppTheme.primaryText)
            .padding(.horizontal, 16)
            .frame(height: engagementHeight)
            .background(
                isActive ? Color.accentColor.opacity(0.10) : AppTheme.hover,
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(
                    isActive ? Color.accentColor.opacity(0.45) : AppTheme.separator.opacity(0.6),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(label)
        .disabled(isPerformingInteraction)
        .opacity(isPerformingInteraction ? 0.65 : 1)
    }

    /// 一键三连：点赞 + 投币 + 收藏。
    ///
    /// 做成显式按钮而不是"长按点赞"：点赞按钮本身是单击语义，叠加长按会让单击/长按互相抢事件。
    /// 样式与上面几颗保持同高同形，只是换成实心品牌粉；图标用三个被它触发的动作的线框图，
    /// 同一套 SVG，不额外加底圈。
    private var tripleActionButton: some View {
        Button {
            performAuthenticatedInteraction { user in
                let result = try await model.tripleAction(user: user)
                return result.summary
            }
        } label: {
            HStack(spacing: 9) {
                HStack(spacing: 3) {
                    svgIcon("IconActionLike", size: 15)
                    svgIcon("IconActionCoin", size: 15)
                    svgIcon("IconActionFavorite", size: 15)
                }
                Text("一键三连")
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: engagementHeight)
            .background(Color.biliPink, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .disabled(isPerformingInteraction)
        .opacity(isPerformingInteraction ? 0.55 : 1)
        .help("点赞 + 投币 + 收藏")
        .fixedSize()
    }

    private var coinPicker: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("投币支持一下")
                    .font(.system(size: 15, weight: .semibold))
                Text(model.userCoinCount > 0
                     ? "已为这个视频投过 \(model.userCoinCount) 个币"
                     : "请选择投币数量")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.secondaryText)
            }

            HStack(spacing: 10) {
                coinChoiceButton(count: 1)
                coinChoiceButton(count: 2)
            }
        }
        .padding(16)
        .frame(width: 240)
    }

    private func coinChoiceButton(count: Int) -> some View {
        Button {
            isShowingCoinPicker = false
            performAuthenticatedInteraction { _ in
                try await model.addCoins(count)
                return "已投 \(count) 个币"
            }
        } label: {
            VStack(spacing: 5) {
                svgIcon("IconActionCoinFill", size: 24)
                Text("\(count) 个币")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
                .pointerCursor()
        .disabled(model.userCoinCount + count > 2)
        .opacity(model.userCoinCount + count > 2 ? 0.4 : 1)
    }

    private func performAuthenticatedInteraction(
        action: @escaping (AuthenticatedUser) async throws -> String
    ) {
        guard !isPerformingInteraction, let user = requireAuthenticatedUser() else { return }
        isPerformingInteraction = true
        Task {
            defer { isPerformingInteraction = false }
            do {
                let message = try await action(user)
                interactionFeedback = VideoInteractionFeedback(title: "操作成功", message: message)
            } catch {
                interactionFeedback = VideoInteractionFeedback(
                    title: "操作失败",
                    message: error.localizedDescription
                )
            }
        }
    }

    @discardableResult
    private func requireAuthenticatedUser() -> AuthenticatedUser? {
        guard let user = appState.user else {
            interactionFeedback = VideoInteractionFeedback(
                title: "需要登录",
                message: "请先登录后再执行此操作"
            )
            return nil
        }
        return user
    }

    private func copyVideoLink(_ bvid: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString("https://www.bilibili.com/video/\(bvid)", forType: .string)
        interactionFeedback = VideoInteractionFeedback(
            title: copied ? "已复制" : "复制失败",
            message: copied ? "视频链接已复制到剪贴板" : "无法写入系统剪贴板"
        )
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}


/// 相关推荐里的一张竖卡片：封面（右下角时长）在上，标题 / UP 主 / 播放与发布时间在下。
struct RelatedVideoCard: View {
    let video: Video
    @EnvironmentObject private var appState: AppState
    @State private var hovered = false

    var body: some View {
        Button { appState.openVideo(video.bvid) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnail(
                        url: video.thumbnailURL,
                        cornerRadius: 8,
                        maximumPixelSize: 480,
                        zoom: hovered ? 1.06 : 1
                    )
                    .overlay {
                        ThumbnailHoverOverlay(isVisible: hovered, playSize: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    Text(video.duration)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 4))
                        .padding(5)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(hovered ? Color.biliPink : AppTheme.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(video.creator)
                        .lineLimit(1)
                    Text("\(video.views) · \(video.published)")
                        .lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText)
                .padding(.horizontal, 2)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.hover.opacity(hovered ? 1 : 0))
                    .shadow(
                        color: .black.opacity(hovered ? 0.10 : 0),
                        radius: hovered ? 10 : 0,
                        y: hovered ? 4 : 0
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scrollAwarePointerCursor { inside in
            guard inside != hovered else { return }
            withAnimation(.easeOut(duration: 0.2)) { hovered = inside }
        }
        .onAppear { ScrollActivity.shared.startMonitoringIfNeeded() }
    }
}
