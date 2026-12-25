import AppKit
import SwiftliliKit

/// 一张图片的亮度小样（32×32）。图片解码时在后台算一次，之后封面上的角标、按钮按自己压着的位置查表，
/// 决定玻璃要不要加深；滚动时不再碰原图。
/// 顺便取一个主色，列表封面的渐变和标签用它（见 `CoverStyle`）。
final class ImageLuma: NSObject, @unchecked Sendable {
    private static let side = 32
    /// 亮于这个值就把玻璃加深（静态图片不会来回跳，一个门槛就够）。
    private static let bright = 0.5

    private let values: [UInt8]
    private let aspect: CGFloat
    /// 封面的主色，只有色相和适度的饱和度（最亮的分量是 1），深浅由使用者定。
    let tint: SIMD3<Double>

    init?(_ image: CGImage) {
        let side = Self.side
        guard image.width > 0, image.height > 0,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        // 缩小时求平均，而不是抽点：否则细碎的图案会误判。
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        values = Array(UnsafeBufferPointer(start: data, count: side * side))
        aspect = CGFloat(image.width) / CGFloat(image.height)
        tint = CoverPalette.tint(of: image)
    }

    /// `rect` 在整张图片里的位置（0...1），图片以「居中填满」画在 `size` 里。
    private func unitRect(_ rect: CGRect, in size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return nil }
        let drawn = size.width / size.height > aspect
            ? CGSize(width: size.width, height: size.width / aspect)
            : CGSize(width: size.height * aspect, height: size.height)
        let left = (size.width - drawn.width) / 2, top = (size.height - drawn.height) / 2
        return CGRect(x: (rect.minX - left) / drawn.width, y: (rect.minY - top) / drawn.height,
                      width: rect.width / drawn.width, height: rect.height / drawn.height)
    }

    /// 图片以「居中填满」画在 `size` 里时，`rect`（左上角为原点）下面是不是亮的。
    func isBright(under rect: CGRect, in size: CGSize) -> Bool {
        guard let unit = unitRect(rect, in: size) else { return true }
        let side = Self.side
        func range(_ from: CGFloat, _ to: CGFloat) -> ClosedRange<Int> {
            let start = min(max(Int(from * CGFloat(side)), 0), side - 1)
            return start...min(max(Int((to * CGFloat(side)).rounded(.up)) - 1, start), side - 1)
        }
        let xs = range(unit.minX, unit.maxX)
        let ys = range(unit.minY, unit.maxY)
        var sum = 0
        for y in ys { for x in xs { sum += Int(values[y * side + x]) } }
        return Double(sum) / Double(xs.count * ys.count * 255) > Self.bright
    }
}

private nonisolated(unsafe) var lumaKey: UInt8 = 0

extension NSImage {
    /// `ImageRepository` 给出的图片都带着它；别处来的是 nil。
    var luma: ImageLuma? {
        get { objc_getAssociatedObject(self, &lumaKey) as? ImageLuma }
        set { objc_setAssociatedObject(self, &lumaKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
