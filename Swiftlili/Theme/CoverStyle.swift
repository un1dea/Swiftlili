import AppKit
import SwiftliliKit
import SwiftUI

// 列表封面（视频、海报、分集剧照）的统一样式，只在这里维护。
//
// 封面属于内容层，会成片滚动，所以**不用任何玻璃 / 模糊**（HIG `materials.md › Liquid Glass`：不要在内容层用液态玻璃）。
// 层次来自三样静态的东西，滚动时合成器只是搬运现成的图层：
//   1. 封面自己的颜色：解码时取一次主色（`ImageLuma.tint`），压暗后做底部渐变和左上角标签的底；
//   2. 发丝边，让封面从背景里立起来；
//   3. 浅色模式下的一圈淡投影（全 App 共用一张九宫格小图，不实时算阴影）。
// 数据（播放、时长、评分）直接用白字写在渐变上；只有「状态」（独家、会员、直播）才配标签。

enum CoverStyle {
    static let tagRadius = CoverPalette.tagRadius
    /// 数据行到封面左右边的距离。
    static let inset: CGFloat = 10
    static let scrimHeight = CoverPalette.scrimHeight
    static let hoverScale: CGFloat = 1.045

    fileprivate static func shade(_ luma: ImageLuma?, brightness: CGFloat) -> NSColor {
        let t = luma?.tint ?? CoverPalette.neutral
        return NSColor(srgbRed: t.x * brightness, green: t.y * brightness, blue: t.z * brightness, alpha: 1)
    }
    /// 不透明的深色，带封面的色相；白字在上面的对比度不低于 8:1。
    static func tag(_ luma: ImageLuma?) -> NSColor { shade(luma, brightness: CoverPalette.tagBrightness) }
    static func scrim(_ luma: ImageLuma?) -> [NSColor] {
        let base = shade(luma, brightness: CoverPalette.scrimBrightness)
        return CoverPalette.scrimStops.map { base.withAlphaComponent($0.alpha) }
    }
    static var scrimLocations: [CGFloat] { CoverPalette.scrimStops.map(\.location) }

    /// 「会员」「直播」的主题粉实底。
    static let accentTag = NSColor(srgbRed: CoverPalette.accent.x, green: CoverPalette.accent.y, blue: CoverPalette.accent.z, alpha: 1)
    static let edge = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.1)
    }
}

/// 综合热门推荐理由的分类：底色和图标。底色是不透明的亮色（点赞用主题粉），上面是白字。
enum CoverTagKind: CaseIterable {
    case views, likes, shares, rising
    /// UP 主主页的合集 / 系列卡片。
    case season, series

    init?(_ text: String) {
        if text.hasSuffix("播放") { self = .views }
        else if text.hasSuffix("点赞") { self = .likes }
        else if text.hasSuffix("分享") { self = .shares }
        else if text.hasSuffix("飙升") { self = .rising }
        else if text == "合集" { self = .season }
        else if text == "系列" { self = .series }
        else { return nil }
    }

    var color: NSColor {
        switch self {
        case .views: NSColor(srgbRed: 0, green: 0.682, blue: 0.925, alpha: 1)     // B 站蓝 #00AEEC
        case .likes: CoverStyle.accentTag                                          // 主题粉
        case .shares: NSColor(srgbRed: 0.204, green: 0.78, blue: 0.349, alpha: 1)  // 系统绿 #34C759
        case .rising: NSColor(srgbRed: 1, green: 0.584, blue: 0, alpha: 1)         // 系统橙 #FF9500
        case .season: CoverStyle.accentTag
        case .series: NSColor(srgbRed: 0, green: 0.682, blue: 0.925, alpha: 1)
        }
    }

    var iconName: String {
        switch self {
        case .views: "IconTagViews"
        case .likes: "IconTagLikes"
        case .shares: "IconTagShares"
        case .rising: "IconTagRising"
        case .season: "IconTagSeason"
        case .series: "IconTagSeries"
        }
    }
}

// MARK: - 原生列表用的图层

/// 封面底部的渐变，自带下方两个圆角，不需要父图层裁切（裁切会让每张卡片每帧多一次离屏绘制）。
final class CoverScrimLayer: CAGradientLayer {
    init(radius: CGFloat) {
        super.init()
        cornerRadius = radius
        cornerCurve = .continuous
        maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        startPoint = CGPoint(x: 0.5, y: 0); endPoint = CGPoint(x: 0.5, y: 1)
        locations = CoverStyle.scrimLocations.map { NSNumber(value: Double($0)) }
        actions = ["colors": NSNull()].merging(noImplicitActions) { a, _ in a }
        tint(nil)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func tint(_ luma: ImageLuma?) { colors = CoverStyle.scrim(luma).map(\.cgColor) }
}

/// 封面左上角标签的底：不透明实色，不描亮边（描了会像玻璃）。文字由卡片画在它上面。
final class CoverTagLayer: CALayer {
    override init() {
        super.init()
        cornerRadius = CoverStyle.tagRadius
        cornerCurve = .continuous
        actions = noImplicitActions
        backgroundColor = CoverStyle.tag(nil).cgColor
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
}

/// 封面静止时的淡投影：一张预先画好的小图九宫格拉伸，不用图层阴影。
final class CoverShadowLayer: CALayer {
    private static let margin: CGFloat = 12
    /// 只在主线程创建卡片时读写。
    private nonisolated(unsafe) static var images: [CGFloat: CGImage] = [:]
    private var side: CGFloat = 0

    init(radius: CGFloat) {
        super.init()
        actions = noImplicitActions
        let core = radius * 2 + 4
        side = core + Self.margin * 2
        if Self.images[radius] == nil { Self.images[radius] = Self.draw(radius: radius, side: side) }
        contents = Self.images[radius]
        contentsScale = 2
        let edge = (Self.margin + radius + 1) / side
        contentsCenter = CGRect(x: edge, y: edge, width: 1 - edge * 2, height: 1 - edge * 2)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// `cover` 是封面的位置；投影略向下偏。
    func place(under cover: CGRect) {
        frame = cover.offsetBy(dx: 0, dy: 2).insetBy(dx: -Self.margin, dy: -Self.margin)
    }

    private static func draw(radius: CGFloat, side: CGFloat) -> CGImage? {
        let pixels = Int(side * 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let rect = CGRect(x: margin * 2, y: margin * 2, width: (side - margin * 2) * 2, height: (side - margin * 2) * 2)
        // 形状画在画布外面，只留下它的影子。
        context.setShadow(offset: CGSize(width: CGFloat(pixels) * 2, height: 0), blur: 16, color: NSColor.black.withAlphaComponent(0.26).cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.addPath(CGPath(roundedRect: rect.offsetBy(dx: -CGFloat(pixels) * 2, dy: 0), cornerWidth: radius * 2, cornerHeight: radius * 2, transform: nil))
        context.fillPath()
        return context.makeImage()
    }
}

extension CALayer {
    /// 列表卡片统一的悬停效果：只放大封面这一组图层，文字不动。以图层中心为准，图层要用 bounds + position 摆放。
    func setCoverZoomed(_ zoomed: Bool, animated: Bool, scale: CGFloat = CoverStyle.hoverScale) {
        let target = CATransform3DMakeScale(zoomed ? scale : 1, zoomed ? scale : 1, 1)
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "transform")
            animation.fromValue = presentation()?.transform ?? transform
            animation.toValue = target
            animation.duration = 0.22
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            add(animation, forKey: "hover")
        } else {
            removeAnimation(forKey: "hover")
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        transform = target
        CATransaction.commit()
    }
}

// MARK: - SwiftUI

/// 带数据行的封面：图片 + 底部渐变 + 白字。尺寸由外面定。
struct CoverImage<Info: View>: View {
    let url: URL?
    var maximumPixelSize = ImageRepository.defaultMaximumPixelSize
    var showsStatus = false
    let radius: CGFloat
    @ViewBuilder let info: () -> Info
    @State private var luma: ImageLuma?
    @State private var settledURL: URL?

    /// 加载中只是一块骨架，渐变和白字等图片出来（或确定失败）再显示。
    private var showsInfo: Bool { url == nil || settledURL == url }

    var body: some View {
        Color.clear
            .overlay { CachedAsyncImage(url: url, maximumPixelSize: maximumPixelSize, showsStatus: showsStatus, onLuma: { luma = $0; settledURL = url }) }
            .overlay(alignment: .bottom) {
                LinearGradient(stops: zip(CoverStyle.scrim(luma), CoverStyle.scrimLocations).map { .init(color: Color(nsColor: $0), location: $1) },
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: CoverStyle.scrimHeight)
                    .opacity(showsInfo ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                info()
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, CoverStyle.inset).padding(.bottom, 7)
                    .opacity(showsInfo ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(nsColor: CoverStyle.edge), lineWidth: 0.5).allowsHitTesting(false))
    }
}
