import SwiftUI
import AppKit
import SwiftliliKit

/// 一条动态。「动态」页（我关注的 UP 主）和 UP 主主页的「动态」标签页共用。
///
/// 设计要点：
/// - 头像在左，内容在右，一条动态就是一段连续的阅读内容；条与条之间只用一条分隔线，不再套卡片。
/// - 排版用 macOS 的字号体系：正文 14、署名 13 半粗、时间与统计 12。
/// - 互动只放**能用**的两项（点赞、评论），每项的点击区域不小于 28pt 高。
///   转发接口还没核实到，不放一个点了没反应的按钮。
/// - 图片按数量选版式（1 张大图、2/4 张两列、其余三列），不会出现落单的一行。
/// - 视频附件是一张 16:9 封面 + 标题，整块可点。
struct DynamicCard: View {
    let item: DynamicItem
    let isLiked: Bool
    let likeCount: Int
    let isWorking: Bool
    let onLike: () -> Void
    let onComment: () -> Void

    @EnvironmentObject private var appState: AppState

    private var author: DynamicItem.Modules.Author { item.modules.moduleAuthor }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { appState.openUser(author.mid) } label: {
                CachedAsyncImage.avatar(url: secureURL(author.face), pointSize: 40)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(author.name) 的主页")

            VStack(alignment: .leading, spacing: 8) {
                header
                if let text = item.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DynamicAttachments(major: item.modules.moduleDynamic.major)
                if let original = item.orig { forwarded(original) }
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { appState.openUser(author.mid) } label: {
                Text(author.name).font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.plain)
            Text(author.pubTime).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    // MARK: 互动

    private var actions: some View {
        HStack(spacing: 4) {
            actionButton(
                title: Formatters.count(likeCount),
                symbol: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                tint: isLiked ? .accentColor : .secondary,
                help: isLiked ? "取消点赞" : "点赞",
                action: onLike
            )
            .disabled(isWorking)
            actionButton(
                title: Formatters.count(item.commentCount),
                symbol: "text.bubble",
                tint: .secondary,
                help: "查看评论",
                action: onComment
            )
        }
        // 抵消按钮的内边距，让图标与正文左缘对齐。
        .padding(.leading, -8)
        .padding(.top, 2)
    }

    private func actionButton(title: String, symbol: String, tint: Color, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("\(help)，\(title)")
    }

    // MARK: 转发

    private func forwarded(_ original: DynamicItem.Original) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { appState.openUser(original.modules.moduleAuthor.mid) } label: {
                Text("@\(original.modules.moduleAuthor.name)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if let text = original.modules.moduleDynamic.desc?.text, !text.isEmpty {
                Text(text)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DynamicAttachments(major: original.modules.moduleDynamic.major)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}

// MARK: - 附件（视频 / 图片 / 图文摘要）

private struct DynamicAttachments: View {
    let major: DynamicItem.Modules.Body.Major?
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if let archive = major?.archive {
            archiveView(archive)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let title = major?.opus?.title, !title.isEmpty {
                    Text(title).font(.system(size: 14, weight: .semibold))
                }
                if let summary = major?.opus?.summary?.text, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .lineSpacing(3).lineLimit(5)
                }
                let pictures = pictureURLs
                if !pictures.isEmpty { PictureGrid(urls: pictures) }
            }
        }
    }

    private var pictureURLs: [URL] {
        let values = (major?.draw?.items.map(\.src) ?? []) + (major?.opus?.pics?.map(\.url) ?? [])
        return values.compactMap { value in
            let normalized = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
            return URL(string: normalized)
        }
    }

    private func archiveView(_ archive: DynamicItem.Modules.Body.Major.Archive) -> some View {
        Button { appState.openVideo(archive.bvid) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        CachedAsyncImage(url: coverURL(archive.cover), maximumPixelSize: 720, showsStatus: true)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(archive.durationText)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
                            .padding(8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(archive.title)
                    .font(.system(size: 14, weight: .medium))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text("\(archive.stat.play) 播放 · \(archive.stat.danmaku) 弹幕")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 440, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("视频：\(archive.title)")
    }

    private func coverURL(_ value: String) -> URL? {
        URL(string: value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://"))
    }
}

/// 图片宫格。1 张：一张较大的图；2 或 4 张：两列；其余：三列。最多显示 9 张。
/// 点任意一张打开窗口内的图片浏览层（`ImageLightbox`），带上这条动态的**全部**图片，可以左右切换。
private struct PictureGrid: View {
    let urls: [URL]
    @EnvironmentObject private var appState: AppState

    var body: some View {
        let shown = Array(urls.prefix(9))
        let columns = shown.count == 1 ? 1 : (shown.count == 2 || shown.count == 4 ? 2 : 3)
        let maxWidth: CGFloat = columns == 1 ? 360 : (columns == 2 ? 320 : 440)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, url in
                Button {
                    appState.lightbox = LightboxState(urls: urls, index: index)
                } label: {
                    Color.clear
                        .aspectRatio(columns == 1 ? 4.0 / 3.0 : 1, contentMode: .fit)
                        .overlay {
                            CachedAsyncImage(url: url, maximumPixelSize: columns == 1 ? 720 : 480, showsStatus: true)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("查看图片")
                .accessibilityLabel("图片 \(index + 1)，共 \(urls.count) 张，点按查看")
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }
}
