import SwiftUI
import SwiftliliKit

struct SearchView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = SearchViewModel.shared

    var body: some View {
        Group {
            if isShowingSearchResults {
                searchResults
            } else {
                searchPrompt
            }
        }
        .background(AppTheme.background)
        .task(id: appState.searchSubmissionID) {
            guard appState.searchSubmissionID > 0 else { return }
            // 视图因为进视频页又回来而重建：同一次提交沿用已有结果。
            guard model.handledSubmissionID != appState.searchSubmissionID else { return }
            model.handledSubmissionID = appState.searchSubmissionID
            await model.search(
                appState.submittedSearchText,
                kind: appState.submittedSearchKind,
                reset: true
            )
        }
        .task(id: appState.searchText) {
            let keyword = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            // 用户清空输入框：立刻丢掉上一次的结果，回到空态。
            // 否则重新打字时会把上一个关键词的结果画出来。
            guard !keyword.isEmpty else {
                model.reset()
                return
            }
            // 输入框里有新内容：作废上一批结果与分页游标，
            // 并让迟到的旧响应被代际检查丢弃。
            model.prepare(keyword: keyword)
        }
    }

    /// 结果页只在"提交过搜索"且"输入框里还有内容"时显示。
    /// 两个条件都要：只看 searchText 会让结果页赖着不走；
    /// 只看 submittedSearchText 会让清空后的旧结果继续渲染。
    private var isShowingSearchResults: Bool {
        appState.searchSubmissionID > 0
            && !appState.submittedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchPrompt: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)

            VStack(spacing: 16) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 68, height: 68)
                    .background(Color.accentColor.opacity(0.11), in: Circle())
                    .overlay {
                        Circle()
                            .stroke(Color.accentColor.opacity(0.16), lineWidth: 1)
                    }

                VStack(spacing: 7) {
                    Text("搜索你感兴趣的内容")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text("在顶部搜索框输入关键词，可搜索视频、番剧、UP 主或直播间")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AppTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }

                kindPicker.frame(width: 300)

                Button {
                    appState.focusSearch()
                } label: {
                    Label("开始搜索", systemImage: "text.cursor")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .padding(.top, 3)
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 28)

            Spacer(minLength: 80)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 搜索范围：视频 / UP 主。旧版放在顶部搜索框里；现在搜索框是系统的搜索工具栏项，范围放在页面里。
    private var kindPicker: some View {
        FullWidthSegmented(options: SearchKind.allCases.map { ($0.title, $0) }, selection: Binding(
            get: { appState.searchKind },
            set: { kind in
                guard kind != appState.searchKind else { return }
                // 视频 / 直播间、UP 主、番剧的结果是不同的视图树，切换时这个控件会被重建；记下旧位置让滑块照样滑过去。
                FullWidthSegmentedMemory.note("search-kind", from: SearchKind.allCases.firstIndex(of: appState.searchKind) ?? 0)
                appState.searchKind = kind
                // 已有关键词就按新的范围重新搜一次。
                if !appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.submitSearch()
                }
            }
        ), memoryKey: "search-kind")
    }

    private var resultsHeader: some View {
        HStack(spacing: 12) {
            Text("“\(appState.submittedSearchText)” 的\(appState.submittedSearchKind.title)搜索结果")
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 12)
            kindPicker.frame(width: 280)
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.top, 6)
        .frame(height: 44)
    }

    @ViewBuilder private var searchResults: some View {
        if appState.submittedSearchKind == .bangumi {
            bangumiResults
        } else if appState.submittedSearchKind != .user {
            ZStack {
                VideoGrid(
                    videos: model.videos,
                    header: AnyView(resultsHeader),
                    onNearEnd: { Task { await model.loadNextPage() } },
                    restoreKey: "search-\(appState.submittedSearchKind.rawValue)-\(appState.submittedSearchText)",
                    isLoadingMore: model.isLoading && !model.videos.isEmpty
                )
                .ignoresSafeArea(.container, edges: .top)
                GridStatus(
                    isEmpty: model.videos.isEmpty,
                    isLoading: model.isLoading,
                    errorMessage: model.errorMessage,
                    emptySymbol: "magnifyingglass",
                    emptyText: appState.submittedSearchKind == .live ? "没有找到相关直播间" : "没有找到相关视频",
                    headerInset: 44,
                    retry: { Task { await model.search(appState.submittedSearchText, kind: appState.submittedSearchKind, reset: true) } }
                )
            }
        } else {
            userResults
        }
    }

    private var bangumiResults: some View {
        BangumiPosterGrid(
            cards: model.bangumi,
            skeletonCount: model.isLoading ? 6 : 0,
            header: AnyView(resultsHeader),
            onNearEnd: { Task { await model.loadNextPage() } },
            onOpen: { appState.openBangumi($0.seasonID) })
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .center) {
                if model.bangumi.isEmpty && !model.isLoading {
                    if let error = model.errorMessage {
                        BangumiErrorView(message: error) {
                            Task { await model.search(appState.submittedSearchText, kind: .bangumi, reset: true) }
                        }
                    } else if appState.user == nil {
                        // 未登录时 B 站的番剧搜索接口返回空数据（不是真的没有结果）。
                        BangumiEmptyView(symbol: "person.crop.circle", text: "登录后才能搜索番剧")
                    } else { BangumiEmptyView(symbol: "magnifyingglass", text: "没有找到相关番剧") }
                }
            }
    }

    private var userResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                resultsHeader.padding(.horizontal, -VideoGridMetrics.horizontalInset)
                LazyVStack(spacing: 8) {
                    ForEach(model.users) { user in
                        Button { appState.openUser(user.mid) } label: {
                            HStack(spacing: 14) {
                                CachedAsyncImage.avatar(url: secureURL(user.upic), pointSize: 52)
                                    .frame(width: 52, height: 52)
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(user.uname).font(.headline)
                                    Text(user.usign?.isEmpty == false ? user.usign! : "暂无简介")
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    Text("\(user.fans ?? 0) 粉丝 · \(user.videos ?? 0) 视频")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .task {
                            if user.id == model.users.last?.id { await model.loadNextPage() }
                        }
                    }
                }
                if model.isLoading {
                    if model.users.isEmpty { UserRowsSkeleton().frame(height: 420) }
                    else { ProgressView().frame(maxWidth: .infinity).padding() }
                }
                if model.users.isEmpty && !model.isLoading {
                    Text(model.errorMessage ?? "没有找到相关UP主").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.horizontal, VideoGridMetrics.horizontalInset)
            .padding(.bottom, VideoGridMetrics.bottomInset)
            .backToTopButton()
        }
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
