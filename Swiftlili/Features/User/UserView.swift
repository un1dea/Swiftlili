import SwiftUI
import SwiftliliKit

/// UP 主主页。
///
/// 这一页只做三件事：知道 TA 是谁、能关注、浏览 TA 的投稿和动态。
/// - 资料块在最上面（头像、名字、等级 / 认证、签名、粉丝与关注、充电标识、关注按钮）。
/// - 标签、排序、搜索全部用系统控件（分段控件、菜单、搜索框样式的输入框），不再手绘。
/// - 「投稿视频」：资料块 + 控件是网格的页头，下面是和首页同一套的视频网格。
/// - 「动态」：和「动态」页同一条 680pt 阅读列。
struct UserView: View {
    @StateObject private var model: UserViewModel
    @State private var commentTarget: DynamicItem?
    @State private var repostTarget: DynamicItem?
    @ObservedObject private var reposts = DynamicReposts.shared
    /// 搜索框的输入值。与模型里的 `videoKeyword` 分开：输入过程中不该每敲一个字就打接口。
    @State private var videoKeywordInput = ""
    @EnvironmentObject private var appState: AppState

    private let columnWidth: CGFloat = 680
    private let mid: Int64

    init(mid: Int64) { self.mid = mid
        _model = StateObject(wrappedValue: UserViewModel.model(for: mid)) }

    var body: some View {
        // 资料块 + 标签条是页面**固定的头部**，只有这一份，切换标签时不重建；
        // 下面只换内容区域（视频网格 / 动态列表）。
        // （早先每个标签的列表里各带一份头，切换时整个滚动视图销毁重建，头部先以 0 高度出现再撑开，页面整体跳动。）
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)
            Group {
                switch model.tab {
                case .videos: videosPage
                case .dynamics: dynamicsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.background)
        .task { if !model.hasLoaded { await model.load() } }
        .onReceive(model.$profile) { appState.titleOverride = $0?.name }
        .onDisappear { appState.titleOverride = nil }
        .task(id: model.tab) {
            if model.tab == .dynamics { await model.loadDynamicsIfNeeded() }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SwiftliliDebugTab"))) { note in
            if let raw = note.object as? String, let tab = UserViewModel.Tab(rawValue: raw) { model.tab = tab }
        }
        #endif
        .sheet(item: $commentTarget) { item in DynamicCommentsSheet(item: item) }
        .sheet(item: $repostTarget) { item in DynamicRepostSheet(item: item) }
        .alert("提示", isPresented: Binding(
            get: { model.dynamicActionMessage != nil },
            set: { if !$0 { model.dynamicActionMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.dynamicActionMessage = nil }
        } message: { Text(model.dynamicActionMessage ?? "") }
        .alert("提示", isPresented: Binding(
            get: { model.relationMessage != nil },
            set: { if !$0 { model.relationMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.relationMessage = nil }
        } message: { Text(model.relationMessage ?? "") }
    }

    // MARK: - 固定头部

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            profileBlock
            HStack(spacing: 12) {
                tabPicker
                Spacer(minLength: 12)
                if model.tab == .videos { videoControls }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 投稿视频的搜索和排序（只在「投稿视频」标签下出现，放在标签条同一行右侧）。
    private var videoControls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在 TA 的投稿中搜索", text: $videoKeywordInput)
                    .textFieldStyle(.plain)
                    .onSubmit { Task { await model.searchVideos(keyword: videoKeywordInput) } }
                if !videoKeywordInput.isEmpty {
                    Button {
                        videoKeywordInput = ""
                        Task { await model.searchVideos(keyword: "") }
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 220, height: 28)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Picker("排序", selection: Binding(
                get: { model.videoOrder },
                set: { order in Task { await model.changeVideoOrder(order) } }
            )) {
                ForEach(UserVideoOrder.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    // MARK: - 内容：投稿视频

    private var videosPage: some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                onNearEnd: { Task { if let last = model.videos.last { await model.loadMoreVideosIfNeeded(current: last) } } },
                restoreKey: "user-\(mid)-videos",
                isLoadingMore: !model.videos.isEmpty && (model.isLoadingVideos || model.hasMoreVideos)
            )
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoadingVideos,
                errorMessage: model.videosError,
                emptySymbol: "play.rectangle",
                emptyText: model.videoKeyword.isEmpty ? "TA 还没有投稿" : "TA 的投稿里没有匹配「\(model.videoKeyword)」的内容",
                retry: { Task { await model.loadVideos(reset: true) } }
            )
        }
    }

    // MARK: - 内容：动态

    private var dynamicsPage: some View {
        ZStack {
            TimelineList(
                items: model.dynamics,
                columnWidth: columnWidth,
                signature: { [model, reposts] item in
                    var h = Hasher()
                    h.combine(model.isLiked(item)); h.combine(model.likeCount(item))
                    h.combine(model.workingDynamicIDs.contains(item.id)); h.combine(reposts.count(item))
                    return h.finalize()
                },
                content: { [model, reposts] item in
                    AnyView(DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingDynamicIDs.contains(item.id),
                        onLike: { Task { await model.toggleDynamicLike(item) } },
                        onComment: { commentTarget = item },
                        // 未登录时直接引导登录，不让人填完附言才失败。
                        onForward: { if appState.user == nil { appState.isShowingLogin = true } else { repostTarget = item } },
                        forwardCount: reposts.count(item)
                    ))
                },
                onNearEnd: { Task { if let last = model.dynamics.last { await model.loadMoreDynamicsIfNeeded(current: last) } } },
                restoreKey: "user-\(mid)-dynamics",
                isLoadingMore: !model.dynamics.isEmpty && (model.isLoadingDynamics || model.hasMoreDynamics)
            )
            GridStatus(
                isEmpty: model.dynamics.isEmpty,
                isLoading: model.isLoadingDynamics,
                errorMessage: model.dynamicsError,
                emptySymbol: "bolt.horizontal",
                emptyText: "TA 还没有发过动态",
                skeleton: .timeline,
                retry: { Task { await model.loadDynamics(reset: true) } }
            )
        }
    }

    // MARK: - 资料块（两个标签共用）

    private var tabPicker: some View {
        FullWidthSegmented(
            options: UserViewModel.Tab.allCases.map { ($0.title, $0) },
            selection: $model.tab)
            .frame(width: 180, height: 28)
    }

    @ViewBuilder private var profileBlock: some View {
        if let profile = model.profile {
            HStack(alignment: .center, spacing: 16) {
                avatar(profile)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(profile.name).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                        if profile.level > 0 { tag("LV\(profile.level)", tinted: true) }
                        if let role = profile.officialRoleTitle { tag(role, tinted: false) }
                    }
                    Text(profile.sign.isEmpty ? "这个人很神秘，什么都没有写" : profile.sign)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 16) {
                        if let stat = model.stat {
                            statItem(Formatters.count(stat.follower), "粉丝")
                            statItem(Formatters.count(stat.following), "关注")
                        }
                        // 充电：只在确实开通时显示。实测未开通时 `total=0` 且 `user_card={}`，
                        // 而两个信号在个别账号上会互相矛盾，所以不显示"未开通"这种结论。
                        if let upower = model.upower, upower.isChargingEnabled {
                            Label(chargingText(upower), systemImage: "bolt.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .help(upower.isHighTier ? "已开通高档充电" : "已开通充电")
                        }
                    }
                }
                Spacer(minLength: 12)
                followButton
            }
        } else if model.isLoading {
            ProfileHeaderSkeleton()
        } else if let error = model.errorMessage {
            Text(error).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// 头像；正在直播时加一圈强调色环和底部的"直播中"胶囊，点击进直播间。
    @ViewBuilder private func avatar(_ profile: UserProfile) -> some View {
        let image = CachedAsyncImage.avatar(url: secureURL(profile.face), pointSize: 60)
            .frame(width: 60, height: 60)
            .clipShape(Circle())
        if let room = profile.liveRoomID {
            Button { appState.openLiveRoom(room) } label: {
                image
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 2.5).padding(-4))
                    .overlay(alignment: .bottom) {
                        HStack(spacing: 3) {
                            Image(systemName: "chart.bar.fill").font(.system(size: 8, weight: .bold))
                            Text("直播中").font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 17)
                        .background(Color.accentColor, in: Capsule())
                        .offset(y: 8)
                    }
                    .padding(6)
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("正在直播，点击进入直播间")
        } else {
            image.overlay(Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1))
        }
    }

    private func tag(_ text: String, tinted: Bool) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tinted ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background((tinted ? Color.accentColor : Color.primary).opacity(0.10), in: Capsule())
    }

    /// 数字加粗、说明淡一档：「447.6万 粉丝」。
    private func statItem(_ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// 关注 / 取关。**不给自己显示**（点了也会被服务端拒：`22001 不能关注自己`）。
    /// 未关注是主操作（强调色实心）；已关注是次要状态（描边按钮）。
    @ViewBuilder private var followButton: some View {
        if appState.user?.id != model.mid {
            let isFollowing = model.relation?.isFollowing ?? false
            Group {
                if isFollowing {
                    Button { Task { await model.toggleFollow() } } label: {
                        Label("已关注", systemImage: "checkmark").frame(width: 76)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button { Task { await model.toggleFollow() } } label: {
                        Label("关注", systemImage: "plus").frame(width: 76)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .disabled(model.isUpdatingRelation)
            .help(isFollowing ? "取消关注" : "关注")
        }
    }

    /// 充电人数文案：优先用服务端给的展示串（如 `1万+`），它比裸数字更符合 B 站口径。
    private func chargingText(_ upower: UserUpowerPayload) -> String {
        let desc = upower.upowerRank?.totalDesc ?? ""
        let count = desc.isEmpty ? Formatters.count(upower.upowerRank?.total ?? 0) : desc
        return upower.isHighTier ? "\(count) 人充电 · 高档" : "\(count) 人充电"
    }

    private func secureURL(_ value: String) -> URL? {
        URL(string: value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://"))
    }
}
