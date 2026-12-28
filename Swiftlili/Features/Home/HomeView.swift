import SwiftUI
import SwiftliliKit

/// 首页（推荐）。内容就是一块视频网格：没有页面大标题（窗口标题已经是页面名），
/// 刷新在工具栏和「导航 → 刷新」(⌘R)，不再用悬浮按钮盖在内容上。
struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var history = ContinueWatching.shared
    @ObservedObject private var model = DiscoveryViewModel.recommendedStore
    private var shelf: ((CGFloat) -> AnyView)? {
        guard !history.videos.isEmpty else { return nil }
        let videos = history.videos
        return { AnyView(ContinueWatchingShelf(videos: videos, pageWidth: $0)) }
    }

    var body: some View {
        ZStack {
            VideoGrid(videos: model.videos,
                      widthHeader: shelf,
                      onNearEnd: { Task { await model.loadMoreIfNeeded() } },
                      restoreKey: "home", isLoadingMore: !model.videos.isEmpty && (model.isLoading || model.hasMore) && model.errorMessage == nil)
                // 滚动内容要延伸到工具栏下面，工具栏的材质 / 边缘效果才有东西可模糊、淡出。
                .ignoresSafeArea(.container, edges: .top)
            GridStatus(isEmpty: model.videos.isEmpty, isLoading: model.isLoading,
                       errorMessage: model.errorMessage, retry: { Task { await model.retry() } })
        }
        .background(AppTheme.background)
        .task { await model.loadInitialIfNeeded() }
        .task(id: appState.user?.id) { await history.load(user: appState.user) }
        .onChange(of: appState.refreshTick) { _ in
            Task { await model.refresh() }
            Task { await history.load(user: appState.user) }
        }
    }
}
