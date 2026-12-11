import SwiftUI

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
    /// 搜索框的输入值。与模型里的 `videoKeyword` 分开：输入过程中不该每敲一个字就打接口。
    @State private var videoKeywordInput = ""
    @EnvironmentObject private var appState: AppState

    private let columnWidth: CGFloat = 680

    init(mid: Int64) { _model = StateObject(wrappedValue: UserViewModel(mid: mid)) }

    var body: some View {
        Group {
            switch model.tab {
            case .videos: videosPage
            case .dynamics: dynamicsPage
            }
        }
        .background(AppTheme.background)
        .task { await model.load() }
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

    // MARK: - 投稿视频

    private var videosPage: some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                header: AnyView(VStack(alignment: .leading, spacing: 14) { profileBlock; videoControls }
                    .padding(.horizontal, VideoGridMetrics.horizontalInset)
                    .padding(.top, 8).padding(.bottom, 4)),
                onNearEnd: { Task { await model.loadMoreVideosIfNeeded(current: model.videos.last ?? emptyVideo) } }
            )
            .ignoresSafeArea(.container, edges: .top)
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoadingVideos,
                errorMessage: model.videosError,
                emptySymbol: "play.rectangle",
                emptyText: model.videoKeyword.isEmpty ? "TA 还没有投稿" : "TA 的投稿里没有匹配「\(model.videoKeyword)」的内容",
                retry: { Task { await model.loadVideos(reset: true) } }
            )
            // 资料块占据顶部，状态信息放在它下面，不盖住资料。
            .padding(.top, 190)
        }
    }

    /// `loadMoreVideosIfNeeded(current:)` 要一个当前卡片；网格只在滚到底时回调，这里取最后一张即可。
    private var emptyVideo: Video {
        Video(id: "", title: "", creator: "", views: "", published: "", duration: "", thumbnailURL: nil, ownerID: nil)
    }

    private var videoControls: some View {
        HStack(spacing: 12) {
            tabPicker
            Spacer(minLength: 12)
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

    // MARK: - 动态

    private var dynamicsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                profileBlock
                HStack { tabPicker; Spacer() }
                dynamicsList
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: columnWidth)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var dynamicsList: some View {
        if model.isLoadingDynamics, model.dynamics.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if model.dynamics.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "bolt.horizontal").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text(model.dynamicsError == nil ? "TA 还没有发过动态" : "加载失败").font(.headline)
                if let error = model.dynamicsError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("重试") { Task { await model.loadDynamics(reset: true) } }.buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 50)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                Divider()
                ForEach(Array(model.dynamics.enumerated()), id: \.element.id) { index, item in
                    DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingDynamicIDs.contains(item.id),
                        onLike: { Task { await model.toggleDynamicLike(item) } },
                        onComment: { commentTarget = item }
                    )
                    .padding(.vertical, 18)
                    .onAppear {
                        guard item.id == model.dynamics.last?.id else { return }
                        Task { await model.loadMoreDynamicsIfNeeded(current: item) }
                    }
                    if index < model.dynamics.count - 1 { Divider() }
                }
                if model.isLoadingDynamics {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 20)
                }
            }
        }
    }

    // MARK: - 资料块（两个标签共用）

    private var tabPicker: some View {
        Picker("内容", selection: $model.tab) {
            ForEach(UserViewModel.Tab.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 180)
    }

    @ViewBuilder private var profileBlock: some View {
        if let profile = model.profile {
            HStack(alignment: .center, spacing: 16) {
                CachedAsyncImage.avatar(url: secureURL(profile.face), pointSize: 72)
                    .frame(width: 72, height: 72)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1))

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
            ProgressView().frame(maxWidth: .infinity, minHeight: 72)
        } else if let error = model.errorMessage {
            Text(error).font(.callout).foregroundStyle(.secondary)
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
