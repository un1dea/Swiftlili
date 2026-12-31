import SwiftliliKit
import SwiftUI
import UIKit

// 列表封面（视频、海报、分集剧照）的统一样式，和 macOS 的 `Theme/CoverStyle.swift` 同一套规则，配色共用 `CoverPalette`。
//
// 封面属于内容层，会成片滚动，所以**不用任何玻璃 / 模糊**（HIG `materials.md › Liquid Glass`）。层次来自：
// 取自封面的深色渐变、发丝边、浅色模式下的一圈淡投影（预先画好的九宫格小图，不用图层阴影）。
// 数据用白字直接写在渐变上；只有状态（独家、会员、直播）才配不透明标签。

enum CoverStyle {
    static let accentTag = color(CoverPalette.accent, 1)
    static let edge = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.1) }

    static func tag(_ image: UIImage?) -> UIColor { color(image?.coverTint ?? CoverPalette.neutral, CoverPalette.tagBrightness) }
    static func scrim(_ image: UIImage?) -> [UIColor] {
        let base = color(image?.coverTint ?? CoverPalette.neutral, CoverPalette.scrimBrightness)
        return CoverPalette.scrimStops.map { base.withAlphaComponent($0.alpha) }
    }
    /// 标签的底：会员用粉色，其它取封面自己的深色。
    static func tag(for text: String, _ image: UIImage?) -> UIColor { text.contains("会员") ? accentTag : tag(image) }

    private static func color(_ c: SIMD3<Double>, _ brightness: Double) -> UIColor {
        UIColor(red: c.x * brightness, green: c.y * brightness, blue: c.z * brightness, alpha: 1)
    }
}

private nonisolated(unsafe) var coverTintKey: UInt8 = 0
extension UIImage {
    /// 封面主色，`ImageCache` 解码时在后台算好；别处来的图片是 nil。
    var coverTint: SIMD3<Double>? {
        get { objc_getAssociatedObject(self, &coverTintKey) as? SIMD3<Double> }
        set { objc_setAssociatedObject(self, &coverTintKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

/// 综合热门推荐理由的分类：不透明的亮底和图标，和 macOS 版同一套。
enum CoverTagKind {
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

    var color: UIColor {
        switch self {
        case .views: UIColor(red: 0, green: 0.682, blue: 0.925, alpha: 1)
        case .likes: CoverStyle.accentTag
        case .shares: UIColor(red: 0.204, green: 0.78, blue: 0.349, alpha: 1)
        case .rising: UIColor(red: 1, green: 0.584, blue: 0, alpha: 1)
        case .season: CoverStyle.accentTag
        case .series: UIColor(red: 0, green: 0.682, blue: 0.925, alpha: 1)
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

// MARK: - UIKit

/// 列表格子里的封面：图片 + 底部渐变 + 发丝边，文字等子视图加在它上面。
/// 圆角落在各图层自己身上，外层不裁切：带子视图的裁切每帧都要离屏绘制。
final class CoverView: UIView {
    private let picture = UIImageView()
    private let scrim = ScrimView()
    private let edge = UIView()
    private let restShadow: UIImageView
    var scrimHeight = CoverPalette.scrimHeight { didSet { if scrimHeight != oldValue { setNeedsLayout() } } }
    var showsScrim = true { didSet { scrim.isHidden = !showsScrim } }

    init(radius: CGFloat) {
        restShadow = UIImageView(image: Self.shadow(radius: radius))
        super.init(frame: .zero)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.backgroundColor = .secondarySystemFill
        edge.isUserInteractionEnabled = false
        edge.layer.borderWidth = 0.5
        for view in [picture, scrim, edge] { view.layer.cornerRadius = radius; view.layer.cornerCurve = .continuous }
        scrim.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        [restShadow, picture, scrim, edge].forEach(addSubview)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    var image: UIImage? {
        get { picture.image }
        set { picture.image = newValue; scrim.set(CoverStyle.scrim(newValue)); update() }
    }

    private func update() {
        edge.layer.borderColor = CoverStyle.edge.resolvedColor(with: traitCollection).cgColor
        // 深色背景上看不见投影；图没出来时占位是半透明的，会透出影子。
        restShadow.isHidden = picture.image == nil || traitCollection.userInterfaceStyle == .dark
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.hasDifferentColorAppearance(comparedTo: traitCollection) == true { update() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        edge.frame = bounds
        let h = min(scrimHeight, bounds.height)
        scrim.frame = CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        restShadow.frame = bounds.offsetBy(dx: 0, dy: 2).insetBy(dx: -Self.margin, dy: -Self.margin)
    }

    private static let margin: CGFloat = 12
    private static var shadows: [CGFloat: UIImage] = [:]
    private static func shadow(radius: CGFloat) -> UIImage {
        if let hit = shadows[radius] { return hit }
        let side = radius * 2 + 4 + margin * 2, cap = margin + radius + 1
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            // 形状画在画布外面，只留下它的影子（影子的偏移和模糊按像素算，不随缩放）。
            let g = context.cgContext, scale = format.scale
            g.setShadow(offset: CGSize(width: side * 2 * scale, height: 0), blur: 8 * scale, color: UIColor.black.withAlphaComponent(0.26).cgColor)
            UIColor.black.setFill()
            UIBezierPath(roundedRect: CGRect(x: margin - side * 2, y: margin, width: side - margin * 2, height: side - margin * 2), cornerRadius: radius).fill()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
        shadows[radius] = image
        return image
    }

    private final class ScrimView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
        private var gradient: CAGradientLayer { layer as! CAGradientLayer }
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            gradient.locations = CoverPalette.scrimStops.map { NSNumber(value: Double($0.location)) }
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ colors: [UIColor]) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            gradient.colors = colors.map(\.cgColor)
            CATransaction.commit()
        }
    }
}

// MARK: - SwiftUI

/// SwiftUI 里的封面：图片 + 底部渐变 + 白字 + 左上角标签。尺寸由外面定。
struct CoverImage<Info: View>: View {
    let url: URL?
    let radius: CGFloat
    var showsStatus = false
    var tag = ""
    /// 0 = 没有数据行，不画渐变。
    var scrimHeight = CoverPalette.scrimHeight
    @ViewBuilder let info: () -> Info
    @State private var loaded: UIImage?

    var body: some View {
        let image = ImageCache.shared.cachedImage(for: url) ?? loaded
        Color.clear
            .overlay { CachedImage(url: url, showsStatus: showsStatus, onImage: { loaded = $0 }) }
            .overlay(alignment: .bottom) {
                if scrimHeight > 0 {
                    LinearGradient(stops: zip(CoverStyle.scrim(image), CoverPalette.scrimStops).map { .init(color: Color(uiColor: $0), location: $1.location) },
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: scrimHeight)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { info().foregroundStyle(.white).lineLimit(1).allowsHitTesting(false) }
            .overlay(alignment: .topLeading) {
                if !tag.isEmpty { BangumiBadge(text: tag, color: Color(uiColor: CoverStyle.tag(for: tag, image))).padding(6) }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(uiColor: CoverStyle.edge), lineWidth: 0.5).allowsHitTesting(false))
    }
}

/// 封面右下角的时长。
struct CoverDuration: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.monospacedDigit().weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 8).padding(.bottom, 5)
    }
}
