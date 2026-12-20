import SwiftUI
import AppKit
import SwiftliliKit

/// 「关注」：左侧是关注的 UP 主列表（系统 `List`，支持上下键），右侧是内容；原来的「动态」页并入这里。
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
                    Divider()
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
            filterField.padding(.horizontal, 10).padding(.vertical, 8)
            ScrollViewReader { proxy in
                List(selection: Binding(get: { model.selected }, set: { model.select($0) })) {
                    if !isSearching {
                        Label {
                            Text("全部动态").font(.system(size: 13))
                        } icon: {
                            Image(systemName: "rectangle.stack.fill").foregroundStyle(Color.accentColor).frame(width: 32, height: 32)
                        }
                        .padding(.vertical, 4)
                        .tag(FollowingsViewModel.allID)
                        .id(FollowingsViewModel.allID)
                    }
                    ForEach(filtered) { user in
                        row(user)
                            .tag(user.mid)
                            .id(user.mid)
                            .onAppear {
                                guard user.id == model.users.last?.id else { return }
                                Task { await model.loadMoreIfNeeded(current: user) }
                            }
                    }
                    if model.isLoading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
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
                    }
                }
                .listStyle(.inset)
                .onAppear { if let mid = model.selected { proxy.scrollTo(mid) } }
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
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("筛选", text: $model.filter).textFieldStyle(.plain)
            if !model.filter.isEmpty {
                Button { model.filter = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("清空筛选")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func row(_ user: FollowingUser) -> some View {
        HStack(spacing: 10) {
            CachedAsyncImage.avatar(url: secureURL(user.face), pointSize: 32)
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            Text(user.uname).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .help(user.sign.isEmpty ? user.uname : user.sign)
        .contextMenu {
            Button("打开主页") { appState.openUser(user.mid) }
            Button("复制主页链接") {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString("https://space.bilibili.com/\(user.mid)", forType: .string)
            }
        }
    }

    // MARK: 状态

    @ViewBuilder private var emptyOrLoading: some View {
        if model.isLoading {
            UserRowsSkeleton()
        } else if let error = model.errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text("加载失败").font(.headline)
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("重试") { Task { await model.loadMoreIfNeeded() } }.buttonStyle(.borderedProminent)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "person.2").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text("还没有关注任何人").font(.headline)
            }
        }
    }

    private func secureURL(_ value: String) -> URL? {
        URL(string: value.replacingOccurrences(of: "http://", with: "https://"))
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
        VStack(spacing: 0) {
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
                    options: UserViewModel.Tab.allCases.map { ($0.title, $0) },
                    selection: $model.tab)
                    .frame(width: 180, height: 28)
                Button("打开主页") { appState.openUser(user.mid) }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            ZStack {
                switch model.tab {
                case .videos: videosPage
                case .dynamics: dynamicsPage
                }
            }
        }
        .task { if model.videos.isEmpty { await model.loadVideos(reset: true) } }
        .task(id: model.tab) { if model.tab == .dynamics { await model.loadDynamicsIfNeeded() } }
        .sheet(item: $commentTarget) { item in DynamicCommentsSheet(item: item) }
        .sheet(item: $repostTarget) { item in DynamicRepostSheet(item: item) }
        .alert("提示", isPresented: Binding(
            get: { model.dynamicActionMessage != nil },
            set: { if !$0 { model.dynamicActionMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.dynamicActionMessage = nil }
        } message: { Text(model.dynamicActionMessage ?? "") }
    }

    private var videosPage: some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                onNearEnd: { Task { if let last = model.videos.last { await model.loadMoreVideosIfNeeded(current: last) } } },
                restoreKey: "following-\(user.mid)",
                isLoadingMore: !model.videos.isEmpty && (model.isLoadingVideos || model.hasMoreVideos)
            )
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoadingVideos,
                errorMessage: model.videosError,
                emptySymbol: "play.rectangle",
                emptyText: "TA 还没有投稿",
                retry: { Task { await model.loadVideos(reset: true) } }
            )
        }
    }

    private var dynamicsPage: some View {
        ZStack {
            TimelineList(
                items: model.dynamics,
                columnWidth: 680,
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
}
