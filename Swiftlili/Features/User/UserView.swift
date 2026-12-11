import SwiftUI

struct UserView: View {
    @StateObject private var model: UserViewModel
    @State private var commentTarget: DynamicItem?
    /// 搜索框的输入值。与模型里的 `videoKeyword` 分开：输入过程中不该每敲一个字就打接口。
    @State private var videoKeywordInput = ""
    @EnvironmentObject private var appState: AppState
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]
    init(mid: Int64) { _model = StateObject(wrappedValue: UserViewModel(mid: mid)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let profile = model.profile {
                    header(profile)
                } else if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                }

                // 标签页：用户明确说「动态和投稿视频」是主要的，其余次要。
                if model.profile != nil {
                    tabBar
                }

                switch model.tab {
                case .videos: videosSection
                case .dynamics: dynamicsSection
                }

                if let error = model.errorMessage {
                    Text(error).font(.system(size: 13)).foregroundStyle(.red)
                }
            }
            .padding(Metrics.pagePadding)
        }
        .background(AppTheme.background)
        .task { await model.load() }
        .task(id: model.tab) {
            if model.tab == .dynamics { await model.loadDynamicsIfNeeded() }
        }
        .sheet(item: $commentTarget) { item in
            DynamicCommentsSheet(item: item)
        }
        .alert("提示", isPresented: Binding(
            get: { model.dynamicActionMessage != nil },
            set: { if !$0 { model.dynamicActionMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.dynamicActionMessage = nil }
        } message: {
            Text(model.dynamicActionMessage ?? "")
        }
        .alert("提示", isPresented: Binding(
            get: { model.relationMessage != nil },
            set: { if !$0 { model.relationMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.relationMessage = nil }
        } message: {
            Text(model.relationMessage ?? "")
        }
    }

    // MARK: - 头部

    @ViewBuilder
    private func header(_ profile: UserProfile) -> some View {
        HStack(alignment: .center, spacing: 20) {
            CachedAsyncImage(url: secureURL(profile.face))
                .frame(width: 84, height: 84)
                .clipShape(Circle())
                .overlay(Circle().stroke(AppTheme.separator.opacity(0.9), lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(profile.name)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    if profile.level > 0 {
                        Text("LV\(profile.level)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Color.biliPink, in: Capsule())
                    }
                    if let role = profile.officialRoleTitle {
                        Text(role)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.biliPink)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 18)
                            .background(Color.biliPink.opacity(0.12), in: Capsule())
                    }
                }

                Text(profile.sign.isEmpty ? "这个人很神秘，什么都没有写" : profile.sign)
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineSpacing(3)
                    .lineLimit(2)

                HStack(spacing: 18) {
                    if let stat = model.stat {
                        statItem(Formatters.count(stat.follower), "粉丝")
                        statItem(Formatters.count(stat.following), "关注")
                    }
                    // 充电：只在确实开通时显示。实测未开通时 `total=0` 且 `user_card={}`，
                    // 而两个信号在个别账号上会互相矛盾，所以不显示"未开通"这种结论。
                    if let upower = model.upower, upower.isChargingEnabled {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.fill").font(.system(size: 10))
                            Text(chargingText(upower)).font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Color.biliPink)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Color.biliPink.opacity(0.10), in: Capsule())
                        .help(upower.isHighTier ? "已开通高档充电" : "已开通充电")
                    }
                }
            }

            Spacer(minLength: 0)

            followButton
        }
        .padding(.bottom, 4)
    }

    /// 数字加粗、说明文字淡一档：「447.6万 粉丝」。
    private func statItem(_ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.primaryText)
                .monospacedDigit()
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.secondaryText)
        }
    }

    /// 标签条：下划线式，与视频页右侧栏的标签同一个样式；整条宽度，下面一条分隔线。
    private var tabBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 28) {
                ForEach(UserViewModel.Tab.allCases) { tab in
                    let isSelected = model.tab == tab
                    Button {
                        model.tab = tab
                    } label: {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Text(tab.title)
                                .font(.system(size: 15, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(isSelected ? Color.biliPink : Color.clear)
                                .frame(height: 3)
                        }
                        .frame(height: 42)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }
            Divider()
        }
    }

    /// 关注 / 取关。**不给自己显示**（点了也会被服务端拒：`22001 不能关注自己`）。
    @ViewBuilder
    private var followButton: some View {
        if appState.user?.id != model.mid {
            let isFollowing = model.relation?.isFollowing ?? false
            Button {
                Task { await model.toggleFollow() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isFollowing ? "checkmark" : "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text(isFollowing ? "已关注" : "关注")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(isFollowing ? AppTheme.secondaryText : .white)
                .frame(width: 96, height: 36)
                .background(
                    isFollowing ? AppTheme.hover : Color.biliPink,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        isFollowing ? AppTheme.separator.opacity(0.8) : Color.clear,
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .disabled(model.isUpdatingRelation)
            .help(isFollowing ? "取消关注" : "关注")
        }
    }

    // MARK: - 投稿视频

    @ViewBuilder
    private var videosSection: some View {
        HStack(spacing: 14) {
            // 在**这个 UP 主的投稿内**搜索（服务端过滤，走 arc/search 的 keyword 参数）
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                TextField("在 TA 的投稿中搜索", text: $videoKeywordInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { Task { await model.searchVideos(keyword: videoKeywordInput) } }
                if !videoKeywordInput.isEmpty {
                    Button {
                        videoKeywordInput = ""
                        Task { await model.searchVideos(keyword: "") }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(AppTheme.hover, in: Capsule())
            .overlay(Capsule().stroke(AppTheme.separator.opacity(0.6), lineWidth: 1))
            .frame(maxWidth: 300)

            Spacer(minLength: 0)

            // 排序：与评论区的排序切换同一个样式（胶囊分段，选中为品牌粉）。
            HStack(spacing: 4) {
                ForEach(UserVideoOrder.allCases) { order in
                    let isSelected = model.videoOrder == order
                    Button {
                        guard !isSelected else { return }
                        Task { await model.changeVideoOrder(order) }
                    } label: {
                        Text(order.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.white : AppTheme.secondaryText)
                            .padding(.horizontal, 13)
                            .frame(height: 28)
                            .background(isSelected ? Color.biliPink : Color.clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .padding(3)
            .background(AppTheme.hover, in: Capsule())
        }

        if model.videos.isEmpty, model.isLoadingVideos {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
        } else if model.videos.isEmpty, !model.videoKeyword.isEmpty {
            Text("TA 的投稿里没有匹配「\(model.videoKeyword)」的内容")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                ForEach(model.videos) { video in
                    VideoCard(video: video)
                        .onAppear {
                            guard video.id == model.videos.last?.id else { return }
                            Task { await model.loadMoreVideosIfNeeded(current: video) }
                        }
                }
            }
        }
        if model.isLoadingVideos, !model.videos.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
        if let error = model.videosError {
            Button {
                Task { await model.loadVideos(reset: true) }
            } label: {
                Label("\(error)，点击重试", systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .pointerCursor()
        }
    }

    // MARK: - TA 的动态

    @ViewBuilder
    private var dynamicsSection: some View {
        if model.isLoadingDynamics, model.dynamics.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if model.dynamics.isEmpty {
            Text(model.dynamicsError ?? "TA 还没有发过动态")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.dynamics.enumerated()), id: \.element.id) { index, item in
                    DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingDynamicIDs.contains(item.id),
                        onLike: { Task { await model.toggleDynamicLike(item) } },
                        onComment: { commentTarget = item },
                        onRepost: { model.dynamicActionMessage = "转发功能仍在核实接口，暂未接入" }
                    )
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onAppear {
                        guard item.id == model.dynamics.last?.id else { return }
                        Task { await model.loadMoreDynamicsIfNeeded(current: item) }
                    }
                    if index < model.dynamics.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            if model.isLoadingDynamics { ProgressView().frame(maxWidth: .infinity).padding() }
        }
    }

    /// 充电人数文案：优先用服务端给的展示串（如 `1万+`），它比裸数字更符合 B 站口径。
    private func chargingText(_ upower: UserUpowerPayload) -> String {
        let desc = upower.upowerRank?.totalDesc ?? ""
        let count = desc.isEmpty ? Formatters.count(upower.upowerRank?.total ?? 0) : desc
        return upower.isHighTier ? "\(count) 人充电 · 高档" : "\(count) 人充电"
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
