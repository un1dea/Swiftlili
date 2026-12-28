import SwiftUI
import SwiftliliKit

/// 相关推荐：横向缩略图 + 标题 / UP 主 / 统计。点开推入另一个视频页。
struct RelatedList: View {
    let videos: [Video]
    let isLoading: Bool
    let failed: Bool
    let retry: () -> Void
    let open: @Sendable (Video) -> Void

    var contentTop: CGFloat = 0
    var bottomInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    var maxWidth: CGFloat = .infinity

    var body: some View {
        RowCollection(items: videos, key: { [$0.title, $0.statsLine] }, margin: 16, rowSpacing: 14, maxWidth: maxWidth, estimatedHeight: 84,
                      contentTop: contentTop + 12, bottomInset: bottomInset + 12, trailingInset: trailingInset, footer: footer) { video in
            Button { open(video) } label: { RelatedRow(video: video) }.buttonStyle(.plain)
        }
    }

    private var footer: AnyView? {
        if isLoading {
            return AnyView(RelatedSkeleton(count: videos.isEmpty ? 6 : 2).padding(.top, videos.isEmpty ? 0 : 14).padding(.horizontal, 16))
        }
        if failed {
            return AnyView(VStack(spacing: 8) {
                Text("相关推荐加载失败").font(.callout).foregroundStyle(.secondary)
                Button("重试", action: retry).buttonStyle(.bordered)
            }.frame(maxWidth: .infinity).padding(20))
        }
        guard videos.isEmpty else { return nil }
        return AnyView(Text("暂无相关推荐").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30))
    }
}

private struct RelatedRow: View {
    let video: Video

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CoverImage(url: video.thumbnailURL, radius: 8, scrimHeight: video.duration.isEmpty ? 0 : 44) { CoverDuration(text: video.duration) }
                .frame(width: 150, height: 84)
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
