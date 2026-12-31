import SwiftUI
import AppKit
import SwiftliliKit

/// 「关注」：左侧是关注的 UP 主列表（`FollowingUserList`，原生表格，支持上下键），右侧是内容；原来的「动态」页并入这里。
/// - 列表最前面是「全部动态」（所有关注的人的动态流）。
/// - 选中某位 UP 主：右侧页头有「投稿 / 动态」分段（HIG `segmented-controls.md`：在相关的子视图间切换），默认「投稿」。
struct FollowingsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var model: FollowingsViewModel

    init(mid: Int64) { model = FollowingsViewModel.model(for: mid) }

    private var filtered: [FollowingUser] {
        let keyword = model.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return model.users }
        return model.users.filter {
            $0.uname.localizedCaseInsensitiveContains(keyword) || $0.sign.localizedCaseInsensitiveContains(keyword)
        }
    }
    private var isSearching: Bool {
        !model.filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if model.users.isEmpty {
                emptyOrLoading.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    userColumn.frame(width: 232)
                    // 分隔线通到窗口顶：停在工具栏下沿的话，两栏滚动后中间那 1pt 会露出一条白线。
                    Divider().ignoresSafeArea(.container, edges: .top)
                    Group {
                        if model.showsAll {
                            DynamicView().id("all")
                        } else if let user = model.selectedUser {
                            FollowingVideos(model: model.videos(for: user), user: user).id(user.mid)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(AppTheme.background)
        .task { await model.appear() }
        .task(id: isSearching) {
            if isSearching { await model.loadRemainingForSearch() }
        }
        .onChange(of: appState.refreshTick) { _ in
            Task {
                await model.reload()
                if isSearching { await model.loadRemainingForSearch() }
                if let user = model.selectedUser {
                    let videos = model.videos(for: user)
                    if videos.tab == .dynamics { await videos.loadDynamics(reset: true) } else { await videos.loadVideos(reset: true) }
                }
            }
        }
    }

    // MARK: 左栏

    private var userColumn: some View {
        VStack(spacing: 0) {
            PinnedHeaderPage(topPadding: 8, bottomPadding: 8) {
                filterField.padding(.horizontal, 10)
            } content: { headerHeight, _, onScrolled in
                FollowingUserList(
                    users: filtered,
                    showsAll: !isSearching,
                    selected: model.selected,
                    onSelect: { model.select($0) },
                    onOpen: { appState.openUser($0) },
                    onReachEnd: { user in Task { await model.loadMoreIfNeeded(current: user) } },
                    pinnedHeader: headerHeight,
                    onScrolled: onScrolled
                )
            }
            if let error = model.errorMessage {
                Button { Task {
                    await model.loadMoreIfNeeded()
                    if isSearching { await model.loadRemainingForSearch() }
                } } label: {
                    Label("\(error)，点击重试", systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12).padding(.vertical, 8)
            } else if model.isLoading, !isSearching {
                FollowingRowSkeleton().skeletonShimmer()
            }
            if isSearching {
                if model.isLoading || (model.hasMore && model.errorMessage == nil) {
                    Text("正在搜索全部关注…").font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 12)
                } else if model.searchIncomplete {
                    Text("关注列表未完整加载，搜索结果可能不完整").font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 12)
                } else if filtered.isEmpty {
                    Text("没有匹配的关注").font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 12)
                }
            }
            Divider()
            Text("共关注 \(model.total) 位 UP 主")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.vertical, 8)
        }
    }

    private var filterField: some View {
        AppTextField(placeholder: "筛选", text: $model.filter, systemImage: "magnifyingglass",
                     onClear: { model.filter = "" })
    }

    // MARK: 状态

    @ViewBuilder private var emptyOrLoading: some View {
        if model.isLoading {
            FollowingsSkeleton()
        } else if let error = model.errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text("加载失败").font(.headline)
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("重试") { Task { await model.loadMoreIfNeeded() } }.buttonStyle(.pillProminent)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "person.2").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text("还没有关注任何人").font(.headline)
            }
        }
    }
}

/// 右栏：某位 UP 主。页头：名字 + 「投稿 / 动态」分段 + 打开主页；内容随分段切换（投稿网格 / 动态时间线）。
private struct FollowingVideos: View {
    @ObservedObject var model: UserViewModel
    let user: FollowingUser
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var reposts = DynamicReposts.shared
    @State private var commentTarget: DynamicItem?
    @State private var repostTarget: DynamicItem?

    var body: some View {
        PinnedHeaderPage(topPadding: 8, bottomPadding: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.uname).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if !user.sign.isEmpty {
                        Text(user.sign).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                // 与其他页面（UP 主主页等）同一个自绘标签切换器。
                FullWidthSegmented(
                    options: [UserViewModel.Tab.videos, .dynamics].map { ($0.title, $0) },   // 合集在主页里
                    selection: $model.tab)
                    .frame(width: 180, height: 28)
                // 和切换器同高：它的实际高度是 28 加上下各 2 的底边。
                Button("打开主页") { appState.openUser(user.mid) }
                    .buttonStyle(PillButtonStyle(fixedHeight: 32, isSelector: true))
            }
            .padding(.horizontal, 24)
        } content: { headerHeight, toolbarHeight, onScrolled in
            switch model.tab {
            case .videos: videosPage(headerHeight, toolbarHeight, onScrolled)
            case .dynamics: dynamicsPage(headerHeight, toolbarHeight, onScrolled)
            case .collections: EmptyView()
            }
        }
        // 结果留在共用的模型里：页面重建时不取消请求，否则会显示成「加载失败：已取消」。
        .task { if model.videos.isEmpty { Task { await model.loadVideos(reset: true) } } }
        .task(id: model.tab) { if model.tab == .dynamics { Task { await model.loadDynamicsIfNeeded() } } }
        .sheet(item: $commentTarget) { item in DynamicCommentsSheet(item: item) }
        .sheet(item: $repostTarget) { item in DynamicRepostSheet(item: item) }
        .alert("提示", isPresented: Binding(
            get: { model.dynamicActionMessage != nil },
            set: { if !$0 { model.dynamicActionMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.dynamicActionMessage = nil }
        } message: { Text(model.dynamicActionMessage ?? "") }
    }

    private func videosPage(_ headerHeight: CGFloat, _ toolbarHeight: CGFloat, _ onScrolled: @escaping (Bool) -> Void) -> some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                onNearEnd: { Task { if let last = model.videos.last { await model.loadMoreVideosIfNeeded(current: last) } } },
                restoreKey: "following-\(user.mid)",
                isLoadingMore: !model.videos.isEmpty && (model.isLoadingVideos || model.hasMoreVideos),
                pinnedHeader: headerHeight,
                onScrolled: onScrolled
            )
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoadingVideos,
                errorMessage: model.videosError,
                emptySymbol: "play.rectangle",
                emptyText: "TA 还没有投稿",
                retry: { Task { await model.loadVideos(reset: true) } }
            )
            .padding(.top, toolbarHeight + headerHeight)
        }
    }

    private func dynamicsPage(_ headerHeight: CGFloat, _ toolbarHeight: CGFloat, _ onScrolled: @escaping (Bool) -> Void) -> some View {
        ZStack {
            TimelineList(
                items: model.dynamics,
                columnWidth: 640,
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
                        onForward: { if appState.user == nil { appState.isShowingLogin = true } else { repostTarget = item } },
                        forwardCount: reposts.count(item)
                    ))
                },
                onNearEnd: { Task { if let last = model.dynamics.last { await model.loadMoreDynamicsIfNeeded(current: last) } } },
                restoreKey: "following-\(user.mid)-dynamics",
                isLoadingMore: !model.dynamics.isEmpty && (model.isLoadingDynamics || model.hasMoreDynamics),
                pinnedHeader: headerHeight,
                onScrolled: onScrolled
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
            .padding(.top, toolbarHeight + headerHeight)
        }
    }
}
