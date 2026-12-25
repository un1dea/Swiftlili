import AppKit
import CryptoKit
import ImageIO
import SwiftliliKit

@MainActor
final class ImageRepository {
    static let shared = ImageRepository()

    /// Largest edge, in pixels, an image is decoded to when the call site does
    /// not ask for a size. Big enough for a full-width cover on a Retina screen.
    static let defaultMaximumPixelSize = 960

    private struct DecodeKey: Hashable {
        let url: URL
        let maximumPixelSize: Int
    }

    private let cache = NSCache<NSString, NSImage>()
    private let loader: ImageDataLoader
    private let decoder = ImageDecoder()
    private var requests: [DecodeKey: Task<DecodedImage, Error>] = [:]

    private init() {
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 240

        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 20
        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("life.vae.Swiftlili/Images", isDirectory: true)
        loader = ImageDataLoader(
            session: URLSession(configuration: configuration),
            cacheDirectory: cacheDirectory
        )
    }

    /// 内存缓存里已有就同步返回。原生列表行回收复用时用它：滚回来时头像、图片立刻就在，不闪占位。
    func cachedImage(for url: URL, maximumPixelSize: Int = ImageRepository.defaultMaximumPixelSize) -> NSImage? {
        cache.object(forKey: Self.cacheKey(for: DecodeKey(url: url, maximumPixelSize: maximumPixelSize)))
    }

    /// - Parameter maximumPixelSize: the longest edge the caller will ever draw
    ///   this image at, in pixels. Decoding a 38pt avatar at 960px costs ~3.6MB
    ///   of cache per face and makes every scrolled frame resample it, so pass a
    ///   realistic size. The on-disk copy is shared across sizes - only the
    ///   decoded bitmap differs - so asking for a smaller one never re-downloads.
    func image(
        for url: URL,
        maximumPixelSize: Int = ImageRepository.defaultMaximumPixelSize
    ) async throws -> NSImage {
        applyConfiguredMemoryLimit()
        let key = DecodeKey(url: url, maximumPixelSize: maximumPixelSize)
        if let image = cache.object(forKey: Self.cacheKey(for: key)) { return image }
        if let request = requests[key] {
            let image = makeImage(from: try await request.value)
            store(image, for: key)
            return image
        }

        let diskLimitMB = Self.configuredLimitMB
        let loader = loader
        let decoder = decoder
        let request = Task<DecodedImage, Error> {
            let data = try await loader.data(
                for: Self.cdnURL(for: url, maximumPixelSize: maximumPixelSize),
                diskLimitMB: diskLimitMB
            )
            return try await decoder.thumbnail(from: data, maximumPixelSize: maximumPixelSize)
        }

        requests[key] = request
        defer { requests[key] = nil }
        let image = makeImage(from: try await request.value)
        store(image, for: key)
        return image
    }

    /// 给 B 站图床的地址加上**尺寸后缀**，只取真正会用到的像素。
    ///
    /// 为什么必须做：这些图床原图动辄几百 KB 到几 MB（实测本机缓存平均 319KB、
    /// 最大 3.4MB），而界面上一张封面只画几百点宽。加后缀后同一张图的实测对比：
    ///
    /// | 写法 | 大小 |
    /// | --- | --- |
    /// | 原图 | 474 KB |
    /// | `@960w.webp` | 78 KB |
    /// | `@480w.webp` | 27 KB |
    /// | `@320w.webp` | 15 KB |
    ///
    /// 一个改动同时解决三件事：**磁盘缓存小一个数量级、下载更快、解码更省内存**。
    ///
    /// 只对 `hdslb.com` 生效，且**跳过已有后缀或带查询串的地址** —— 那两种拼上去
    /// 会得到一个非法 URL，反而把原本能显示的图弄坏。
    private static func cdnURL(for url: URL, maximumPixelSize: Int) -> URL {
        guard let host = url.host?.lowercased(), host.hasSuffix("hdslb.com") else { return url }
        let text = url.absoluteString
        guard !text.contains("@"), !text.contains("?") else { return url }
        guard maximumPixelSize > 0 else { return url }
        return URL(string: "\(text)@\(maximumPixelSize)w.webp") ?? url
    }

    private static func cacheKey(for key: DecodeKey) -> NSString {
        "\(key.maximumPixelSize)|\(key.url.absoluteString)" as NSString
    }

    private func makeImage(from decoded: DecodedImage) -> NSImage {
        let image = NSImage(
            cgImage: decoded.image,
            size: NSSize(width: decoded.image.width, height: decoded.image.height)
        )
        image.luma = decoded.luma
        return image
    }

    private func store(_ image: NSImage, for key: DecodeKey) {
        cache.setObject(
            image,
            forKey: Self.cacheKey(for: key),
            cost: image.representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 }
        )
    }

    func diskCacheSize() -> Int64 {
        Self.diskCacheSize(at: loader.cacheDirectory)
    }

    func clearDiskCache() {
        cache.removeAllObjects()
        let loader = loader
        Task { await loader.clearDiskCache() }
    }

    nonisolated static var configuredLimitMB: Int {
        let v = UserDefaults.standard.integer(forKey: "imageCacheLimitMB")
        return v > 0 ? v : 128
    }

    private func applyConfiguredMemoryLimit() {
        let limited = Self.configuredLimitMB <= 256
        cache.totalCostLimit = (limited ? 96 : 256) * 1024 * 1024
        cache.countLimit = limited ? 240 : 600
    }

    private static func diskCacheSize(at directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            let values = try? file.resourceValues(forKeys: keys)
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}

private actor ImageDataLoader {
    nonisolated let cacheDirectory: URL

    private let session: URLSession
    private var requests: [URL: Task<Data, Error>] = [:]
    private var lastTrimDate = Date.distantPast

    init(session: URLSession, cacheDirectory: URL) {
        self.session = session
        self.cacheDirectory = cacheDirectory
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func data(for url: URL, diskLimitMB: Int) async throws -> Data {
        let diskURL = cacheURL(for: url)
        if let data = try? Data(contentsOf: diskURL, options: .mappedIfSafe) { return data }
        if let request = requests[url] { return try await request.value }

        let session = session
        let request = Task<Data, Error> {
            var urlRequest = URLRequest(url: url)
            urlRequest.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw APIError.invalidResponse
            }
            return data
        }

        requests[url] = request
        defer { requests[url] = nil }
        let data = try await request.value
        try? data.write(to: diskURL, options: .atomic)

        // A page can add dozens of covers at once. Scanning the complete cache for
        // every downloaded image creates a burst of unnecessary work.
        // **无论开关如何都要有上限。** 早先的写法是"关掉 limitDiskCache 就完全不整理"，
        // 那是一条无界增长的路径；用户反馈的"缓存增长过快、要频繁清理"里，
        // 这条比上限本身更危险。开关现在只决定上限**大小**，不再决定"有没有上限"。
        let diskLimit = Int64(max(diskLimitMB, 16)) * 1024 * 1024
        if Date().timeIntervalSince(lastTrimDate) >= 60 {
            lastTrimDate = Date()
            trimDiskCache(to: diskLimit)
        }
        return data
    }

    func clearDiskCache() {
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        lastTrimDate = .distantPast
    }

    private func cacheURL(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return cacheDirectory.appendingPathComponent(name)
    }

    private func trimDiskCache(to limit: Int64) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }
        var files: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            files.append((file, size, values.contentModificationDate ?? .distantPast))
            total += size
        }
        guard total > limit else { return }
        for file in files.sorted(by: { $0.date < $1.date }) {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            if total <= limit { break }
        }
    }
}

private struct DecodedImage: Sendable {
    let image: CGImage
    let luma: ImageLuma?
}

private actor ImageDecoder {
    func thumbnail(from data: Data, maximumPixelSize: Int) throws -> DecodedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw APIError.invalidResponse
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw APIError.invalidResponse
        }
        let ready = Self.compositorReady(image)
        return DecodedImage(image: ready, luma: ImageLuma(ready))
    }

    /// 转成 Core Animation 的原生像素格式（BGRA、预乘 alpha、sRGB）。
    ///
    /// ImageIO 给出的 CGImage 常是 RGB 无 alpha 或别的字节序；图层首次提交时 Core Animation
    /// 要在**主线程**用 `CGContextDrawImage` 把它重画一遍（实测滚动时占主线程提交耗时的一成）。
    /// 在这个后台 actor 里一次转好，主线程只剩上传纹理。
    private static func compositorReady(_ image: CGImage) -> CGImage {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
