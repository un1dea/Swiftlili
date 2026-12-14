import SwiftUI
import SwiftliliKit

/// 相关推荐：横向缩略图 + 标题 / UP 主 / 统计。点开推入另一个视频页。
struct RelatedList: View {
    let videos: [Video]
    let isLoading: Bool
    let failed: Bool
    let retry: () -> Void
    let open: @Sendable (Video) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(videos) { video in
                Button { open(video) } label: { RelatedRow(video: video) }.buttonStyle(.plain)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(20)
            } else if failed {
                VStack(spacing: 8) {
                    Text("相关推荐加载失败").font(.callout).foregroundStyle(.secondary)
                    Button("重试", action: retry).buttonStyle(.bordered)
                }.frame(maxWidth: .infinity).padding(20)
            } else if videos.isEmpty {
                Text("暂无相关推荐").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct RelatedRow: View {
    let video: Video

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.secondary.opacity(0.12)
                .frame(width: 150, height: 84)
                .overlay { AsyncImage(url: video.thumbnailURL) { $0.image?.resizable().scaledToFill() } }
                .overlay(alignment: .bottomTrailing) {
                    if !video.duration.isEmpty {
                        Text(video.duration).font(.caption2.monospacedDigit().weight(.medium)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(.black.opacity(0.6), in: Capsule()).padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Text(video.creator).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(video.statsLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 84)
        .contentShape(Rectangle())
    }
}

/// 视频页里的列表是放在 UIKit 分页容器（`UIHostingController`）里的，里面的 `NavigationLink` 找不到导航栈：
/// 改由外层把"打开视频"作为环境函数传进来。
private struct OpenVideoKey: EnvironmentKey {
    static let defaultValue: @Sendable (Video) -> Void = { _ in }
}

extension EnvironmentValues {
    var openVideo: @Sendable (Video) -> Void {
        get { self[OpenVideoKey.self] }
        set { self[OpenVideoKey.self] = newValue }
    }
}
