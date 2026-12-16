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
            diskCapacity: ImageCache.storedLimitMB * 1024 * 1024,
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

    // MARK: 缓存管理（设置页用）

    /// 磁盘上的缓存字节数。
    var diskUsage: Int { session.configuration.urlCache?.currentDiskUsage ?? 0 }

    /// 清空内存和磁盘上的图片缓存。
    func clear() {
        memory.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// 设置里可选的磁盘缓存上限（MB）。
    static let limitOptions = [100, 250, 500, 1024, 2048, 4096]
    static let limitKey = "imageCacheLimitMB"
    static var storedLimitMB: Int {
        let v = UserDefaults.standard.integer(forKey: limitKey)
        return v > 0 ? v : 250
    }

    /// 图片缓存的磁盘上限（超出后系统按最久未用淘汰）。
    func applyLimit(megabytes: Int) {
        session.configuration.urlCache?.diskCapacity = max(megabytes, 10) * 1024 * 1024
    }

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
/// `showsStatus`：加载中显示转圈，失败显示「点按重试」（评论图、动态图这类用户点开才看得到的图用）。
struct CachedImage: View {
    let url: URL?
    var placeholder: Color = Color.secondary.opacity(0.14)
    var showsStatus = false
    @State private var loaded: UIImage?
    @State private var loadedURL: URL?
    @State private var failedURL: URL?
    @State private var attempt = 0

    private struct TaskKey: Hashable { let url: URL?; let attempt: Int }

    var body: some View {
        let image = ImageCache.shared.cachedImage(for: url) ?? (loadedURL == url ? loaded : nil)
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if showsStatus, url != nil, failedURL == url {
                Button { failedURL = nil; attempt += 1 } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 18, weight: .semibold))
                        Text("加载失败，点按重试").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(placeholder)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                if showsStatus, url != nil {
                    placeholder.skeleton()
                } else {
                    placeholder
                }
            }
        }
        .task(id: TaskKey(url: url, attempt: attempt)) {
            guard let url else { return }
            // 内存里已有（body 求值之后才进缓存的）也要写进状态，否则视图不会刷新、一直停在占位。
            if let hit = ImageCache.shared.cachedImage(for: url) { loaded = hit; loadedURL = url; return }
            // 不能因为 task 被取消就丢掉结果：骨架屏换成内容、列表刷新时 SwiftUI 会取消并重建这个 task，
            // 图片其实已经下载进了缓存。`loadedURL == url` 已经保证了 url 变了之后不会错用旧图。
            if let img = await ImageCache.shared.load(url) {
                loaded = img
                loadedURL = url
            } else if !Task.isCancelled {
                failedURL = url
            }
        }
    }
}
