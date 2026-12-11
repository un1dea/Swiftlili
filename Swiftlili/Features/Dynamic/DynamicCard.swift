import SwiftUI
import AppKit

/// 一条动态的卡片。抽出来给两处共用：
/// - 「动态」页（我关注的 UP 主）
/// - UP 主主页的「动态」标签页（TA 自己的动态）
///
/// 点赞态与点赞数由调用方传入：两个页面模型不同，本地乐观更新各自记账。
struct DynamicCard: View {
    let item: DynamicItem
    let isLiked: Bool
    let likeCount: Int
    let isWorking: Bool
    let onLike: () -> Void
    let onComment: () -> Void
    let onRepost: () -> Void

    @EnvironmentObject private var appState: AppState

    private var systemSelectionTint: Color { Color(nsColor: .controlAccentColor) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { appState.openUser(item.modules.moduleAuthor.mid) } label: {
                CachedAsyncImage(url: secureURL(item.modules.moduleAuthor.face), placeholderSymbol: "person.fill")
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
                .pointerCursor()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Button { appState.openUser(item.modules.moduleAuthor.mid) } label: {
                        Text(item.modules.moduleAuthor.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    .buttonStyle(.plain)
                .pointerCursor()
                    Text(item.modules.moduleAuthor.pubTime)
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.secondaryText)
                }

                if let text = item.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 15))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .tint(systemSelectionTint)
                }

                majorContent(item.modules.moduleDynamic.major)

                if let original = item.orig {
                    forwardedContent(original)
                }

                interactionBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var interactionBar: some View {
        HStack(spacing: 26) {
            Button(action: onLike) {
                Label(Formatters.count(likeCount),
                      systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    .font(.system(size: 12.5))
                    .foregroundStyle(isLiked ? Color.accentColor : AppTheme.secondaryText)
            }
            .buttonStyle(.plain)
                .pointerCursor()
            .disabled(isWorking)
            .help(isLiked ? "取消点赞" : "点赞")

            Button(action: onRepost) {
                Label(Formatters.count(item.forwardCount), systemImage: "arrowshape.turn.up.right")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .buttonStyle(.plain)
                .pointerCursor()
            .disabled(isWorking)
            .help("转发")

            Button(action: onComment) {
                Label(Formatters.count(item.commentCount), systemImage: "text.bubble")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .buttonStyle(.plain)
                .pointerCursor()
            .help("评论")
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func majorContent(_ major: DynamicItem.Modules.Body.Major?) -> some View {
        if let archive = major?.archive {
            archiveView(archive)
        } else {
            let pictures = pictureURLs(major)
            if !pictures.isEmpty {
                pictureGrid(pictures)
            }
            if let title = major?.opus?.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
            }
            if let summary = major?.opus?.summary?.text, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineSpacing(4)
                    .lineLimit(5)
            }
        }
    }

    private func archiveView(_ archive: DynamicItem.Modules.Body.Major.Archive) -> some View {
        Button { appState.openVideo(archive.bvid) } label: {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnail(url: secureURL(archive.cover), cornerRadius: 9)
                        .frame(width: 240)
                    Text(archive.durationText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                        .padding(7)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(archive.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                        .lineSpacing(2)
                    if !archive.desc.isEmpty {
                        Text(archive.desc)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(2)
                            .lineSpacing(2)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 7) {
                        Label(archive.stat.play, systemImage: "play.fill")
                        metadataDot
                        Label(archive.stat.danmaku, systemImage: "text.bubble.fill")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.separator.opacity(0.7), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
                .pointerCursor()
    }

    private func pictureGrid(_ pictures: [URL]) -> some View {
        let visiblePictures = Array(pictures.prefix(9))
        let columnCount = min(3, visiblePictures.count)
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount),
            spacing: 8
        ) {
            ForEach(Array(visiblePictures.enumerated()), id: \.offset) { _, url in
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        CachedAsyncImage(url: url)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(maxWidth: columnCount == 1 ? 260 : 680, alignment: .leading)
    }

    @ViewBuilder
    private func forwardedContent(_ original: DynamicItem.Original) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(AppTheme.separator)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 10) {
                Button { appState.openUser(original.modules.moduleAuthor.mid) } label: {
                    Text("@\(original.modules.moduleAuthor.name)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .pointerCursor()

                if let text = original.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(4)
                }
                majorContent(original.modules.moduleDynamic.major)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadataDot: some View {
        Circle()
            .fill(AppTheme.secondaryText.opacity(0.5))
            .frame(width: 3, height: 3)
    }

    private func pictureURLs(_ major: DynamicItem.Modules.Body.Major?) -> [URL] {
        let values = (major?.draw?.items.map(\.src) ?? []) + (major?.opus?.pics?.map(\.url) ?? [])
        return values.compactMap(secureURL)
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
