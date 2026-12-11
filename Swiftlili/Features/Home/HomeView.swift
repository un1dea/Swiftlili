import SwiftUI

/// 首页（推荐）与热门。内容就是一块视频网格：没有页面大标题（窗口标题已经是页面名），
/// 刷新在工具栏和「导航 → 刷新」(⌘R)，不再用悬浮按钮盖在内容上。
struct HomeView: View {
    @StateObject private var model: DiscoveryViewModel
    @EnvironmentObject private var appState: AppState

    init(mode: DiscoveryViewModel.Mode = .recommended, title: String = "推荐") {
        _model = StateObject(wrappedValue: mode == .recommended
            ? DiscoveryViewModel.recommendedStore
            : DiscoveryViewModel.popularStore)
    }

    var body: some View {
        ZStack {
            VideoGrid(videos: model.videos, onNearEnd: { Task { await model.loadMoreIfNeeded() } })
                // 滚动内容要延伸到工具栏下面，工具栏的材质 / 边缘效果才有东西可模糊、淡出。
                .ignoresSafeArea(.container, edges: .top)
            status
        }
        .background(AppTheme.background)
        .task { await model.loadInitialIfNeeded() }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }

    @ViewBuilder private var status: some View {
        if model.videos.isEmpty {
            if model.isLoading {
                ProgressView()
            } else if let error = model.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text("加载失败").font(.headline)
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("重试") { Task { await model.retry() } }.buttonStyle(.borderedProminent)
                }
            }
        } else if model.isLoading {
            VStack { Spacer(); ProgressView().controlSize(.small).padding(10) }
                .allowsHitTesting(false)
        }
    }
}
