import SwiftUI
import AppKit
import SwiftliliKit

/// 「我的关注」：左侧是关注的 UP 主列表（系统 `List`，支持上下键），右侧是选中那位的投稿。
/// 与 iPadOS / tvOS 的关注页同一种分栏结构。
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

    var body: some View {
        Group {
            if model.users.isEmpty {
                emptyOrLoading.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    userColumn.frame(width: 232)
                    Divider()
                    Group {
                        if let user = model.selectedUser {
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
        .onChange(of: appState.refreshTick) { _ in
            Task {
                await model.reload()
                if let user = model.selectedUser { await model.videos(for: user).loadVideos(reset: true) }
            }
        }
    }

    // MARK: 左栏

    private var userColumn: some View {
        VStack(spacing: 0) {
            filterField.padding(.horizontal, 10).padding(.vertical, 8)
            ScrollViewReader { proxy in
                List(selection: Binding(get: { model.selected }, set: { model.select($0) })) {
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
                        Button { Task { await model.loadMoreIfNeeded() } } label: {
                            Label("\(error)，点击重试", systemImage: "exclamationmark.circle")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.inset)
                .onAppear { if let mid = model.selected { proxy.scrollTo(mid) } }
            }
            if !model.filter.isEmpty && filtered.isEmpty {
                Text("没有匹配的已加载关注").font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 12)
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

/// 右栏：某位 UP 主的投稿，复用全局的 `VideoGrid`。
private struct FollowingVideos: View {
    @ObservedObject var model: UserViewModel
    let user: FollowingUser
    @EnvironmentObject private var appState: AppState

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
                Button("打开主页") { appState.openUser(user.mid) }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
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
        .task { if model.videos.isEmpty { await model.loadVideos(reset: true) } }
    }
}
