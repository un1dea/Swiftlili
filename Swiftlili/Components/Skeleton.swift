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
                        // 每条灰条居中在真实文字的那一行上：两行标题 + 一行 UP 主。
                        VStack(alignment: .leading, spacing: 0) {
                            SkeletonBar(width: itemWidth, height: coverHeight, radius: VideoGridMetrics.thumbnailRadius)
                                .padding(.bottom, 10)
                            SkeletonBar(width: itemWidth * 0.92, height: 12).frame(height: 17)
                            SkeletonBar(width: itemWidth * 0.62, height: 12).frame(height: 17).padding(.bottom, 3)
                            SkeletonBar(width: itemWidth * 0.45, height: 10).frame(height: 16)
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
        // 真实的行在单元格里四周各有 8pt 内边距。
        .padding(.horizontal, VideoRowMetrics.inset + 8)
        .padding(.top, VideoRowMetrics.topInset + 8)
    }
}

/// 动态时间线（640pt 阅读列）的骨架屏：头像 + 名字 + 几行正文 + 配图。
struct TimelineSkeleton: View {
    var columnWidth: CGFloat = 640
    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { _ in
                    TimelineSkeletonCard().padding(.vertical, 18)
                    Divider()
                }
            }
            .frame(width: min(columnWidth, proxy.size.width - 48), alignment: .leading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// 一条动态的骨架（翻页时追加在时间线末尾）。和 `DynamicCard` 同一套位置。
struct TimelineSkeletonCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SkeletonCircle(size: 44)
            VStack(alignment: .leading, spacing: 11) {
                SkeletonBar(width: 160, height: 13).padding(.top, 4)
                SkeletonBar(height: 12)
                Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.09)))
                SkeletonBar(width: 260, height: 14)
                HStack(spacing: 36) { ForEach(0..<3, id: \.self) { _ in SkeletonBar(width: 40, height: 14) } }
                    .padding(.vertical, 7)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 评论列表的骨架屏。
struct CommentsSkeleton: View {
    /// 多出来的裁掉，窗口再高也铺得满。
    var rows = 16
    /// 接在列表末尾时按内容高度排。
    var fillsHeight = true
    var body: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                HStack(alignment: .top, spacing: 10) {
                    SkeletonCircle(size: 30)
                    VStack(alignment: .leading, spacing: 9) {
                        SkeletonBar(width: 90, height: 10)
                        SkeletonBar(height: 11)
                        SkeletonBar(width: index % 2 == 0 ? 170 : 110, height: 11)
                        HStack { SkeletonBar(width: 80, height: 9); Spacer(minLength: 0); SkeletonBar(width: 30, height: 9) }
                    }
                    .padding(.top, 3)
                }
                .padding(.vertical, 11)
            }
        }
        .padding(.horizontal, 14)
        return Group {
            if fillsHeight {
                content.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// UP 主搜索结果的骨架屏，版式同 `SearchUserRowView`（左边资料，右边最近投稿）。
struct UserRowsSkeleton: View {
    var rows = 8
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(alignment: .top, spacing: 12) {
                    SkeletonCircle(size: 56)
                    VStack(alignment: .leading, spacing: 10) {
                        SkeletonBar(width: 130, height: 14)
                        SkeletonBar(width: 110, height: 10)
                        SkeletonBar(width: 200, height: 10)
                    }
                    .padding(.top, 4)
                    Spacer(minLength: 12)
                    ForEach(0..<3, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: 200, height: 113, radius: 8)
                            SkeletonBar(width: 180, height: 10)
                        }
                        .frame(width: 200, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: SearchUserRowView.height(videoWidth: 200), alignment: .center)
                .overlay(alignment: .bottom) { Divider().padding(.leading, 80) }
            }
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset - 12)
        .skeletonShimmer()
        .allowsHitTesting(false)
        .clipped()
    }
}

/// UP 主主页资料块的骨架屏。
struct ProfileHeaderSkeleton: View {
    /// 自己的主页没有关注按钮。
    var showsFollow = false
    var body: some View {
        HStack(spacing: 16) {
            SkeletonCircle(size: 60)
            VStack(alignment: .leading, spacing: 6) {
                SkeletonBar(width: 150, height: 17).frame(height: 24)
                SkeletonBar(width: 280, height: 11).frame(height: 16)
                SkeletonBar(width: 180, height: 11).frame(height: 16)
            }
            Spacer(minLength: 12)
            if showsFollow { SkeletonBar(width: 112, height: 36, radius: ControlCorner.radius(36)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skeletonShimmer()
    }
}

// MARK: - 视频页 / 直播间

/// 视频页信息区的骨架屏：标题、数据、UP 主、互动按钮、简介、TA 的更多视频。行高与真实内容一致，换上内容时不跳。
struct VideoInfoSkeleton: View {
    let columnWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SkeletonBar(width: min(columnWidth * 0.6, 520), height: 18).frame(height: 24)
            if columnWidth >= VideoDetailView.singleRowWidth {
                HStack(spacing: 12) { owner; Spacer(minLength: 8); actions(fillsWidth: false) }
            } else {
                VStack(alignment: .leading, spacing: 12) { owner; actions(fillsWidth: true) }
            }
            // 数据一行 + 简介两行
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBar(width: 210, height: 11).frame(height: 16)
                VStack(alignment: .leading, spacing: 4) {
                    SkeletonBar(height: 11).frame(height: 16)
                    SkeletonBar(width: columnWidth * 0.7, height: 11).frame(height: 16)
                }
            }
            CreatorVideosSkeleton(width: columnWidth).padding(.top, 8)
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }

    private var owner: some View {
        HStack(spacing: 10) {
            SkeletonCircle(size: 40)
            VStack(alignment: .leading, spacing: 7) {
                SkeletonBar(width: 96, height: 13)
                SkeletonBar(width: 130, height: 10)
            }
        }
    }

    private func actions(fillsWidth: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(Array([74, 72, 72, 32].enumerated()), id: \.offset) { _, width in
                SkeletonBar(width: fillsWidth && width != 32 ? nil : CGFloat(width), height: VideoActionItem.height, radius: VideoActionItem.height / 2)
            }
        }
    }
}

/// 视频页下方「TA 的更多视频」的骨架（不带扫光，由外层加）。
struct CreatorVideosSkeleton: View {
    let width: CGFloat

    var body: some View {
        let columns = CreatorVideosSection.columnCount(width: width), gap = CreatorVideosSection.spacing
        let itemWidth = max((width - gap * CGFloat(columns - 1)) / CGFloat(columns), 1)
        VStack(alignment: .leading, spacing: 12) {
            SkeletonBar(width: 150, height: 13).frame(height: 18)
            ForEach(0..<2, id: \.self) { _ in
                HStack(spacing: gap) {
                    ForEach(0..<columns, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: itemWidth, height: itemWidth * 9 / 16, radius: 8)
                            SkeletonBar(width: itemWidth * 0.9, height: 12)
                            SkeletonBar(width: itemWidth * 0.5, height: 10)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }
}

/// 直播间信息区的骨架屏：标题、状态标签、主播。
struct LiveInfoSkeleton: View {
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SkeletonBar(width: min(width * 0.5, 460), height: 21).frame(height: 29).padding(.top, 20)
            HStack(spacing: 8) {
                SkeletonBar(width: 58, height: 20, radius: 10)
                SkeletonBar(width: 110, height: 20, radius: 10)
                SkeletonBar(width: 80, height: 12)
            }
            .padding(.top, 12)
            HStack(spacing: 13) {
                SkeletonCircle(size: 44)
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBar(width: 110, height: 14)
                    SkeletonBar(width: 70, height: 10)
                }
            }
            .padding(.top, 18)
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

// MARK: - 关注 / 粉丝

/// 关注页的骨架屏：左栏 UP 主列表 + 右侧页头和投稿网格。
struct FollowingsSkeleton: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // 下面多出的 10pt 是表格 `.inset` 样式自带的上边距。
                SkeletonBar(height: 32, radius: 8).padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 18)
                ForEach(0..<16, id: \.self) { FollowingRowSkeleton(index: $0) }
            }
            .frame(width: 232)
            // 最小高度给 0：行数多于窗口高度时从底部裁掉，而不是把整页撑高、顶进工具栏。
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .skeletonShimmer()
            Divider().ignoresSafeArea(.container, edges: .top)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        SkeletonBar(width: 120, height: 14)
                        SkeletonBar(width: 220, height: 10)
                    }
                    Spacer(minLength: 12)
                    SkeletonBar(width: 180, height: 28, radius: ControlCorner.radius(28))
                    SkeletonBar(width: 76, height: 28, radius: 14)
                }
                .frame(height: 36)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .skeletonShimmer()
                VideoGridSkeleton()
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// 关注页左栏的一行（不带扫光）。
struct FollowingRowSkeleton: View {
    var index = 0
    var body: some View {
        HStack(spacing: 10) {
            SkeletonCircle(size: 32)
            SkeletonBar(width: [104, 76, 124, 90][index % 4], height: 12)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48, alignment: .leading)
    }
}

/// 粉丝列表的骨架屏，列数与 `FansList` 一致。
struct FansSkeleton: View {
    var body: some View {
        GeometryReader { proxy in
            let available = max(proxy.size.width - 28, 1)
            let columns = max(1, Int((available + 12) / 312))
            let width = max((available - 12 * CGFloat(columns - 1)) / CGFloat(columns), 1)
            VStack(alignment: .leading, spacing: 4) {
                SkeletonBar(width: 90, height: 11).padding(.leading, 10).frame(height: 30)
                ForEach(0..<max(1, Int(ceil(proxy.size.height / 68))), id: \.self) { _ in
                    HStack(spacing: 12) {
                        ForEach(0..<columns, id: \.self) { _ in
                            HStack(spacing: 12) {
                                SkeletonCircle(size: 44)
                                VStack(alignment: .leading, spacing: 8) {
                                    SkeletonBar(width: 100, height: 12)
                                    SkeletonBar(width: 150, height: 10)
                                }
                                Spacer(minLength: 0)
                                SkeletonBar(width: 56, height: 26, radius: 13)
                            }
                            .padding(.horizontal, 10)
                            .frame(width: width, height: 64)
                        }
                    }
                }
            }
            .padding(.top, 4).padding(.horizontal, 14)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// 个人中心恢复登录时的骨架屏：资料块 + 投稿网格，版式同 `UserView`。
struct UserPageSkeleton: View {
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                ProfileHeaderSkeleton()
                SkeletonBar(width: 180, height: 28, radius: ControlCorner.radius(28)).skeletonShimmer()
            }
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 12)
            Divider().opacity(0.6)
            VideoGridSkeleton()
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 番剧

/// 一排横向卡片（海报或分集）：标题行 + 卡片，位置同 `BangumiDiscoverList`。
private struct BangumiShelfSkeleton: View {
    var episodes = false

    var body: some View {
        let size = episodes ? CGSize(width: BangumiEpisodeCardView.width, height: BangumiEpisodeCardView.height)
            : CGSize(width: BangumiLayout.posterWidth, height: BangumiLayout.posterWidth * 1.5)
        VStack(alignment: .leading, spacing: 0) {
            SkeletonBar(width: 110, height: 18).frame(height: 24).padding(.bottom, 10)
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<16, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        SkeletonBar(width: size.width, height: size.height, radius: episodes ? 12 : 10)
                        if !episodes {
                            SkeletonBar(width: size.width * 0.9, height: 11)
                            SkeletonBar(width: size.width * 0.5, height: 9)
                        }
                    }
                }
            }
        }
        .padding(.leading, BangumiLayout.inset)
        .frame(height: episodes ? 34 + size.height + 30 : 34 + size.height + BangumiPosterLayout.textBlockHeight + 30, alignment: .top)
    }
}

/// 番剧发现页的骨架屏：通栏主视觉 + 海报架。
struct BangumiDiscoverSkeleton: View {
    let heroHeight: CGFloat

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 30) {
                Rectangle().fill(Color.primary.opacity(0.07))
                    .frame(height: heroHeight)
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 14) {
                            SkeletonBar(width: 300, height: 30, radius: 8)
                            SkeletonBar(width: 220, height: 12)
                            HStack(spacing: 10) {
                                SkeletonBar(width: 116, height: 34, radius: 17)
                                SkeletonBar(width: 76, height: 34, radius: 17)
                            }
                        }
                        .padding(.leading, BangumiLayout.inset).padding(.bottom, 28)
                    }
                VStack(alignment: .leading, spacing: 0) {
                    BangumiShelfSkeleton()
                    BangumiShelfSkeleton()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}

/// 番剧详情页的骨架屏：固定深色的头部 + 分集架 + 系列作品。
struct BangumiDetailSkeleton: View {
    let topInset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 30) {
                header
                    .frame(width: proxy.size.width, height: topInset + 372, alignment: .bottom)
                    .skeletonShimmer()
                    .background(Color(white: 0.11))
                    .environment(\.colorScheme, .dark)
                VStack(alignment: .leading, spacing: 0) {
                    BangumiShelfSkeleton(episodes: true)
                    BangumiShelfSkeleton()
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .skeletonShimmer()
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .allowsHitTesting(false)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBar(width: 118, height: 22, radius: 11)
                SkeletonBar(width: 320, height: 34, radius: 8).padding(.vertical, 4)
                SkeletonBar(width: 200, height: 12)
                HStack(spacing: 10) {
                    SkeletonBar(width: 138, height: 36, radius: 18)
                    ForEach(0..<3, id: \.self) { _ in SkeletonCircle(size: 36) }
                }
                .padding(.vertical, 4)
                SkeletonBar(height: 12)
                SkeletonBar(height: 12)
                SkeletonBar(width: 280, height: 12)
                SkeletonBar(width: 160, height: 11)
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 0)
            SkeletonBar(width: 240, height: 320, radius: 12)
        }
        .padding(.horizontal, BangumiLayout.inset + 8)
        .padding(.bottom, 32)
    }
}

/// 排行 / 时间表的骨架屏，栏数和行高与 `BangumiRowGrid` 一致。
struct BangumiRowsSkeleton: View {
    var imageSize: CGSize
    /// 列表内容的起点（工具栏 + 固定页头）。
    var topPadding: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let available = max(proxy.size.width - 32, 1)
            let columns = max(1, Int(available / 400))
            let rowHeight = imageSize.height + 20
            VStack(spacing: 4) {
                ForEach(0..<max(1, Int(ceil(proxy.size.height / (rowHeight + 4)))), id: \.self) { _ in
                    HStack(spacing: 0) {
                        ForEach(0..<columns, id: \.self) { _ in
                            HStack(spacing: 12) {
                                SkeletonBar(width: 24, height: 16).frame(width: 44)
                                SkeletonBar(width: imageSize.width, height: imageSize.height, radius: 6)
                                VStack(alignment: .leading, spacing: 9) {
                                    SkeletonBar(width: 150, height: 13)
                                    SkeletonBar(width: 100, height: 10)
                                }
                                Spacer(minLength: 0)
                                SkeletonBar(width: 38, height: 11).padding(.trailing, 14)
                            }
                            .padding(.horizontal, 8)
                            .frame(width: available / CGFloat(columns), height: rowHeight)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, topPadding + 8)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .skeletonShimmer()
        .allowsHitTesting(false)
    }
}
