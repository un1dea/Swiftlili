import SwiftUI

struct HomeView: View {
    private static let topAnchor = "home-scroll-top"

    @StateObject private var model: DiscoveryViewModel
    let title: String
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]

    init(mode: DiscoveryViewModel.Mode = .recommended, title: String = "推荐") {
        _model = StateObject(wrappedValue: mode == .recommended
            ? DiscoveryViewModel.recommendedStore
            : DiscoveryViewModel.popularStore)
        self.title = title
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id(Self.topAnchor)

                        VStack(alignment: .leading, spacing: 20) {
                            Text(title).font(.system(size: 24, weight: .semibold))
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                                ForEach(model.videos) { video in
                                    VideoCard(video: video).onAppear {
                                        // 只有最后一张出现时才翻页；其余卡片不必为此各建一个 Task。
                                        guard video.id == model.videos.last?.id else { return }
                                        Task { await model.loadMoreIfNeeded(current: video) }
                                    }
                                }
                            }
                            if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding() }
                            if let error = model.errorMessage {
                                Button("加载失败：\(error)；点击重试") { Task { await model.retry() } }.buttonStyle(.plain)
                .pointerCursor().foregroundStyle(.red)
                            }
                        }
                        // 顶部由全局工具栏预留高度控制，与侧边栏首项对齐；
                        // 页面自身只保留横向和底部间距。
                        .padding(.horizontal, Metrics.pagePadding)
                        .padding(.bottom, Metrics.pagePadding)
                    }
                }
                Button {
                    Task {
                        scrollToTop(using: scrollProxy, animated: true)
                        await model.refresh()
                        scrollToTop(using: scrollProxy, animated: false)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(Color.accentColor, in: Circle())
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(model.isLoading)
                .opacity(model.isLoading ? 0.6 : 1)
                .help("刷新\(title)")
                .padding(24)
            }
            .background(AppTheme.background)
            .task { await model.loadInitialIfNeeded() }
        }
    }

    private func scrollToTop(using proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(Self.topAnchor, anchor: .top)
            }
        } else {
            proxy.scrollTo(Self.topAnchor, anchor: .top)
        }
    }
}
