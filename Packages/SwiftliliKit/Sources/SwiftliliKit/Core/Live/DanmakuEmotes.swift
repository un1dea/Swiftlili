import CoreGraphics
import Foundation
import ImageIO

/// 弹幕文字拆成的一段：文字，或 `[doge]` 这样的小表情。
public enum DanmakuRun: Sendable {
    case text(String)
    case emote(URL)

    public static func split(_ text: String, emotes: [String: URL]) -> [DanmakuRun] {
        guard !emotes.isEmpty else { return [.text(text)] }
        var runs: [DanmakuRun] = [], pending = "", rest = text[...]
        while let open = rest.firstIndex(of: "[") {
            pending += rest[..<open]
            rest = rest[open...]
            if let close = rest.firstIndex(of: "]"), let url = emotes[String(rest[...close])] {
                if !pending.isEmpty { runs.append(.text(pending)); pending = "" }
                runs.append(.emote(url))
                rest = rest[rest.index(after: close)...]
            } else {
                pending += "["
                rest = rest.dropFirst()
            }
        }
        pending += rest
        if !pending.isEmpty { runs.append(.text(pending)) }
        return runs
    }
}

/// 画面弹幕用的表情图。弹幕是画成位图的，画之前要先拿到解好码的图。
@MainActor
public enum DanmakuEmotes {
    private static var images: [URL: CGImage] = [:]
    private static var loading: [URL: Task<CGImage?, Never>] = [:]

    public static func image(_ url: URL) -> CGImage? { images[url] }

    /// 下载并缩小到弹幕用得上的尺寸。失败的不记，下次再试。
    public static func load(_ urls: [URL]) async {
        for url in urls where images[url] == nil {
            let task = loading[url] ?? Task.detached(priority: .userInitiated) { await fetch(url) }
            loading[url] = task
            let image = await task.value
            loading[url] = nil
            guard let image else { continue }
            if images.count > 400 { images.removeAll() }
            images[url] = image
        }
    }

    nonisolated private static func fetch(_ url: URL) async -> CGImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
