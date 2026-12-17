import SwiftUI
import UIKit

// 骨架屏：加载时用「形状和真实内容一致的灰块 + 一道扫过的高光」代替转圈。
// 所有骨架共用同一个时间轴（扫光同相），减少减弱动态效果时使用 `accessibilityReduceMotion` 直接静止。

private enum SkeletonStyle {
    static let period: Double = 1.4
}

// MARK: - SwiftUI

private struct ShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        // 灰块本身很淡、又用它自己做蒙版：高光要用白色才看得出来（深色下黑色高光等于没有）。
        let shine = Color.white.opacity(colorScheme == .dark ? 0.8 : 1)
        return content.overlay {
            if !reduceMotion {
                TimelineView(.animation) { context in
                    GeometryReader { proxy in
                        let t = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: SkeletonStyle.period) / SkeletonStyle.period
                        let w = proxy.size.width
                        LinearGradient(colors: [shine.opacity(0), shine, shine.opacity(0)],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: w * 0.6)
                            .offset(x: (t * 1.8 - 0.6) * w)
                    }
                }
                .mask(content)
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// 给一组骨架灰块加上扫光，并对辅助功能隐藏。
    func skeleton() -> some View {
        modifier(ShimmerModifier())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
    }
}

/// 一块骨架灰色（圆角矩形 / 圆）。
struct SkeletonBar: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 5

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.primary.opacity(0.08))
            .frame(width: width, height: height)
    }
}

struct SkeletonCircle: View {
    var size: CGFloat
    var body: some View { Circle().fill(Color.primary.opacity(0.08)).frame(width: size, height: size) }
}

/// 相关推荐：横向缩略图 + 两行文字。
struct RelatedSkeleton: View {
    var count = 6
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonBar(width: 150, height: 84, radius: 10)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(height: 14)
                        SkeletonBar(width: 110, height: 14)
                        Spacer(minLength: 0)
                        SkeletonBar(width: 70, height: 11)
                    }
                    .frame(height: 84)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skeleton()
    }
}

/// 评论列表：头像 + 昵称 + 两三行正文。
struct CommentsSkeleton: View {
    var count = 5
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<count, id: \.self) { index in
                HStack(alignment: .top, spacing: 12) {
                    SkeletonCircle(size: 36)
                    VStack(alignment: .leading, spacing: 9) {
                        SkeletonBar(width: 90, height: 11)
                        SkeletonBar(height: 13)
                        SkeletonBar(width: index % 2 == 0 ? 200 : 140, height: 13)
                        SkeletonBar(width: 120, height: 10)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 16)
        .skeleton()
    }
}

/// 动态卡片：头像 + 昵称 + 正文 + 大图 + 底部操作栏。
struct DynamicSkeleton: View {
    var videosOnly = false
    var count = 3
    // 尺寸与 `DynamicCardView` / `DynamicVideoRow` 一一对应。
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<(videosOnly && count > 1 ? count * 2 : count), id: \.self) { _ in
                if videosOnly { videoRow } else { post }
                Divider().padding(.leading, 16)
            }
        }
        .skeleton()
    }

    private var videoRow: some View {
        HStack(alignment: .top, spacing: 12) {
            SkeletonBar(width: isPad ? 224 : 148, height: isPad ? 126 : 83, radius: 8)
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBar(height: 13)
                SkeletonBar(width: 130, height: 13)
                SkeletonBar(width: 100, height: 10)
                SkeletonBar(width: 80, height: 10)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var post: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SkeletonCircle(size: isPad ? 44 : 38)
                VStack(alignment: .leading, spacing: 7) {
                    SkeletonBar(width: 100, height: 12)
                    SkeletonBar(width: 60, height: 10)
                }
                Spacer()
            }
            SkeletonBar(height: 13)
            SkeletonBar(width: 220, height: 13)
            SkeletonBar(height: 170, radius: 10)
            HStack(spacing: 24) {
                ForEach(0..<3, id: \.self) { _ in SkeletonBar(width: 48, height: 12).frame(height: 28) }
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

/// 用户搜索结果：头像 + 昵称 + 简介。
struct UserRowsSkeleton: View {
    var count = 6
    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 12) {
                    SkeletonCircle(size: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 120, height: 13)
                        SkeletonBar(width: 200, height: 11)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .skeleton()
    }
}

/// 个人中心：头像 + 昵称。
struct ProfileSkeleton: View {
    var body: some View {
        VStack(spacing: 14) {
            SkeletonCircle(size: 72)
            SkeletonBar(width: 120, height: 16)
            SkeletonBar(width: 180, height: 11)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skeleton()
    }
}

// MARK: - UIKit（视频列表）

/// 带扫光的灰块：多个实例共用同一个相位（按绝对时间取模），所以整屏的扫光是同步的。
final class ShimmerView: UIView {
    private let highlight = CAGradientLayer()
    private static let animationKey = "shimmer"

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.label.withAlphaComponent(0.08)
        clipsToBounds = true
        highlight.startPoint = CGPoint(x: 0, y: 0.5)
        highlight.endPoint = CGPoint(x: 1, y: 0.5)
        highlight.colors = Self.highlightColors(traitCollection)
        layer.addSublayer(highlight)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlight.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.6, height: bounds.height)
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { restart() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        backgroundColor = UIColor.label.withAlphaComponent(0.08)
        highlight.colors = Self.highlightColors(traitCollection)
    }

    /// 两端用「同色透明」而不是 clear（clear 是透明黑，渐变会带出一条灰边）。
    private static func highlightColors(_ traits: UITraitCollection) -> [CGColor] {
        let base = UIColor.systemBackground.resolvedColor(with: traits)
        return [base.withAlphaComponent(0).cgColor, base.withAlphaComponent(0.6).cgColor, base.withAlphaComponent(0).cgColor]
    }

    private func restart() {
        highlight.removeAnimation(forKey: Self.animationKey)
        guard window != nil, bounds.width > 0, !UIAccessibility.isReduceMotionEnabled else { return }
        let w = bounds.width
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = -w * 0.3
        animation.toValue = w * 1.3
        animation.duration = SkeletonStyle.period
        animation.repeatCount = .infinity
        // 与绝对时间对齐：不同格子里的扫光处于同一相位。
        animation.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: SkeletonStyle.period)
        highlight.add(animation, forKey: Self.animationKey)
    }
}

/// 视频卡片骨架：封面 + 两行标题 + 一行 UP 主，版面与 `VideoCardCell` 一致。
final class SkeletonCardCell: UICollectionViewCell {
    private let cover = ShimmerView()
    private let line1 = ShimmerView()
    private let line2 = ShimmerView()
    private let byline = ShimmerView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.layer.cornerRadius = 14
        cover.layer.cornerCurve = .continuous
        for bar in [line1, line2, byline] { bar.layer.cornerRadius = 4 }
        [cover, line1, line2, byline].forEach { contentView.addSubview($0) }
        isAccessibilityElement = true
        accessibilityLabel = "正在加载"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let coverH = w * MobileCoverAspect.current.heightRatio      // 跟随设置里的封面比例
        cover.frame = CGRect(x: 0, y: 0, width: w, height: coverH)
        var y = coverH + 12
        line1.frame = CGRect(x: 1, y: y, width: w - 2, height: 14); y += 20
        line2.frame = CGRect(x: 1, y: y, width: (w - 2) * 0.62, height: 14); y += 24
        byline.frame = CGRect(x: 1, y: y, width: (w - 2) * 0.4, height: 11)
    }
}
