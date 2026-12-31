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

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            // 扫光 = 灰块自己变淡 60%，与 UIKit 的 `ShimmerView` 同一强度。
            // 不能把高光盖在上面再用灰块做蒙版：灰块只有 8% 不透明，高光会跟着淡到看不见。
            content.mask {
                TimelineView(.animation) { context in
                    GeometryReader { proxy in
                        let t = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: SkeletonStyle.period) / SkeletonStyle.period
                        let w = proxy.size.width
                        let start = t * 1.6 - 0.6
                        LinearGradient(colors: [.black, .black.opacity(0.4), .black],
                                       startPoint: .init(x: start, y: 0.5), endPoint: .init(x: start + 0.6, y: 0.5))
                            .frame(width: w, height: proxy.size.height)
                    }
                }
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

/// 一行文字的骨架：占的高度就是这个字体真实一行的高度，灰条居中，换成真实文字时不会上下错位，也跟着系统字号变。
struct SkeletonLine: View {
    let font: Font
    /// nil = 撑满。
    var width: CGFloat?

    init(_ font: Font, width: CGFloat? = nil) { self.font = font; self.width = width }

    var body: some View {
        Text("集").font(font).lineLimit(1).hidden()
            .frame(minWidth: width, maxWidth: width ?? .infinity, alignment: .leading)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)).padding(.vertical, 3)
            }
            .accessibilityHidden(true)
    }
}

/// 相关推荐：与 `RelatedRow` 一致。
struct RelatedSkeleton: View {
    var count = 6
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonBar(width: 150, height: 84, radius: 8)
                    VStack(alignment: .leading, spacing: 4) {
                        VStack(alignment: .leading, spacing: 0) {
                            SkeletonLine(.subheadline)
                            SkeletonLine(.subheadline, width: 110)
                        }
                        SkeletonLine(.caption, width: 80)
                        SkeletonLine(.caption2, width: 120)
                    }
                }
                .frame(height: 84, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skeleton()
    }
}

/// 评论列表：头像 + 昵称 + 正文 +（部分）回复框 + 底部操作行。间距与 `CommentRowView` 一一对应，换成真实内容时不跳。
struct CommentsSkeleton: View {
    var count = 8
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonCircle(size: 36)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonLine(.footnote, width: 90)
                        VStack(alignment: .leading, spacing: 0) {
                            SkeletonLine(.subheadline)
                            if index % 2 == 0 { SkeletonLine(.subheadline, width: 180) }
                        }
                        HStack(spacing: 16) {
                            SkeletonLine(.caption, width: 70)
                            Spacer()
                            SkeletonLine(.caption, width: 40)
                            SkeletonLine(.caption, width: 34)
                        }
                        if index % 3 == 0 {
                            HStack(alignment: .top, spacing: 8) {
                                SkeletonCircle(size: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    SkeletonLine(.caption, width: 70)
                                    SkeletonLine(.footnote, width: 200)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 64)
            }
        }
        .skeleton()
    }
}

/// 关注页窄屏的头像条：圆头像 + 名字，尺寸与 `FollowingHub.stripItem` 一致。
struct UserStripSkeleton: View {
    var count = 6
    var body: some View {
        HStack(spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(spacing: 5) {
                    SkeletonCircle(size: 52).padding(2)
                    SkeletonLine(.caption2, width: 40).frame(width: 60)
                }
            }
        }
        .fixedSize()
        .skeleton()
    }
}

/// 关注页宽屏的左栏：圆头像 + 名字，尺寸与 `FollowingHub.sidebarRow` 一致。
struct UserColumnSkeleton: View {
    var count = 24
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                HStack(spacing: 12) {
                    SkeletonCircle(size: 40)
                    SkeletonLine(.body, width: index % 2 == 0 ? 110 : 80)
                }
                .frame(height: 56)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.top, 2)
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
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    SkeletonLine(isPad ? .headline : .subheadline)
                    SkeletonLine(isPad ? .headline : .subheadline, width: 130)
                }
                SkeletonLine(.caption, width: 110)
                SkeletonLine(.caption, width: 90)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var post: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SkeletonCircle(size: isPad ? 44 : 38)
                VStack(alignment: .leading, spacing: 2) {
                    SkeletonLine(.subheadline, width: 100)
                    SkeletonLine(.caption, width: 60)
                }
                Spacer()
            }
            SkeletonLine(isPad ? .body : .subheadline, width: 240)
            // 视频投稿：iPad 封面在左、标题在右，手机上下排。
            if isPad {
                HStack(alignment: .top, spacing: 14) {
                    SkeletonBar(width: 300, height: 300 * 9 / 16, radius: 10)
                    postInfo
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08))
                        .aspectRatio(16 / 9, contentMode: .fit)
                    postInfo
                }
            }
            HStack(spacing: 24) {
                ForEach(0..<3, id: \.self) { _ in SkeletonLine(.caption, width: 48).frame(height: 28) }
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var postInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            // iPad 右侧剩多少宽就用多少：写死宽度会把整行撑出屏幕。
            SkeletonLine(isPad ? .headline : .subheadline, width: isPad ? nil : 260)
            SkeletonLine(.caption, width: 130)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// UP 主搜索结果：卡片，与 `SearchUserCard` 一致；宽屏同样分栏。
struct UserRowsSkeleton: View {
    var count = 24
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 12) {
                    SkeletonCircle(size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        SkeletonLine(.headline, width: 120)
                        SkeletonLine(.caption, width: 100)
                        SkeletonLine(.caption, width: 190)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .skeleton()
    }
}

/// 「我的关注」「我的粉丝」的一行。
struct MemberRowSkeleton: View {
    var body: some View {
        HStack(spacing: 12) {
            SkeletonCircle(size: 48)
            VStack(alignment: .leading, spacing: 3) {
                SkeletonLine(.body, width: 110)
                SkeletonLine(.caption, width: 170)
            }
            Spacer(minLength: 0)
            SkeletonBar(width: 60, height: 30, radius: 15)
        }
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
        // 灰条居中在真实文字的那一行上。
        for (bar, line) in zip([line1, line2, byline], VideoCardCell.textLines) {
            let height = (line.height * 0.72).rounded()
            bar.frame = CGRect(x: 1, y: coverH + line.midY - height / 2, width: (w - 2) * line.width, height: height)
        }
    }
}

#if DEBUG
/// 调试：`-debugSlowLoad 秒数` 让登录恢复、关注名单、评论和图片都晚到，好看清骨架屏。
enum DebugSlowLoad {
    static let seconds: Double = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-debugSlowLoad"), args.indices.contains(i + 1) else { return 0 }
        return Double(args[i + 1]) ?? 0
    }()
    static func wait() async { if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) } }
}
#endif
