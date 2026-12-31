import SwiftUI
import AppKit
import SwiftliliKit

/// 专栏 / 图文阅读页：640pt 的阅读列，正文一段一行放进复用列表。
struct ArticleView: View {
    let ref: ArticleRef
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: ArticleModel
    @State private var showsComments = false

    init(ref: ArticleRef) {
        self.ref = ref
        _model = StateObject(wrappedValue: ArticleModel(ref: ref))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let article = model.article {
                    RowList<ArticleRowCell>(
                        items: rows(article),
                        horizontalPadding: max(24, (proxy.size.width - 640) / 2),
                        rowSpacing: 12,
                        header: AnyView(header(article)),
                        footer: AnyView(footer(article))
                    )
                    .ignoresSafeArea(.container, edges: .top)
                } else if let error = model.errorMessage {
                    VStack(spacing: 12) {
                        Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack {
                            Button("重试") { Task { await model.load() } }.buttonStyle(.pill)
                            Button("在浏览器中打开") { NSWorkspace.shared.open(ref.webURL) }.buttonStyle(.pill)
                        }
                    }
                    .padding(40)
                } else {
                    skeleton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await model.load() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SwiftliliDebugArticleComments"))) { _ in showsComments = true }
        #endif
        .onChange(of: model.redirectBVID) { bvid in
            // 视频动态：这一页换成视频页。
            guard let bvid else { return }
            appState.goBack()
            appState.openVideo(bvid)
        }
        .sheet(isPresented: $showsComments) {
            if let article = model.article, let subject = article.subject {
                ArticleCommentsSheet(subject: subject, ownerMID: article.author?.mid)
            }
        }
    }

    private func rows(_ article: Article) -> [ArticleRowItem] {
        let images = article.blocks.compactMap { block -> URL? in if case .image(let url, _, _) = block { url } else { nil } }
        return article.blocks.enumerated().map { index, block in
            ArticleRowItem(id: index, block: block,
                           onLink: { url in
                               if let target = MessageTarget(link: url.absoluteString) { appState.open(target) }
                           },
                           onImage: { url, rect, thumbnail in
                               appState.lightbox = LightboxState(urls: images, index: images.firstIndex(of: url) ?? 0,
                                                                 sourceRect: rect, thumbnail: thumbnail)
                           })
        }
    }

    private func header(_ article: Article) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !article.title.isEmpty {
                Text(article.title).font(.system(size: 26, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let author = article.author {
                Button { appState.openUser(author.mid) } label: {
                    HStack(spacing: 10) {
                        CachedAsyncImage.avatar(url: author.face, pointSize: 36).frame(width: 36, height: 36).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(author.name).font(.system(size: 13, weight: .semibold))
                            if !article.published.isEmpty { Text(article.published).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }

    private func footer(_ article: Article) -> some View {
        VStack(spacing: 14) {
            Divider()
            HStack(spacing: 10) {
                Text("\(Formatters.count(article.likeCount)) 赞").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("在浏览器中打开") { NSWorkspace.shared.open(ref.webURL) }.buttonStyle(.pill)
                if article.subject != nil {
                    Button(article.commentCount > 0 ? "查看 \(Formatters.count(article.commentCount)) 条评论" : "评论") { showsComments = true }
                        .buttonStyle(.pillProminent)
                }
            }
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 14) {
            bar(420, 26)
            HStack(spacing: 10) {
                Circle().fill(Color.primary.opacity(0.08)).frame(width: 36, height: 36)
                bar(120, 14)
            }
            .padding(.bottom, 10)
            ForEach(0..<8, id: \.self) { bar($0 % 3 == 2 ? 380 : 640, 14) }
            bar(640, 220)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .accessibilityHidden(true)
    }

    private func bar(_ width: CGFloat, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)).frame(maxWidth: width).frame(height: height)
    }
}

/// 专栏评论弹层：和动态评论同一套评论区。
private struct ArticleCommentsSheet: View {
    let subject: CommentSubject
    let ownerMID: Int64?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("评论").font(.system(size: 13, weight: .semibold))
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                            .symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("关闭")
                    .pointerCursor()
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider()
            CommentsView(subject: subject, ownerMID: ownerMID, headerTopInset: 10)
        }
        .frame(width: 560, height: 680)
        .background(AppTheme.background)
    }
}

// MARK: - 行

struct ArticleRowItem: Identifiable, Equatable {
    let id: Int
    let block: ArticleBlock
    let onLink: (URL) -> Void
    let onImage: (URL, CGRect?, NSImage?) -> Void
    static func == (a: ArticleRowItem, b: ArticleRowItem) -> Bool { a.id == b.id && a.block == b.block }
}

/// 正文的一段：文字用不滚动的 `NSTextView`（可选中、链接可点），图片和链接卡片是图层视图。
final class ArticleRowCell: RowCellView, RowListCell, NSTextViewDelegate {
    private let text = NSTextView(frame: .zero)
    private let background = NSView()
    private let marker = NSTextField(labelWithString: "")
    private let picture = RemoteImageLayerView(cornerRadius: 10)
    private let cardCover = RemoteImageLayerView(cornerRadius: 8)
    private let cardTitle = NSTextField(wrappingLabelWithString: "")
    private let cardSubtitle = NSTextField(labelWithString: "")
    private let line = NSBox()
    private var item: ArticleRowItem?
    private var emoteTasks: [Task<Void, Never>] = []

    required init(frame: NSRect) {
        super.init(frame: frame)
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = false
        text.delegate = self
        text.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        cardTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        cardTitle.maximumNumberOfLines = 2
        cardTitle.isSelectable = false
        cardSubtitle.font = .systemFont(ofSize: 11.5)
        cardSubtitle.textColor = .secondaryLabelColor
        cardSubtitle.lineBreakMode = .byTruncatingTail
        line.boxType = .separator
        for view in [background, marker, text, picture, cardCover, cardTitle, cardSubtitle, line] as [NSView] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 排版

    private static func attributed(_ spans: [ArticleSpan], size: CGFloat, weight: NSFont.Weight = .regular,
                                   color: NSColor = .labelColor, centered: Bool = false) -> NSMutableAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.alignment = centered ? .center : .natural
        let result = NSMutableAttributedString()
        for span in spans {
            var font = NSFont.systemFont(ofSize: size + CGFloat(span.sizeStep), weight: span.bold ? .semibold : weight)
            if span.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            if span.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if span.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if let link = span.link { attributes[.link] = link }
            if let url = span.emote {
                // 图没到也按最终尺寸占位。
                let attachment = NSTextAttachment()
                attachment.image = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 80) ?? NSImage(size: NSSize(width: 1, height: 1))
                attachment.bounds = NSRect(x: 0, y: -4, width: 20, height: 20)
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttributes(attributes.merging([.toolTip: span.text]) { a, _ in a }, range: NSRange(location: 0, length: piece.length))
                result.append(piece)
            } else {
                result.append(NSAttributedString(string: span.text, attributes: attributes))
            }
        }
        return result
    }

    private static func string(for block: ArticleBlock) -> NSMutableAttributedString? {
        switch block {
        case .text(let spans, let style, let centered):
            switch style {
            case .body: attributed(spans, size: 15, centered: centered)
            case .quote: attributed(spans, size: 14, color: .secondaryLabelColor, centered: centered)
            case .heading(let level): attributed(spans, size: level <= 1 ? 20 : 17, weight: .bold, centered: centered)
            }
        case .listItem(_, _, let spans): attributed(spans, size: 15)
        case .code(let code):
            NSMutableAttributedString(string: code, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor])
        default: nil
        }
    }

    private static let storage = NSTextStorage()
    private static let manager: NSLayoutManager = {
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        return manager
    }()
    private static let container: NSTextContainer = {
        let container = NSTextContainer(size: .zero)
        container.lineFragmentPadding = 0
        return container
    }()
    private static func textHeight(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        let manager = manager
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        storage.setAttributedString(string)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    private static func imageSize(width: Double, height: Double, in column: CGFloat) -> CGSize {
        guard width > 1, height > 1 else { return CGSize(width: column, height: column * 9 / 16) }
        let shown = min(column, max(CGFloat(width), 200))
        return CGSize(width: shown, height: (shown * CGFloat(height / width)).rounded())
    }

    static func height(of item: ArticleRowItem, width: CGFloat) -> CGFloat {
        switch item.block {
        case .image(_, let w, let h): return imageSize(width: w, height: h, in: width).height
        case .divider: return 17
        case .card: return 80
        default: break
        }
        guard let string = string(for: item.block) else { return 0 }
        switch item.block {
        case .text(_, let style, _):
            if style == .quote { return textHeight(string, width: width - 28) + 24 }
            if case .heading = style { return textHeight(string, width: width) + 8 }
            return textHeight(string, width: width)
        case .listItem(_, let depth, _): return textHeight(string, width: width - 26 - CGFloat(depth) * 20)
        case .code: return textHeight(string, width: width - 24) + 24
        default: return textHeight(string, width: width)
        }
    }

    func configure(_ item: ArticleRowItem) {
        self.item = item
        for view in [background, marker, text, picture, cardCover, cardTitle, cardSubtitle, line] as [NSView] { view.isHidden = true }
        if let string = Self.string(for: item.block) {
            text.isHidden = false
            text.textStorage?.setAttributedString(string)
            loadEmotes(item.block)
        }
        switch item.block {
        case .text(_, let style, _): background.isHidden = style != .quote
        case .listItem(let value, _, _):
            marker.isHidden = false
            marker.stringValue = value
            marker.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            marker.textColor = .secondaryLabelColor
        case .code: background.isHidden = false
        case .image(let url, _, _):
            picture.isHidden = false
            picture.load(url, maximumPixelSize: 1280)
            picture.onClick = { [weak self] in
                guard let self else { return }
                item.onImage(url, self.picture.rectInWindow, self.picture.image)
            }
        case .divider: line.isHidden = false
        case .card(let title, let subtitle, let cover, _):
            background.isHidden = false
            cardTitle.isHidden = false
            cardSubtitle.isHidden = subtitle.isEmpty
            cardCover.isHidden = cover == nil
            cardTitle.stringValue = title
            cardSubtitle.stringValue = subtitle
            cardCover.load(cover, maximumPixelSize: 320)
        }
        needsLayout = true
        needsDisplay = true
    }

    private func loadEmotes(_ block: ArticleBlock) {
        let spans: [ArticleSpan] = switch block {
        case .text(let spans, _, _), .listItem(_, _, let spans): spans
        default: []
        }
        for url in Set(spans.compactMap(\.emote)) where ImageRepository.shared.cachedImage(for: url, maximumPixelSize: 80) == nil {
            emoteTasks.append(Task { @MainActor [weak self] in
                _ = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 80)
                guard !Task.isCancelled, let self, self.item?.block == block, let string = Self.string(for: block) else { return }
                self.text.textStorage?.setAttributedString(string)
            })
        }
    }

    override func recycle() {
        super.recycle()
        emoteTasks.forEach { $0.cancel() }
        emoteTasks = []
        text.setSelectedRange(NSRange(location: 0, length: 0))
    }

    override func layout() {
        super.layout()
        guard let item else { return }
        let width = bounds.width, height = bounds.height
        switch item.block {
        case .text(_, let style, _):
            if style == .quote {
                background.frame = bounds
                text.frame = NSRect(x: 14, y: 12, width: width - 28, height: height - 24)
            } else if case .heading = style {
                text.frame = NSRect(x: 0, y: 8, width: width, height: height - 8)
            } else {
                text.frame = bounds
            }
        case .listItem(_, let depth, _):
            let x = CGFloat(depth) * 20
            marker.sizeToFit()
            marker.frame = NSRect(x: x, y: 0, width: 24, height: marker.frame.height)
            text.frame = NSRect(x: x + 26, y: 0, width: width - x - 26, height: height)
        case .code:
            background.frame = bounds
            text.frame = NSRect(x: 12, y: 12, width: width - 24, height: height - 24)
        case .image(_, let w, let h):
            let size = Self.imageSize(width: w, height: h, in: width)
            picture.frame = NSRect(x: (width - size.width) / 2, y: 0, width: size.width, height: size.height)
        case .divider:
            line.frame = NSRect(x: 0, y: 8, width: width, height: 1)
        case .card(_, let subtitle, let cover, _):
            background.frame = bounds
            cardCover.frame = NSRect(x: 10, y: 10, width: 96, height: 60)
            let x: CGFloat = cover == nil ? 14 : 118
            let titleWidth = width - x - 14
            let titleHeight = min(ceil(cardTitle.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: titleWidth, height: 100)).height ?? 17), 34)
            let block = titleHeight + (subtitle.isEmpty ? 0 : 20)
            cardTitle.frame = NSRect(x: x, y: (height - block) / 2, width: titleWidth, height: titleHeight)
            cardSubtitle.frame = NSRect(x: x, y: cardTitle.frame.maxY + 4, width: titleWidth, height: 16)
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        background.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
    }

    /// 链接卡片整块可点。
    private var cardLink: URL? {
        if case .card(_, _, _, let link) = item?.block { link } else { nil }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if cardLink != nil, bounds.contains(convert(point, from: superview)) { return self }
        return super.hitTest(point)
    }
    override func mouseUp(with event: NSEvent) {
        if let link = cardLink, bounds.contains(convert(event.locationInWindow, from: nil)) { item?.onLink(link) }
        else { super.mouseUp(with: event) }
    }
    override func mouseDown(with event: NSEvent) { if cardLink == nil { super.mouseDown(with: event) } }
    override func resetCursorRects() { if cardLink != nil { addCursorRect(bounds, cursor: .pointingHand) } }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return false }
        item?.onLink(url)
        return true
    }

    override func isAccessibilityElement() -> Bool { cardLink != nil }
}
