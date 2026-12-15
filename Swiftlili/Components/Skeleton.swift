import SwiftUI

/// 骨架屏：数据还没回来时，用和真实内容同样版式的灰块占位，代替居中的转圈。
///
/// 做法：占位内容只是一些纯色块（`SkeletonBar` / `SkeletonCircle`）；容器上挂 `.skeletonShimmer()`，
/// 一道高光扫过整个容器，并用占位内容本身做遮罩，所以高光只出现在灰块上。
/// 开了「减少动态效果」就不扫光，只留静态灰块。
extension View {
    func skeletonShimmer() -> some View { modifier(SkeletonShimmer()) }
}

private struct SkeletonShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let period = 1.5

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                            // 相位按绝对时间算：不同位置的骨架屏同步扫光。
                            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                            let band = max(proxy.size.width * 0.35, 160)
                            let travel = proxy.size.width + band
                            // 两端用同色 alpha 0，而不是 .clear（透明黑会在边缘发灰）。
                            LinearGradient(
                                colors: [AppTheme.background.opacity(0), AppTheme.background.opacity(0.65), AppTheme.background.opacity(0)],
                                startPoint: .leading, endPoint: .trailing)
                                .frame(width: band)
                                .offset(x: -band + travel * t)
                        }
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}

struct SkeletonBar: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 5
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.primary.opacity(0.09))
            .frame(width: width, height: height)
    }
}

struct SkeletonCircle: View {
    var size: CGFloat
    var body: some View { Circle().fill(Color.primary.opacity(0.09)).frame(width: size, height: size) }
}

/// 视频卡片网格 / 单列行的骨架屏，版式与 `VideoGridLayout` 一致（列数、间距、封面比例）。
struct VideoGridSkeleton: View {
    var rows = false
    /// 网格页头（搜索框、分区条等）占的高度：骨架从它下面开始。
    var headerInset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            Group {
                if rows { rowList(width: proxy.size.width, height: proxy.size.height) }
                else { cardGrid(width: proxy.size.width, height: proxy.size.height) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }

    private func cardGrid(width: CGFloat, height: CGFloat) -> some View {
        let available = max(width - VideoGridMetrics.horizontalInset * 2, 1)
        let gap = VideoGridMetrics.spacing
        let columns = max(1, Int(((available + gap) / (VideoGridMetrics.minItemWidth + gap)).rounded(.down)))
        let itemWidth = max(floor((available - gap * CGFloat(columns - 1)) / CGFloat(columns)), 1)
        let coverHeight = ceil(itemWidth * 9 / 16)
        let itemHeight = coverHeight + VideoGridMetrics.textBlockHeight
        let rowCount = max(1, Int(ceil((height - headerInset) / (itemHeight + VideoGridMetrics.lineSpacing))))
        return VStack(alignment: .leading, spacing: VideoGridMetrics.lineSpacing) {
            ForEach(0..<rowCount, id: \.self) { _ in
                HStack(alignment: .top, spacing: gap) {
                    ForEach(0..<columns, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: itemWidth, height: coverHeight, radius: VideoGridMetrics.thumbnailRadius)
                            SkeletonBar(width: itemWidth * 0.92, height: 13)
                            SkeletonBar(width: itemWidth * 0.62, height: 13)
                            SkeletonBar(width: itemWidth * 0.45, height: 10)
                        }
                        .frame(width: itemWidth, height: itemHeight, alignment: .topLeading)
                    }
                }
            }
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.top, VideoGridMetrics.topInset + headerInset)
    }

    private func rowList(width: CGFloat, height: CGFloat) -> some View {
        let count = max(1, Int(ceil(height / (VideoRowMetrics.height + VideoRowMetrics.gap))))
        return VStack(spacing: VideoRowMetrics.gap) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonBar(width: VideoRowMetrics.coverWidth, height: VideoRowMetrics.coverWidth * 9 / 16, radius: 8)
                    VStack(alignment: .leading, spacing: 7) {
                        SkeletonBar(height: 12)
                        SkeletonBar(width: 90, height: 12)
                        SkeletonBar(width: 60, height: 10)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: VideoRowMetrics.height, alignment: .top)
            }
        }
        .padding(.horizontal, VideoRowMetrics.inset)
        .padding(.top, VideoRowMetrics.topInset)
    }
}

/// 动态时间线（680pt 阅读列）的骨架屏：头像 + 名字 + 几行正文 + 配图。
struct TimelineSkeleton: View {
    var columnWidth: CGFloat = 680
    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { _ in card.padding(.vertical, 14) }
            }
            .frame(width: min(columnWidth, proxy.size.width - 32), alignment: .leading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .padding(.top, 12)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }

    private var card: some View { TimelineSkeletonCard() }
}

/// 一条动态的骨架卡片（翻页时追加在时间线末尾）。
struct TimelineSkeletonCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SkeletonCircle(size: 44)
            VStack(alignment: .leading, spacing: 9) {
                SkeletonBar(width: 120, height: 13)
                SkeletonBar(width: 70, height: 10)
                SkeletonBar(height: 12)
                SkeletonBar(width: 360, height: 12)
                SkeletonBar(width: 240, height: 12)
                SkeletonBar(height: 150, radius: 10).padding(.top, 4)
            }
        }
    }
}

/// 评论列表的骨架屏。
struct CommentsSkeleton: View {
    var rows = 6
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonCircle(size: 36)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 100, height: 11)
                        SkeletonBar(height: 12)
                        SkeletonBar(width: 200, height: 12)
                        SkeletonBar(width: 70, height: 10)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// UP 主 / 关注列表的行骨架屏：头像 + 名字 + 签名。
struct UserRowsSkeleton: View {
    var rows = 6
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 14) {
                    SkeletonCircle(size: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 130, height: 13)
                        SkeletonBar(width: 260, height: 11)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// UP 主主页资料块的骨架屏。
struct ProfileHeaderSkeleton: View {
    var body: some View {
        HStack(spacing: 16) {
            SkeletonCircle(size: 72)
            VStack(alignment: .leading, spacing: 9) {
                SkeletonBar(width: 150, height: 16)
                SkeletonBar(width: 280, height: 11)
                SkeletonBar(width: 180, height: 11)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .skeletonShimmer()
    }
}
