import SwiftUI

/// `ChartList` 首次加载的占位，尺寸跟着 `ChartMetrics`。
struct ChartSkeleton: View {
    let style: ChartStyle
    var poster = false
    /// 列表内容的起点（工具栏 + 固定页头）。
    var topPadding: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width - ChartMetrics.margin * 2, 1)
            VStack(alignment: .leading, spacing: 12) {
                switch style {
                case .feature:
                    let columns = ChartMetrics.featureColumns(width)
                    let item = (width - ChartMetrics.gap * CGFloat(columns - 1)) / CGFloat(columns)
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: VideoGridMetrics.spacing) {
                            ForEach(0..<columns, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 9) {
                                    SkeletonBar(height: (item * 9 / 16).rounded(.up), radius: 10)
                                    SkeletonBar(width: item * 0.6, height: ChartMetrics.reasonHeight, radius: 6)
                                    SkeletonBar(width: item * 0.85, height: 13)
                                }
                                .frame(width: item, height: ChartMetrics.featureHeight(itemWidth: item), alignment: .top)
                            }
                        }
                        .padding(.bottom, VideoGridMetrics.lineSpacing - 12)
                    }
                case .quote:
                    rows(columns: ChartMetrics.quoteColumns(width), height: ChartMetrics.quoteHeight,
                         image: CGSize(width: 171, height: 96), ranked: false)
                case .podium:
                    let height = ChartMetrics.podiumHeight(width)
                    HStack(spacing: ChartMetrics.gap) {
                        SkeletonBar(width: width * 0.66, height: height, radius: 10)
                        VStack(spacing: ChartMetrics.gap) {
                            SkeletonBar(height: (height - ChartMetrics.gap) / 2, radius: 10)
                            SkeletonBar(height: (height - ChartMetrics.gap) / 2, radius: 10)
                        }
                    }
                    rows(columns: ChartMetrics.rowColumns(width), height: ChartMetrics.rowHeight,
                         image: style.thumbnailSize(poster: poster), ranked: true)
                case .music:
                    SkeletonBar(height: ChartMetrics.bannerHeight, radius: 12)
                    rows(columns: ChartMetrics.rowColumns(width), height: ChartMetrics.rowHeight,
                         image: style.thumbnailSize(poster: false), ranked: true)
                case .trend:
                    rows(columns: ChartMetrics.rowColumns(width), height: ChartMetrics.rowHeight,
                         image: style.thumbnailSize(poster: false), ranked: true)
                }
            }
            .padding(.horizontal, ChartMetrics.margin)
            .padding(.top, topPadding + (style == .feature ? VideoGridMetrics.topInset : 8))
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .clipped()
        .ignoresSafeArea(.container, edges: .top)
        .skeletonShimmer()
    }

    private func rows(columns: Int, height: CGFloat, image: CGSize, ranked: Bool) -> some View {
        VStack(spacing: 2) {
            ForEach(0..<10, id: \.self) { _ in
                HStack(spacing: ChartMetrics.gap) {
                    ForEach(0..<columns, id: \.self) { _ in
                        HStack(spacing: 12) {
                            if ranked { SkeletonBar(width: 24, height: 14).padding(.leading, 8) }
                            SkeletonBar(width: image.width, height: image.height, radius: 6)
                            VStack(alignment: .leading, spacing: 9) {
                                SkeletonBar(width: 180, height: 12)
                                SkeletonBar(width: 120, height: 10)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: height)
            }
        }
    }
}
