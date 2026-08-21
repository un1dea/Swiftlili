import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = SearchViewModel()
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]

    var body: some View {
        Group {
            if appState.searchSubmissionID == 0 || currentSearchTextIsEmpty {
                searchPrompt
            } else {
                searchResults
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
    }

    private var currentSearchTextIsEmpty: Bool {
        appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                                    await model.search(appState.submittedSearchText, kind: appState.submittedSearchKind)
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
                            .task {
                                if user.id == model.users.last?.id {
                                    await model.search(appState.submittedSearchText, kind: appState.submittedSearchKind)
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
