import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = SearchViewModel()
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]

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
                    Text("在顶部搜索框输入关键词，可搜索视频或 UP 主")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AppTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }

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

    private var searchResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("“\(appState.submittedSearchText)” 的\(appState.submittedSearchKind.title)搜索结果").font(.system(size: 24, weight: .semibold))
                if appState.submittedSearchKind == .video {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                        ForEach(model.videos) { video in
                            VideoCard(video: video).task {
                                if video.id == model.videos.last?.id {
                                    await model.loadNextPage()
                                }
                            }
                        }
                    }
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(model.users) { user in
                            Button { appState.openUser(user.mid) } label: {
                                HStack(spacing: 14) {
                                    CachedAsyncImage(url: secureURL(user.upic))
                                        .frame(width: 52, height: 52)
                                        .clipShape(Circle())
                                    VStack(alignment: .leading, spacing: 5) {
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
                                .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                .pointerCursor()
                            .task {
                                if user.id == model.users.last?.id {
                                    await model.loadNextPage()
                                }
                            }
                        }
                    }
                }
                if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding() }
                if model.videos.isEmpty && model.users.isEmpty && !model.isLoading {
                    Text(model.errorMessage ?? "没有找到相关\(appState.submittedSearchKind.title)").foregroundStyle(.secondary)
                }
            }.padding(Metrics.pagePadding)
        }
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
