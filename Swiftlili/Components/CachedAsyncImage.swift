import SwiftUI
import SwiftliliKit

struct CachedAsyncImage: View {
    let url: URL?
    var placeholderSymbol = "photo"
    var contentMode: ContentMode = .fill
    /// Longest edge this image is ever drawn at, in pixels. Leave it at the
    /// default for full-width artwork; pass a real size for anything small and
    /// repeated - an avatar decoded at 960px costs ~3.6MB of cache and is
    /// resampled on every scrolled frame for the sake of a 38pt circle.
    var maximumPixelSize = ImageRepository.defaultMaximumPixelSize
    @State private var image: NSImage?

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
            else { Image(systemName: placeholderSymbol).font(.title).foregroundStyle(.tertiary) }
        }
        .clipped()
        .task(id: url) {
            guard let url else { return }
            image = try? await ImageRepository.shared.image(
                for: url,
                maximumPixelSize: maximumPixelSize
            )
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
