import SwiftUI
import SwiftliliKit

struct CachedAsyncImage: View {
    private struct TaskKey: Hashable { let url: URL?; let attempt: Int }
    let url: URL?
    var placeholderSymbol = "photo"
    var contentMode: ContentMode = .fill
    /// Longest edge this image is ever drawn at, in pixels. Leave it at the
    /// default for full-width artwork; pass a real size for anything small and
    /// repeated - an avatar decoded at 960px costs ~3.6MB of cache and is
    /// resampled on every scrolled frame for the sake of a 38pt circle.
    var maximumPixelSize = ImageRepository.defaultMaximumPixelSize
    /// 加载中转圈、失败显示「点击重试」（评论配图、动态图用）。
    var showsStatus = false
    @State private var image: NSImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            if let image {
                if contentMode == .fit {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(nsImage: image).resizable().scaledToFill()
                }
            }
            else if showsStatus, url != nil, failed {
                Button { failed = false; attempt += 1 } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise").font(.title3.weight(.semibold))
                        Text("加载失败，点击重试").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            else if showsStatus, url != nil { Color.secondary.opacity(0.1).skeletonShimmer() }
            else { Image(systemName: placeholderSymbol).font(.title).foregroundStyle(.tertiary) }
        }
        .clipped()
        .task(id: TaskKey(url: url, attempt: attempt)) {
            guard let url else { return }
            failed = false
            let loaded = try? await ImageRepository.shared.image(
                for: url,
                maximumPixelSize: maximumPixelSize
            )
            image = loaded
            if loaded == nil, !Task.isCancelled { failed = true }
        }
    }
}

extension CachedAsyncImage {
    /// A small, repeated image such as a comment or uploader avatar.
    static func avatar(url: URL?, pointSize: CGFloat) -> CachedAsyncImage {
        CachedAsyncImage(
            url: url,
            placeholderSymbol: "person.fill",
            maximumPixelSize: Int((pointSize * 2).rounded(.up))
        )
    }
}
