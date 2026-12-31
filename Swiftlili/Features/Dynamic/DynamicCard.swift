import SwiftUI
import AppKit
import SwiftliliKit

/// 动态阅读流的表面。正文直接排在页面上；只有被转发的原动态装进一张卡片。内容层，不用玻璃。
private enum DynamicSurface {
    /// 转发卡片的底。
    static let card = color(light: .white, dark: NSColor(white: 1, alpha: 0.06))
    /// 商品、提示这类小块的底。
    static let fill = color(light: NSColor(white: 0, alpha: 0.042), dark: NSColor(white: 1, alpha: 0.07))
    static let border = color(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.1))
    static let shadow = color(light: NSColor(white: 0, alpha: 0.13), dark: NSColor(white: 0, alpha: 0.45))
    static let mediaRadius: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let cardInset: CGFloat = 14

    private static func color(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

private extension View {
    /// 浮起一层：投影画在底下的形状上，不对内容本身做离屏模糊。
    func dynamicLift(_ radius: CGFloat, fill: Color = DynamicSurface.fill) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill)
            .shadow(color: DynamicSurface.shadow, radius: 9, y: 4))
    }

    /// 商品、提示：一块浅底。
    func dynamicBlock(padding: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DynamicSurface.fill, in: shape)
            .contentShape(shape)
    }
}

private func secureURL(_ value: String) -> URL? {
    guard !value.isEmpty else { return nil }
    return URL(string: value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://"))
}

/// 一条动态。「动态」页（我关注的 UP 主）和 UP 主主页的「动态」标签页共用。
///
/// 版式是阅读流：头像单独一栏，署名、正文、附件、互动依次排在右栏；条与条之间一条分隔线（`TimelineList` 画）。
/// 封面和图片撑满右栏；被转发的原动态整个装进一张卡片，封面贴着卡片两边。
/// 字号：正文 15、署名 14 半粗、时间 12、附件标题 16。
struct DynamicCard: View {
    let item: DynamicItem
    let isLiked: Bool
    let likeCount: Int
    let isWorking: Bool
    let onLike: () -> Void
    let onComment: () -> Void
    let onForward: () -> Void
    let forwardCount: Int

    @EnvironmentObject private var appState: AppState

    private var author: DynamicItem.Modules.Author { item.modules.moduleAuthor }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            avatar(author, size: 44)
            VStack(alignment: .leading, spacing: 11) {
                header
                DynamicContent(content: item.modules.moduleDynamic, textSize: 15, inCard: false,
                               article: item.type == "DYNAMIC_TYPE_ARTICLE" ? .opus(item.id) : nil)
                if let original = item.orig { forwarded(original) }
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 投影要画在本条的范围里。
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            nameButton(author, size: 14)
            Text([author.pubTime, kind].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.top, 2)
    }

    private func nameButton(_ author: DynamicItem.Modules.Author, size: CGFloat) -> some View {
        Button { appState.openUser(author.mid) } label: {
            Text(author.name).font(.system(size: size, weight: .semibold)).lineLimit(1)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func avatar(_ author: DynamicItem.Modules.Author, size: CGFloat) -> some View {
        Button { appState.openUser(author.mid) } label: {
            CachedAsyncImage.avatar(url: secureURL(author.face), pointSize: size)
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(DynamicSurface.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .accessibilityLabel("\(author.name) 的主页")
    }

    private var kind: String {
        switch item.type {
        case "DYNAMIC_TYPE_AV": return "投稿了视频"
        case "DYNAMIC_TYPE_DRAW": return "分享图片"
        case "DYNAMIC_TYPE_ARTICLE": return "发布了专栏"
        case "DYNAMIC_TYPE_FORWARD": return "转发动态"
        case "DYNAMIC_TYPE_LIVE_RCMD", "DYNAMIC_TYPE_LIVE": return "直播"
        case "DYNAMIC_TYPE_PGC", "DYNAMIC_TYPE_PGC_UNION": return "更新了番剧"
        case "DYNAMIC_TYPE_MUSIC": return "发布了音乐"
        case "DYNAMIC_TYPE_UGC_SEASON": return "更新了合集"
        case "DYNAMIC_TYPE_COURSES_SEASON": return "发布了课程"
        default: return ""
        }
    }

    // MARK: 互动

    private var actions: some View {
        HStack(spacing: 36) {
            DynamicAction(asset: isLiked ? "IconActionLikeFill" : "IconActionLike",
                          title: likeCount > 0 ? Formatters.count(likeCount) : "点赞",
                          active: isLiked, help: isLiked ? "取消点赞" : "点赞", action: onLike)
                .disabled(isWorking)
            DynamicAction(asset: "IconActionComment",
                          title: item.commentCount > 0 ? Formatters.count(item.commentCount) : "评论",
                          active: false, help: "查看评论", action: onComment)
            DynamicAction(asset: "IconActionShare", title: forwardCount > 0 ? Formatters.count(forwardCount) : "转发",
                          active: false, help: "转发动态", action: onForward)
        }
        // 抵消按钮的内边距，让图标和正文左缘对齐。
        .padding(.leading, -DynamicAction.inset)
    }

    // MARK: 转发

    private func forwarded(_ original: DynamicItem.Original) -> some View {
        let author = original.modules.moduleAuthor
        let shape = RoundedRectangle(cornerRadius: DynamicSurface.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            if !author.name.isEmpty {
                HStack(spacing: 8) {
                    avatar(author, size: 24)
                    nameButton(author, size: 13)
                }
                .padding(.horizontal, DynamicSurface.cardInset)
            }
            DynamicContent(content: original.modules.moduleDynamic, textSize: 14, inCard: true,
                           article: original.type == "DYNAMIC_TYPE_ARTICLE" ? original.id.map { .opus($0) } : nil)
        }
        .padding(.vertical, DynamicSurface.cardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .dynamicLift(DynamicSurface.cardRadius, fill: DynamicSurface.card)
        .overlay(shape.strokeBorder(DynamicSurface.border, lineWidth: 0.5).allowsHitTesting(false))
    }
}

/// 点赞 / 评论 / 转发：图标和视频页同一套，不带底色，悬停时才出现。
private struct DynamicAction: View {
    static let inset: CGFloat = 8
    let asset: String
    let title: String
    let active: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(asset).renderingMode(.template).resizable().scaledToFit().frame(width: 17, height: 17)
                Text(title).font(.system(size: 13, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .padding(.horizontal, Self.inset)
            .frame(height: 28)
            .background(hovering ? DynamicSurface.fill : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("\(help)，\(title)")
    }
}

/// 正文、附件和商品；本条和被转发的原动态共用。在转发卡片里（`inCard`）文字和图片留边，封面贴边。
private struct DynamicContent: View {
    let content: DynamicItem.Modules.Body
    let textSize: CGFloat
    let inCard: Bool
    /// 专栏动态：标题和摘要点开进阅读页。
    var article: ArticleRef?

    private var inset: CGFloat { inCard ? DynamicSurface.cardInset : 0 }

    var body: some View {
        if let desc = content.desc, !desc.text.isEmpty {
            EmoteText(message: desc.text, emotes: desc.emotes, pointSize: textSize)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, inset)
        }
        DynamicAttachments(major: content.major, textSize: textSize, inCard: inCard, article: article)
        if let additional = content.additional, !additional.goods.isEmpty {
            GoodsList(additional: additional).padding(.horizontal, inset)
        }
    }
}

// MARK: - 附件（视频 / 图片 / 图文摘要）

private struct DynamicAttachments: View {
    let major: DynamicItem.Modules.Body.Major?
    let textSize: CGFloat
    let inCard: Bool
    var article: ArticleRef?
    @EnvironmentObject private var appState: AppState

    private var inset: CGFloat { inCard ? DynamicSurface.cardInset : 0 }

    var body: some View {
        if let archive = major?.archive {
            mediaTile(cover: archive.cover, title: archive.title, summary: archive.desc == "-" ? "" : archive.desc,
                      label: "视频", action: { appState.openVideo(archive.bvid, cover: secureURL(archive.cover)) }) {
                HStack(spacing: 8) {
                    stat(Image(systemName: "play.fill"), archive.stat.play)
                    stat(Image("IconDanmaku"), archive.stat.danmaku)
                    Spacer(minLength: 0)
                    Text(archive.durationText)
                }
            }
        } else if let live = major?.live ?? major?.liveRecommendation?.live {
            let roomID = live.roomID.flatMap { $0 > 0 ? $0 : nil }
            mediaTile(cover: live.cover, title: live.title.isEmpty ? "直播间" : live.title,
                      summary: [live.area, live.viewers].filter { !$0.isEmpty }.joined(separator: " · "),
                      label: "直播", badge: live.status == 0 ? "直播已结束" : "直播中", badgeIsAccent: live.status != 0,
                      action: roomID.map { id in { appState.openLiveRoom(id) } }) { EmptyView() }
        } else if let link = major?.link {
            mediaTile(cover: link.cover, title: link.title, summary: link.summary, label: "链接",
                      badge: link.badge, action: open(link)) { EmptyView() }
        } else if let missing = major?.missing {
            notice(missing.tips)
        } else if major?.type == "MAJOR_TYPE_LIVE" || major?.type == "MAJOR_TYPE_LIVE_RCMD" {
            notice("直播信息暂不可用")
        } else {
            if let article {
                Button { appState.openArticle(article) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        opusText
                        Text("阅读全文").font(.system(size: textSize - 1, weight: .medium))
                            .foregroundStyle(Color.accentColor).padding(.horizontal, inset)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
            } else {
                opusText
            }
            let pictures = pictureURLs
            if !pictures.isEmpty { PictureGrid(urls: pictures).padding(.horizontal, inset) }
        }
    }

    @ViewBuilder private var opusText: some View {
        if let title = major?.opus?.title, !title.isEmpty {
            Text(title).font(.system(size: textSize + 3, weight: .semibold))
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, inset)
        }
        if let summary = major?.opus?.summary, !summary.text.isEmpty {
            EmoteText(message: summary.text, emotes: summary.emotes, pointSize: textSize)
                .lineSpacing(4).lineLimit(6)
                .padding(.horizontal, inset)
        }
    }

    private var pictureURLs: [URL] {
        ((major?.draw?.items.map(\.src) ?? []) + (major?.opus?.pics?.map(\.url) ?? [])).compactMap { secureURL($0) }
    }

    private func open(_ link: DynamicItem.Modules.Body.Major.LinkCard) -> (() -> Void)? {
        if let season = link.seasonID, season > 0 { return { appState.openBangumi(season) } }
        if let bvid = link.bvid, !bvid.isEmpty { return { appState.openVideo(bvid, cover: secureURL(link.cover)) } }
        guard let url = secureURL(link.jumpURL), url.scheme == "https" else { return nil }
        // 专栏等能在应用里看的链接进应用内页面，其余交给浏览器。
        return { appState.open(MessageTarget(link: url.absoluteString) ?? .web(url)) }
    }

    /// 在转发卡片里本身就有卡片的底，不再套一块。
    @ViewBuilder private func notice(_ text: String) -> some View {
        let label = Label(text, systemImage: "exclamationmark.circle")
            .font(.system(size: 13)).foregroundStyle(.secondary)
        if inCard { label.padding(.horizontal, inset) } else { label.dynamicBlock(padding: 12) }
    }

    private func stat(_ icon: Image, _ value: String) -> some View {
        HStack(spacing: 3) {
            icon.renderingMode(.template).resizable().scaledToFit().frame(width: 10, height: 10)
            Text(value)
        }
    }

    /// 视频、直播、番剧、专栏……同一种版式：大封面，下面是标题和摘要。
    private func mediaTile<Overlay: View>(cover: String, title: String, summary: String, label: String,
                                          badge: String = "", badgeIsAccent: Bool = true,
                                          action: (() -> Void)?, @ViewBuilder overlay: () -> Overlay) -> some View {
        let info = overlay()
        let radius = inCard ? 0 : DynamicSurface.mediaRadius
        return Button { action?() } label: {
            VStack(alignment: .leading, spacing: 10) {
                CoverImage(url: secureURL(cover), maximumPixelSize: 1280, showsStatus: true, radius: radius) { info }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        if !badge.isEmpty {
                            Text(badge).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 7).frame(height: 20)
                                .background(badgeIsAccent ? Color(nsColor: CoverStyle.accentTag) : Color(white: 0.32),
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .padding(10)
                        }
                    }
                    .modifier(MediaLift(enabled: !inCard))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: inCard ? 15 : 16, weight: .semibold))
                        .multilineTextAlignment(.leading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if !summary.isEmpty {
                        Text(summary).font(.system(size: 13)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading).lineSpacing(2).lineLimit(2)
                    }
                }
                .padding(.horizontal, inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .pointerCursor()
        .accessibilityLabel("\(label)：\(title)")
    }
}

private struct MediaLift: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.dynamicLift(DynamicSurface.mediaRadius) } else { content }
    }
}

/// UP 主推荐的商品：整行是一个链接，在默认浏览器里打开。
private struct GoodsList: View {
    let additional: DynamicItem.Modules.Body.Additional

    var body: some View {
        if !additional.goods.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(additional.headText.isEmpty ? "UP主的推荐" : additional.headText, systemImage: "bag")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(additional.goods) { goods in
                    if let url = secureURL(goods.jumpURL), url.scheme == "https" {
                        Link(destination: url) { row(goods) }
                            .buttonStyle(.plain)
                            .help("在浏览器中打开商品页面")
                            .pointerCursor()
                    }
                }
            }
        }
    }

    private func row(_ goods: DynamicItem.Modules.Body.Additional.Goods) -> some View {
        HStack(spacing: 12) {
            Color.secondary.opacity(0.12)
                .frame(width: 56, height: 56)
                .overlay { CachedAsyncImage(url: secureURL(goods.cover), maximumPixelSize: 160) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(goods.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !goods.price.isEmpty {
                    Text("\(goods.price) 起")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .dynamicBlock()
    }
}

/// 图片宫格。1 张：一张较大的图；2 或 4 张：两列；其余：三列。最多显示 9 张。
/// 点任意一张打开窗口内的图片浏览层（`ImageLightbox`），带上这条动态的**全部**图片，可以左右切换。
private struct PictureGrid: View {
    let urls: [URL]
    @EnvironmentObject private var appState: AppState
    @State private var probes = (0..<9).map { _ in FrameProbeBox() }

    var body: some View {
        let shown = Array(urls.prefix(9))
        let columns = shown.count == 1 ? 1 : (shown.count == 2 || shown.count == 4 ? 2 : 3)
        let maxWidth: CGFloat = columns == 1 ? 480 : .infinity
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, url in
                Button {
                    appState.lightbox = LightboxState(urls: urls, index: index, sourceRect: probes[index].rect(),
                                                    thumbnail: ImageRepository.shared.cachedImage(for: url, maximumPixelSize: columns == 1 ? 960 : 600))
                } label: {
                    Color.clear
                        .aspectRatio(columns == 1 ? 4.0 / 3.0 : 1, contentMode: .fit)
                        .overlay {
                            CachedAsyncImage(url: url, maximumPixelSize: columns == 1 ? 960 : 600, showsStatus: true)
                        }
                        .background(FrameProbe(box: probes[index]))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DynamicSurface.border, lineWidth: 0.5))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("查看图片")
                .accessibilityLabel("图片 \(index + 1)，共 \(urls.count) 张，点按查看")
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }
}
