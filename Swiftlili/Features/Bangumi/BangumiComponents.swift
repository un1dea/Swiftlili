import SwiftUI
import SwiftliliKit

/// 竖版海报卡（2:3）。悬停时海报轻微放大并出现淡阴影，同 Apple TV 的海报交互；
/// 评分在海报右下角，付费角标在左上角，排行名次是海报左下角的大号数字。
struct BangumiPosterCard: View {
    let card: BangumiCard
    var showsRank = false
    var onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 8) {
                poster
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    Text(secondary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
        .accessibilityLabel("\(card.title)，\(secondary)")
    }

    private var secondary: String {
        if showsRank, !card.follow.isEmpty { return card.follow }
        return card.subtitle.isEmpty ? card.follow : card.subtitle
    }

    private var poster: some View {
        // 尺寸由透明占位决定；.fill 的图片自己会撑出比提议更大的尺寸。
        Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { CachedAsyncImage(url: card.cover, maximumPixelSize: 480) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                if !card.badge.isEmpty { BangumiBadge(text: card.badge).padding(6) }
            }
            .overlay(alignment: .bottom) {
                // 底部压暗，让名次和评分在任何海报上都读得清。
                if showsRank || !card.score.isEmpty {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if showsRank, let rank = card.rank {
                    Text("\(rank)")
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .padding(.leading, 8).padding(.bottom, 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !card.score.isEmpty {
                    Text(card.score.replacingOccurrences(of: "分", with: ""))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        .padding(8)
                }
            }
            .scaleEffect(hovering ? 1.035 : 1)
            .shadow(color: .black.opacity(hovering ? 0.28 : 0), radius: 12, y: 6)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hovering)
    }
}

/// 海报角标：大会员（品牌粉）/ 独家 / 其它。
struct BangumiBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).frame(height: 18)
            .background(text.contains("会员") ? Color.biliPink : Color.black.opacity(0.55), in: Capsule())
    }
}

/// 横向货架：标题 + 一排可横向滚动的内容。标题与内容共用同一条左边距。
struct BangumiShelf<Content: View>: View {
    let title: String
    var trailing: (title: String, action: () -> Void)?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 19, weight: .bold))
                Spacer()
                if let trailing {
                    Button(trailing.title, action: trailing.action)
                        .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(.secondary).pointerCursor()
                }
            }
            .padding(.horizontal, BangumiLayout.inset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, BangumiLayout.inset)
                    .padding(.vertical, 6)   // 给悬停放大 / 阴影留空
            }
        }
    }
}

enum BangumiLayout {
    static let inset: CGFloat = 24
    static let posterWidth: CGFloat = 150
}

/// 海报骨架。
struct BangumiPosterSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.12))
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
            RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.12)).frame(height: 11)
            RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.09)).frame(width: 70, height: 9)
        }
    }
}

/// 海报网格（索引 / 排行 / 搜索共用）。列数由宽度决定，海报把整行铺满。
struct BangumiPosterGrid: View {
    let cards: [BangumiCard]
    var showsRank = false
    var skeletonCount = 0
    var onNearEnd: (() -> Void)?
    var onOpen: (BangumiCard) -> Void

    private let columns = [GridItem(.adaptive(minimum: 148, maximum: 220), spacing: 16, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(cards) { card in
                BangumiPosterCard(card: card, showsRank: showsRank) { onOpen(card) }
                    .onAppear { if card.id == cards.last?.id { onNearEnd?() } }
            }
            ForEach(0..<skeletonCount, id: \.self) { _ in BangumiPosterSkeleton() }
        }
        .padding(.horizontal, BangumiLayout.inset)
    }
}


/// 下拉筛选胶囊：图标 + 当前值 + 下拉箭头。已筛选（或作为排序）时用强调色实底，否则是淡灰底。
struct BangumiFilterChip: View {
    let title: String
    let symbol: String
    var active = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 12.5, weight: .medium))
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(active ? Color.white : Color.primary)
        .padding(.horizontal, 12).frame(height: 28)
        .background(active ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
        .contentShape(Capsule())
    }
}


extension View {
    /// 下拉胶囊用的菜单样式：macOS 13+ 用「按钮样式」菜单（保留自绘的胶囊底色），12 上退回无边框样式。
    @ViewBuilder func bangumiChipMenu() -> some View {
        if #available(macOS 13.0, *) {
            self.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        } else {
            self.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }
}
