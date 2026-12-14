import SwiftUI
import UIKit

/// iOS 端图片二级缓存：内存 `NSCache`（同步命中，零闪烁）+ 磁盘 `URLCache`（250MB）+ 并发去重 + 后台解码。
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let memory: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 150 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 50 * 1024 * 1024,
            diskCapacity: 250 * 1024 * 1024,
            diskPath: "SwiftliliImageCache"
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = [
            "Referer": "https://www.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        return URLSession(configuration: config)
    }()

    private let lock = NSLock()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    func cachedImage(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: url as NSURL)
    }

    func load(_ url: URL) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }

        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[url] { return existing }
            let created = Task.detached(priority: .userInitiated) { [session, memory] () -> UIImage? in
                do {
                    var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
                    req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                    let (data, _) = try await session.data(for: req)
                    guard let raw = UIImage(data: data) else { return nil }
                    let decoded = raw.preparingForDisplay() ?? raw
                    let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
                    memory.setObject(decoded, forKey: url as NSURL, cost: cost)
                    return decoded
                } catch {
                    return nil
                }
            }
            inFlight[url] = created
            return created
        }

        let result = await task.value
        lock.withLock { _ = inFlight.removeValue(forKey: url) }
        return result
    }
}

/// 替代 `AsyncImage`：内存命中时首帧同步绘制，滑出再滑回完全不闪烁。
struct CachedImage: View {
    let url: URL?
    var placeholder: Color = Color.secondary.opacity(0.14)
    @State private var loaded: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        let image = ImageCache.shared.cachedImage(for: url) ?? (loadedURL == url ? loaded : nil)
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let url else { return }
            if ImageCache.shared.cachedImage(for: url) != nil { return }
            if let img = await ImageCache.shared.load(url), !Task.isCancelled {
                loaded = img
                loadedURL = url
            }
        }
    }
}
