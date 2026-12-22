import SwiftUI
import SwiftliliKit

/// 视频卡片网格：iPhone 两列起、iPad 按宽度自适应。
struct FeedScreen: View {
    let title: String
    @ObservedObject var store: DiscoveryViewModel
    /// 顶部留白（上面有悬浮的切换器时用）。
    var topInset: CGFloat = 0
    var onScrollIntent: ((VideoCollectionScrollIntent) -> Void)?
    /// 上层要往系统工具栏放按钮时（iPhone Duo 首页的搜索），保留导航栏。
    var showsNavigationBar = false
    var home: VideoCollectionHome?
    /// 下拉刷新时顺带刷新的东西。
    var onExtraRefresh: (() async -> Void)?
    @Environment(\.openVideo) private var openVideo

    var body: some View {
        VideoCollection(
            videos: store.videos,
            topInset: topInset,
            footer: footer,
            onNearEnd: { video in Task { await store.loadMoreIfNeeded(current: video) } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await store.retry() } },
            onRefresh: {
                await onExtraRefresh?()
                await store.refresh()
            },
            onScrollIntent: onScrollIntent,
            home: home
        )
        .ignoresSafeArea()
        .toolbar(showsNavigationBar ? .visible : .hidden, for: .navigationBar)
        .task { await store.loadInitialIfNeeded() }
    }

    private var footer: VideoCollectionFooter {
        if let message = store.errorMessage { return .message(message, retryable: true) }
        if store.isLoading { return .loading }
        return .none
    }
}

struct VideoGridView: View {
    let videos: [Video]
    var onAppearItem: (Video) -> Void = { _ in }
    @Environment(\.openVideo) private var openVideo

    private let columns = [GridItem(.adaptive(minimum: 170), spacing: 14, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .center, spacing: 18) {
            ForEach(videos) { video in
                Button { openVideo(video) } label: { VideoCard(video: video) }
                    .buttonStyle(.plain)
                    .onAppear { onAppearItem(video) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct VideoCard: View {
    let video: Video

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.secondary.opacity(0.12)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { CachedImage(url: video.thumbnailURL) }
                .overlay(alignment: .bottomTrailing) {
                    if !video.duration.isEmpty {
                        Text(video.duration)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
            Text(video.creator).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(video.statsLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
