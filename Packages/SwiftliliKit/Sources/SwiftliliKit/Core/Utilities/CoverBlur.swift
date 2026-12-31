import CoreImage
import CoreImage.CIFilterBuiltins

/// 「不感兴趣」卡片上的模糊封面。只算一次、得到一张普通位图：列表里不能挂实时模糊（滚动掉帧）。
public enum CoverBlur {
    nonisolated(unsafe) private static let context = CIContext()

    public static func blurred(_ image: CGImage) -> CGImage? {
        // 先缩到 240px 宽：模糊后看不出差别，计算量小得多。
        let scale = min(1, 240 / CGFloat(max(image.width, 1)))
        let input = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = 10
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: input.extent.integral)
    }
}
