import SwiftUI
import SwiftliliKit

struct CachedAsyncImage: View {
    private struct TaskKey: Hashable { let url: URL?; let attempt: Int }
    let url: URL?
    /// 头像的占位图标。其它图片不传：加载中是骨架，失败是一块灰底。
    var placeholderSymbol: String?
    var contentMode: ContentMode = .fill
    /// Longest edge this image is ever drawn at, in pixels. Leave it at the
    /// default for full-width artwork; pass a real size for anything small and
    /// repeated - an avatar decoded at 960px costs ~3.6MB of cache and is
    /// resampled on every scrolled frame for the sake of a 38pt circle.
    var maximumPixelSize = ImageRepository.defaultMaximumPixelSize
    /// 失败显示「点击重试」（评论配图、动态图用）。
    var showsStatus = false
    /// 加载结束后给出图片的亮度和主色小样，失败时是 nil（见 `CoverImage`、`glassImage`）。
    var onLuma: ((ImageLuma?) -> Void)?
    @State private var image: NSImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            // 等比显示的图到了以后不垫底色：透明的图（表情包图标）会露出一个方块。
            if image == nil || contentMode == .fill { Color.secondary.opacity(0.1) }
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
            else if let placeholderSymbol { Image(systemName: placeholderSymbol).font(.title).foregroundStyle(.tertiary) }
            else if url != nil, !failed { PulsingPlaceholder() }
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
            onLuma?(loaded?.luma)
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


/// 图片加载中的占位：灰块轻轻呼吸。
/// 不用 `skeletonShimmer`：它每格一个 30fps 的 TimelineView，一整页海报同时在刷，滚动会卡；这里只是一个 opacity 动画。
private struct PulsingPlaceholder: View {
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.secondary.opacity(0.14)
            .opacity(dim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}
