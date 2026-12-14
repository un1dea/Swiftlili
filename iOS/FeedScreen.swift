import SwiftUI
import SwiftliliKit

/// 视频卡片网格：iPhone 两列起、iPad 按宽度自适应。
struct FeedScreen: View {
    let title: String
    @ObservedObject var store: DiscoveryViewModel

    var body: some View {
        ScrollView {
            VideoGridView(videos: store.videos) { video in
                Task { await store.loadMoreIfNeeded(current: video) }
            }
            footer
        }
        .navigationTitle(title)
        .toolbar(UIDevice.current.userInterfaceIdiom == .phone ? .hidden : .automatic, for: .navigationBar)
        .refreshable { await store.refresh() }
        .task { await store.loadInitialIfNeeded() }
    }

    @ViewBuilder private var footer: some View {
        if let message = store.errorMessage {
            VStack(spacing: 8) {
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await store.retry() } }.buttonStyle(.bordered)
            }
            .padding()
        } else if store.isLoading {
            ProgressView().padding()
        }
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
                .overlay {
                    AsyncImage(url: video.thumbnailURL) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                    }
                }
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
