import SwiftUI
import SwiftliliKit

/// 首页（推荐）与热门。内容就是一块视频网格：没有页面大标题（窗口标题已经是页面名），
/// 刷新在工具栏和「导航 → 刷新」(⌘R)，不再用悬浮按钮盖在内容上。
struct HomeView: View {
    @StateObject private var model: DiscoveryViewModel
    @EnvironmentObject private var appState: AppState
    private let scrollKey: String

    init(mode: DiscoveryViewModel.Mode = .recommended, title: String = "推荐") {
        scrollKey = mode == .recommended ? "home" : "popular"
        _model = StateObject(wrappedValue: mode == .recommended
            ? DiscoveryViewModel.recommendedStore
            : DiscoveryViewModel.popularStore)
    }

    var body: some View {
        ZStack {
            VideoGrid(videos: model.videos, onNearEnd: { Task { await model.loadMoreIfNeeded() } },
                      restoreKey: scrollKey, isLoadingMore: !model.videos.isEmpty && (model.isLoading || model.hasMore) && model.errorMessage == nil)
                // 滚动内容要延伸到工具栏下面，工具栏的材质 / 边缘效果才有东西可模糊、淡出。
                .ignoresSafeArea(.container, edges: .top)
            GridStatus(isEmpty: model.videos.isEmpty, isLoading: model.isLoading,
                       errorMessage: model.errorMessage, retry: { Task { await model.retry() } })
        }
        .background(AppTheme.background)
        .task { await model.loadInitialIfNeeded() }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }
}
