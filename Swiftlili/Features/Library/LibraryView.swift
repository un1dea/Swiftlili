import SwiftUI
import SwiftliliKit

/// 历史记录 / 稍后再看 / 收藏。窗口标题已经是页面名，页面里不再重复大标题；
/// 只有真正有控件的页面（历史的搜索框、收藏的收藏夹选择）才有一条页头，跟着网格一起滚动。
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: LibraryViewModel
    private let scrollKey: String

    init(mode: LibraryViewModel.Mode, title: String) {
        scrollKey = "library-\(mode)"
        _model = StateObject(wrappedValue: LibraryViewModel.store(for: mode))
    }

    var body: some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                context: cardContext,
                header: hasHeader ? AnyView(header) : nil,
                onNearEnd: {
                    Task { await model.loadMoreIfNeeded(user: appState.user) }
                },
                onRemoved: { model.remove($0) },
                restoreKey: scrollKey,
                isLoadingMore: !model.videos.isEmpty && (model.isLoading || model.hasMore)
            )
            .ignoresSafeArea(.container, edges: .top)
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoading,
                errorMessage: model.errorMessage,
                emptySymbol: model.hasNoMatches ? "magnifyingglass" : "tray",
                emptyText: model.hasNoMatches ? "没有匹配「\(model.searchText)」的记录" : "这里暂时没有视频",
                headerInset: hasHeader ? 44 : 0,
                retry: { Task { await model.load(user: appState.user) } }
            )
        }
        .background(AppTheme.background)
        .task(id: appState.user?.id) {
            // 从视频页回来时沿用已有数据；首次进入或换账号才加载。
            let uid: AnyHashable? = appState.user.map { AnyHashable($0.id) }
            if model.loadedUserID != uid || model.videos.isEmpty {
                await model.load(user: appState.user)
                model.loadedUserID = uid
            } else {
                await model.silentRefresh(user: appState.user)
            }
        }
        .onChange(of: appState.refreshTick) { _ in Task { await model.load(user: appState.user) } }
        .onChange(of: model.historyFilter) { _ in Task { await model.load(user: appState.user) } }
        .onChange(of: model.selectedFolderID) { _ in Task { await model.load(user: appState.user) } }
    }

    private var hasHeader: Bool { model.mode == .history || !model.folders.isEmpty }

    private var header: some View {
        HStack(spacing: 12) {
            if model.mode == .history {
                FullWidthSegmented(options: LibraryViewModel.HistoryFilter.allCases.map { ($0.title, $0) },
                                   selection: $model.historyFilter)
                    .frame(width: 200)
                historySearchField
            }
            if !model.folders.isEmpty {
                FilterMenu(name: "收藏夹", options: model.folders.map { ("\($0.title)（\($0.mediaCount)）", Optional($0.id)) },
                           selection: $model.selectedFolderID, symbol: "folder")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(height: 40)
    }

    private var historySearchField: some View {
        AppTextField(placeholder: "搜索浏览记录", text: $model.searchText, systemImage: "magnifyingglass",
                     onClear: { model.searchText = "" })
            .frame(width: 240)
    }

    private var cardContext: VideoCardLibraryContext {
        switch model.mode {
        case .watchLater: return .watchLater
        case .favorites:
            guard let folderID = model.selectedFolderID else { return .standard }
            return .favorites(folderID: folderID)
        case .history: return .standard
        }
    }
}
