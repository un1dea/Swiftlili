import CoreGraphics
import Foundation

/// 列表封面的配色（macOS / iOS 共用）：从封面取一个主色，压暗后做底部渐变和标签的底。
/// 封面属于会成片滚动的内容层，不用玻璃和模糊；取色只在图片解码时算一次。
public enum CoverPalette {
    /// 主色只有色相和适度的饱和度（最亮的分量是 1），深浅由下面两个亮度定。
    public static let neutral = SIMD3<Double>(1, 1, 1)
    /// 标签：不透明，白字对比度不低于 8:1。
    public static let tagBrightness = 0.28
    public static let scrimBrightness = 0.15
    /// 白字所在的高度上，压在纯白封面上也有 4.5:1 以上的对比度。
    public static let scrimStops: [(alpha: CGFloat, location: CGFloat)] = [(0, 0), (0.24, 0.32), (0.74, 0.66), (0.88, 1)]
    public static let scrimHeight: CGFloat = 60
    public static let tagRadius: CGFloat = 5
    /// 「会员」「直播」的粉色（sRGB），就是主题粉 #FB7299，和选中态、按钮同色。
    public static let accent = SIMD3<Double>(251 / 255, 114 / 255, 153 / 255)

    /// 16×16 小样按饱和度加权平均：大片灰白不会把颜色冲淡，黑白图得到中性色。
    public static func tint(of image: CGImage) -> SIMD3<Double> {
        let side = 16
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return neutral }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return neutral }
        var sum = SIMD3<Double>(repeating: 0)
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let c = SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255
            sum += c * (c.max() - c.min() + 0.02)
        }
        let peak = sum.max()
        guard peak > 0 else { return neutral }
        // 饱和度封顶 0.6，免得标签比封面还艳。
        let color = sum / peak, saturation = 1 - color.min()
        return saturation > 0.6 ? neutral - (neutral - color) * (0.6 / saturation) : color
    }
}
