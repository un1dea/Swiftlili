import SwiftUI
import SwiftliliKit

struct ArticleRoute: Hashable { let ref: ArticleRef }

private struct OpenArticleKey: EnvironmentKey {
    static let defaultValue: @Sendable (ArticleRef) -> Void = { _ in }
}

extension EnvironmentValues {
    /// 打开专栏 / 图文。
    var openArticle: @Sendable (ArticleRef) -> Void {
        get { self[OpenArticleKey.self] }
        set { self[OpenArticleKey.self] = newValue }
    }
}

/// 消息、专栏里的链接：应用内能打开的走应用内，其余交给系统。
struct TargetOpener: DynamicProperty {
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openArticle) private var openArticle

    @MainActor func callAsFunction(_ target: MessageTarget) {
        switch target {
        case .video(let bvid):
            openVideo(Video(id: bvid, title: "", creator: "", views: "", published: "", duration: "", thumbnailURL: nil, ownerID: nil))
        case .article(let ref):
            openArticle(ref)
        case .live(let room):
            var video = Video(id: "live:\(room)", title: "", creator: "", views: "", published: "", duration: "直播",
                              thumbnailURL: nil, ownerID: nil)
            video.liveRoomID = room
            openVideo(video)
        case .web(let url):
            UIApplication.shared.open(url)
        }
    }
}

/// 专栏 / 图文阅读页。正文一段一行放进复用列表。
struct ArticleScreen: View {
    @StateObject private var model: ArticleModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openUser) private var openUser
    @EnvironmentObject private var session: SessionModel
    private let open = TargetOpener()
    @ObservedObject private var padLayout = PadLayout.shared
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @State private var showsComments = false

    /// `block` 为空的那一行是标题和作者。做成普通行而不是页头：页头在数据到之前是空的，到了以后撑不开。
    private struct Row: Identifiable { let id: Int; let block: ArticleBlock? }

    init(ref: ArticleRef) { _model = StateObject(wrappedValue: ArticleModel(ref: ref)) }

    private var barHeight: CGFloat { SafeInsets.barBottom(height: 44) + 4 }

    var body: some View {
        let rows = model.article.map { article in
            [Row(id: -1, block: nil)] + article.blocks.enumerated().map { Row(id: $0.offset, block: $0.element) }
        } ?? []
        RowCollection(
            items: rows,
            maxWidth: 700, estimatedHeight: 60,
            topInset: barHeight,
            bottomInset: SafeInsets.tabBarClearance(phone: 34, pad: 34),
            // 合上的 Duo：列表铺到屏幕边缘，内容让开右侧系统栏。
            trailingInset: SafeInsets.hasSideStatusBar ? SafeInsets.right : 0,
            footer: AnyView(footer)
        ) { row in
            if let block = row.block {
                ArticleBlockView(block: block, images: images)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            } else {
                header
            }
        }
        .ignoresSafeArea()
        .background(Color(.systemBackground))
        .environment(\.openURL, OpenURLAction { url in
            guard let target = MessageTarget(link: url.absoluteString) else { return .systemAction }
            open(target)
            return .handled
        })
        .overlay(alignment: .top) { topButtons }
        .sideControls($sideBar) { dismiss() }
        .task { await model.load() }
        .onChange(of: model.redirectBVID) { bvid in
            // 视频动态：返回后直接进视频页。
            guard let bvid else { return }
            dismiss()
            DispatchQueue.main.async { open(.video(bvid: bvid)) }
        }
        .sheet(isPresented: $showsComments) {
            if let article = model.article, let subject = article.subject {
                ArticleCommentsSheet(subject: subject, currentUserID: session.user?.id)
            }
        }
    }

    private var images: [URL] {
        (model.article?.blocks ?? []).compactMap { if case .image(let url, _, _) = $0 { url } else { nil } }
    }

    private var topButtons: some View {
        HStack {
            if !SafeInsets.hasSideBack {
                Button { dismiss() } label: { barIcon("chevron.backward") }
                    .accessibilityLabel("返回")
            }
            Spacer()
            Menu {
                Button { UIApplication.shared.open(model.ref.webURL) } label: { Label("在浏览器中打开", systemImage: "safari") }
                Button { UIPasteboard.general.url = model.ref.webURL } label: { Label("复制链接", systemImage: "link") }
            } label: { barIcon("ellipsis") }
            .accessibilityLabel("更多")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, SafeInsets.top)
        .ignoresSafeArea(edges: .top)
    }

    private func barIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .modifier(FloatingGlassCircle())
    }

    @ViewBuilder private var header: some View {
        if let article = model.article {
            VStack(alignment: .leading, spacing: 12) {
                if !article.title.isEmpty {
                    Text(article.title).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let author = article.author {
                    Button { openUser(author.mid) } label: {
                        HStack(spacing: 10) {
                            CachedImage(url: author.face, shimmers: true).frame(width: 36, height: 36).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(author.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                if !article.published.isEmpty { Text(article.published).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder private var footer: some View {
        if let article = model.article {
            VStack(spacing: 14) {
                Divider()
                HStack {
                    Text("\(Formatters.count(article.likeCount)) 赞").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if article.subject != nil {
                        Button { showsComments = true } label: {
                            Label(article.commentCount > 0 ? "查看 \(Formatters.count(article.commentCount)) 条评论" : "评论",
                                  systemImage: "bubble.right")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).frame(height: 36)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        } else if let error = model.errorMessage {
            VStack(spacing: 12) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await model.load() } }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(40)
        } else {
            ArticleSkeleton()
        }
    }
}

private struct ArticleSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkeletonLine(.title2)
            HStack(spacing: 10) {
                SkeletonCircle(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    SkeletonBar(width: 110, height: 13)
                    SkeletonBar(width: 70, height: 10)
                }
            }
            .padding(.bottom, 8)
            ForEach(0..<9, id: \.self) { index in
                SkeletonLine(.body).padding(.trailing, index % 3 == 2 ? 120 : 0)
            }
            SkeletonBar(height: 190)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .skeleton()
    }
}

private struct ArticleBlockView: View {
    let block: ArticleBlock
    let images: [URL]
    private let open = TargetOpener()

    var body: some View {
        switch block {
        case .text(let spans, let style, let centered):
            paragraph(spans, style: style, centered: centered)
        case .listItem(let marker, let depth, let spans):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                ArticleText(spans: spans).font(.body)
            }
            .padding(.leading, CGFloat(depth) * 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .image(let url, let width, let height):
            Button {
                ImageLightbox.present(urls: images, index: images.firstIndex(of: url) ?? 0)
            } label: {
                Color.secondary.opacity(0.12)
                    .aspectRatio(width > 1 ? width / height : 16 / 9, contentMode: .fit)
                    .overlay { CachedImage(url: ImageLightbox.thumbnail(url, width: width > 1 ? min(Int(width), 1080) : 1080)) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxWidth: width > 1 ? max(CGFloat(width), 200) : .infinity)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("图片")
        case .divider:
            Divider().padding(.vertical, 8)
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).fixedSize().padding(12)
            }
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .card(let title, let subtitle, let cover, let link):
            Button {
                if let link, let target = MessageTarget(link: link.absoluteString) { open(target) }
            } label: {
                HStack(spacing: 12) {
                    if let cover {
                        Color.secondary.opacity(0.12).frame(width: 96, height: 60)
                            .overlay { CachedImage(url: ImageLightbox.thumbnail(cover, width: 320)) }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                        if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    if link != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(link == nil)
        }
    }

    @ViewBuilder private func paragraph(_ spans: [ArticleSpan], style: ArticleBlock.TextStyle, centered: Bool) -> some View {
        let text = ArticleText(spans: spans)
            .multilineTextAlignment(centered ? .center : .leading)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        switch style {
        case .body:
            text.font(.body)
        case .heading(let level):
            text.font(level <= 1 ? .title3.weight(.bold) : .headline).padding(.top, 8)
        case .quote:
            text.font(.callout).foregroundStyle(.secondary)
                .padding(12)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// 一段带样式、链接和表情的文字。
private struct ArticleText: View {
    let spans: [ArticleSpan]
    @State private var emotes: [URL: UIImage] = [:]
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var emoteSize: CGFloat = 20

    var body: some View {
        spans.reduce(Text(verbatim: "")) { $0 + piece($1) }
            .textSelection(.enabled)
            .task(id: spans.compactMap(\.emote)) {
                for url in spans.compactMap(\.emote) where emotes[url] == nil {
                    guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { continue }
                    let size = CGSize(width: emoteSize * image.size.width / max(image.size.height, 1), height: emoteSize)
                    emotes[url] = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                }
            }
    }

    private func piece(_ span: ArticleSpan) -> Text {
        if let url = span.emote {
            guard let image = emotes[url] else { return Text(verbatim: span.text).foregroundColor(.secondary) }
            return Text(Image(uiImage: image)).baselineOffset(-emoteSize * 0.2)
        }
        var value = AttributedString(span.text)
        if let link = span.link {
            value.link = link
            value.foregroundColor = Color("AccentColor")
        }
        var text = Text(value)
        if span.sizeStep != 0 { text = text.font(.system(size: bodySize + CGFloat(span.sizeStep))) }
        if span.bold { text = text.bold() }
        if span.italic { text = text.italic() }
        if span.strikethrough { text = text.strikethrough() }
        if span.underline { text = text.underline() }
        return text
    }
}

/// 专栏评论：和视频页同一套评论列表。
private struct ArticleCommentsSheet: View {
    let subject: CommentSubject
    let currentUserID: Int64?
    @StateObject private var model = MobileCommentsModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CommentsList(model: model, subject: subject, currentUserID: currentUserID, bottomInset: 34)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("评论")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDragIndicator(.visible)
    }
}
