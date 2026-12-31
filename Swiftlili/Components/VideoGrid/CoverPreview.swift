import AppKit
import SwiftliliKit

/// 卡片封面的悬停预览：B 站的缩略图拼图，用 `contentsRect` 逐格切换。
/// 不起播放器；翻帧是 Core Animation 的离散关键帧动画，播放期间主线程不参与。
/// 一张拼图解码后约 50 MB，只有正悬停的这张卡片持有，移开立刻放掉。
@MainActor
final class CoverPreview {
    private static let frameDuration: TimeInterval = 0.4
    /// 停多久才开始取图：划过卡片不发请求。
    private static let delay: TimeInterval = 0.5

    let layer = CALayer()
    /// 预览走到哪了（底部细线），盖在封面的渐变和文字之上。
    let progress = CALayer()
    private let sheetLayer = CALayer()
    private var task: Task<Void, Never>?

    init(cornerRadius: CGFloat) {
        layer.backgroundColor = NSColor.black.cgColor      // 竖屏视频两边留黑
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.actions = noImplicitActions
        sheetLayer.contentsGravity = .resizeAspect
        sheetLayer.actions = noImplicitActions.merging(["contentsRect": NSNull()]) { a, _ in a }
        layer.addSublayer(sheetLayer)
        progress.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        progress.cornerRadius = 1
        progress.anchorPoint = .zero
        progress.actions = noImplicitActions
        layer.isHidden = true
        progress.isHidden = true
    }

    func layout(in bounds: CGRect) {
        layer.frame = bounds
        sheetLayer.frame = layer.bounds
        let inset = VideoGridMetrics.thumbnailRadius
        progress.position = CGPoint(x: inset, y: bounds.maxY - 5)
        progress.bounds.size.height = 2
    }

    func start(bvid: String) {
        stop()
        task = Task { [weak self] in await self?.run(bvid: bvid) }
    }

    func stop() {
        task?.cancel(); task = nil
        sheetLayer.removeAllAnimations()
        progress.removeAllAnimations()
        layer.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sheetLayer.contents = nil
        layer.isHidden = true
        progress.isHidden = true
        CATransaction.commit()
    }

    private func run(bvid: String) async {
        guard (try? await Task.sleep(nanoseconds: UInt64(Self.delay * 1e9))) != nil,
              let response = try? await APIClient.shared.send(VideoShotEndpoint(bvid: bvid)),
              response.code == 0, let shot = response.data,
              shot.columns > 0, shot.rows > 0, !shot.images.isEmpty else { return }
        let perSheet = shot.columns * shot.rows
        // `index` 开头多一个占位的 0。
        let total = min(max(shot.index.count - 1, 0), shot.images.count * perSheet)
        let sheets = (total + perSheet - 1) / perSheet
        guard sheets > 0, var image = await Self.load(shot.images[0]), !Task.isCancelled else { return }

        var number = 0
        while !Task.isCancelled {
            let first = number * perSheet
            let count = min(perSheet, total - first)
            let duration = Double(count) * Self.frameDuration
            show(image, of: shot, count: count, from: CGFloat(first) / CGFloat(total), to: CGFloat(first + count) / CGFloat(total), repeats: sheets == 1)
            guard sheets > 1 else { return }
            // 这一张快放完时才取下一张：多数人停不到这时候。
            let started = CACurrentMediaTime()
            guard (try? await Task.sleep(nanoseconds: UInt64(max(duration - 8, 0) * 1e9))) != nil else { return }
            number = (number + 1) % sheets
            guard let next = await Self.load(shot.images[number]) else { return }
            let left = max(duration - (CACurrentMediaTime() - started), 0)
            guard (try? await Task.sleep(nanoseconds: UInt64(left * 1e9))) != nil else { return }
            image = next
        }
    }

    private func show(_ image: CGImage, of shot: VideoShot, count: Int, from: CGFloat, to: CGFloat, repeats: Bool) {
        // 最后一张拼图可能裁掉了没用到的行，按实际像素算每格占比。
        let cell = shot.cellPixelSize(sheetWidth: image.width, sheetHeight: image.height)
        let size = CGSize(width: cell.width / CGFloat(image.width), height: cell.height / CGFloat(image.height))
        let rects = (0..<count).map { i in
            CGRect(origin: CGPoint(x: CGFloat(i % shot.columns) * size.width, y: CGFloat(i / shot.columns) * size.height), size: size)
        }
        let duration = Double(count) * Self.frameDuration

        let frames = CAKeyframeAnimation(keyPath: "contentsRect")
        frames.values = rects.map { NSValue(rect: $0) }
        frames.calculationMode = .discrete
        let width = max(layer.bounds.width - VideoGridMetrics.thumbnailRadius * 2, 0)
        let line = CABasicAnimation(keyPath: "bounds.size.width")
        line.fromValue = width * from
        line.toValue = width * to
        for animation in [frames, line] as [CAAnimation] {
            animation.duration = duration
            animation.repeatCount = repeats ? .infinity : 1
        }

        let appearing = layer.isHidden
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sheetLayer.contents = image
        sheetLayer.contentsRect = rects[count - 1]
        progress.bounds.size.width = width * to
        layer.isHidden = false
        progress.isHidden = false
        CATransaction.commit()
        sheetLayer.add(frames, forKey: "frames")
        progress.add(line, forKey: "line")
        if appearing {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.2
            layer.add(fade, forKey: "fade")
        }
    }

    /// 下载并在后台解完码，交给图层时主线程不再解。
    private nonisolated static func load(_ raw: String) async -> CGImage? {
        let string = raw.hasPrefix("//") ? "https:\(raw)" : raw.replacingOccurrences(of: "http://", with: "https://")
        guard let url = URL(string: string), let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
