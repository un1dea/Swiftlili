import AppKit
import SwiftUI
import SwiftliliKit

/// 带行内表情的正文。表情加载前用同样大小的透明图占位，行高不变，时间线提前量好的高度因此一直准确。
struct EmoteText: View {
    let message: String
    let emotes: [String: Comment.Content.Emote]
    let pointSize: CGFloat
    @State private var loaded: [URL: NSImage] = [:]

    private static let pixelSize = 160

    var body: some View {
        text
            .font(.system(size: pointSize))
            .accessibilityLabel(message)
            .task(id: message) { await load() }
    }

    private var text: Text {
        EmotePiece.split(message, emotes: emotes).reduce(Text(verbatim: "")) { result, piece in
            switch piece {
            case .text(let string):
                return result + Text(verbatim: string)
            case .emote(_, let emote):
                // 和评论区同一套大小。图片默认坐在基线上，下沉一点才和文字居中。
                let height = (pointSize * (emote.size >= 2 ? 2.4 : 1.45)).rounded()
                return result + Text(Image(nsImage: image(emote, height: height))).baselineOffset(-height * 0.2)
            }
        }
    }

    private func image(_ emote: Comment.Content.Emote, height: CGFloat) -> NSImage {
        let size = NSSize(width: height, height: height)
        guard let url = Self.url(emote),
              let source = loaded[url] ?? ImageRepository.shared.cachedImage(for: url, maximumPixelSize: Self.pixelSize),
              source.size.width > 0, source.size.height > 0 else { return NSImage(size: size, flipped: false) { _ in true } }
        // 等比放进固定的方格，尺寸和占位一致。
        return NSImage(size: size, flipped: false) { rect in
            let scale = min(rect.width / source.size.width, rect.height / source.size.height)
            let fitted = NSSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: NSRect(x: (rect.width - fitted.width) / 2, y: (rect.height - fitted.height) / 2,
                                   width: fitted.width, height: fitted.height))
            return true
        }
    }

    private func load() async {
        for emote in emotes.values {
            guard let url = Self.url(emote), loaded[url] == nil else { continue }
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: Self.pixelSize) else { continue }
            guard !Task.isCancelled else { return }
            loaded[url] = image
        }
    }

    private static func url(_ emote: Comment.Content.Emote) -> URL? {
        URL(string: emote.url.hasPrefix("//") ? "https:\(emote.url)" : emote.url.replacingOccurrences(of: "http://", with: "https://"))
    }
}
