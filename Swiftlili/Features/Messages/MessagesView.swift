import SwiftUI
import AppKit
import SwiftliliKit

/// 消息中心：回复我的 / @ 我的 / 收到的赞。分类切换器在工具栏。
struct MessagesView: View {
    @ObservedObject private var model = MessageCenterModel.shared
    @EnvironmentObject private var appState: AppState
    @State private var replying: MessageEntry?

    var body: some View {
        Group {
            if appState.user == nil {
                VStack(spacing: 10) {
                    Text("登录后查看消息").font(.headline)
                    Button("登录…") { appState.isShowingLogin = true }.buttonStyle(.pillProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .task(id: appState.user?.id) {
            model.setUser(appState.user?.id)
            await model.refreshUnread()
            await model.loadIfNeeded(model.kind)
        }
        .onChange(of: model.kind) { kind in Task { await model.loadIfNeeded(kind) } }
        .onChange(of: appState.refreshTick) { _ in Task { await model.reload(model.kind) } }
        .sheet(item: $replying) { entry in MessageReplySheet(entry: entry) }
    }

    private var list: some View {
        let kind = model.kind, feed = model.feed(kind)
        return GeometryReader { proxy in
            ZStack {
                RowList<MessageRowCell>(
                    items: feed.entries.map { entry in
                        MessageRowItem(entry: entry, onUser: { appState.openUser($0) }, onReply: { replying = entry })
                    },
                    horizontalPadding: max(24, (proxy.size.width - 640) / 2) - MessageRowCell.inset,
                    footer: footer(feed),
                    onSelect: { item in if let target = item.entry.target { appState.open(target) } },
                    onNearEnd: { Task { await model.loadMore(kind) } }
                )
                // 换分类是换一个列表，滚动位置不沿用。
                .id(kind)
                .ignoresSafeArea(.container, edges: .top)
                if feed.entries.isEmpty {
                    if let error = feed.error {
                        VStack(spacing: 12) {
                            Text(error).font(.callout).foregroundStyle(.secondary)
                            Button("重试") { Task { await model.reload(kind) } }.buttonStyle(.pill)
                        }
                    } else if !feed.isLoaded || feed.isLoading {
                        MessageSkeleton().frame(maxWidth: 640).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.horizontal, 24)
                    } else {
                        Text("还没有消息").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func footer(_ feed: MessageCenterModel.Feed) -> AnyView? {
        guard !feed.entries.isEmpty, !feed.isEnd else { return nil }
        return AnyView(MessageSkeleton(count: 2).frame(maxWidth: 640).padding(.horizontal, 24).frame(maxWidth: .infinity))
    }
}

private struct MessageSkeleton: View {
    var count = 7
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .top, spacing: 12) {
                    Circle().fill(Color.primary.opacity(0.08)).frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 8) {
                        bar(230)
                        bar(420)
                        bar(120)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 96, alignment: .top)
                .padding(.top, 14)
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(_ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)).frame(maxWidth: width).frame(height: 12)
    }
}

extension AppState {
    /// 打开消息、专栏里指向的内容。
    func open(_ target: MessageTarget) {
        switch target {
        case .video(let bvid): openVideo(bvid)
        case .article(let ref): openArticle(ref)
        case .live(let room): openLiveRoom(room)
        case .web(let url): NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - 行

struct MessageRowItem: Identifiable, Equatable {
    let entry: MessageEntry
    let onUser: (Int64) -> Void
    let onReply: () -> Void
    var id: Int64 { entry.id }
    static func == (a: MessageRowItem, b: MessageRowItem) -> Bool { a.entry == b.entry }
}

/// 一条消息：头像、「谁做了什么」、对方写的话、一行引用的原文、时间和回复；右边是 16:9 的相关封面。
/// 没有底框和填充按钮，层级只靠字号和颜色（和评论区一样）；悬停时整行一块带内边距的淡底。
final class MessageRowCell: RowCellView, RowListCell {
    /// 悬停底色在文字外面留出的边距；列表的左右留白要扣掉它。
    static let inset: CGFloat = 12
    private static let textX: CGFloat = inset + 36 + 12
    private static let coverSize = NSSize(width: 96, height: 54)

    private let highlight = NSView()
    private let avatar = RemoteImageLayerView(cornerRadius: 18)
    private let cover = RemoteImageLayerView(cornerRadius: 6)
    private let headline = MessageRowCell.label(lines: 2)
    private let content = MessageRowCell.label(lines: 4)
    private let quote = MessageRowCell.label(lines: 1)
    private let time = MessageRowCell.label(lines: 1)
    private let reply = TextLinkButton(title: "回复")
    private let separator = NSView()
    private var onReply: () -> Void = {}
    private var emoteLoading: Task<Void, Never>?

    required init(frame: NSRect) {
        super.init(frame: frame)
        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = 10
        highlight.layer?.cornerCurve = .continuous
        separator.wantsLayer = true
        reply.target = self
        reply.action = #selector(tapReply)
        for view in [highlight, separator, avatar, cover, headline, content, quote, time, reply] as [NSView] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func label(lines: Int) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.maximumNumberOfLines = lines
        field.cell?.truncatesLastVisibleLine = true
        field.isSelectable = false
        return field
    }

    private static func headlineText(_ entry: MessageEntry) -> NSAttributedString {
        let text = NSMutableAttributedString(string: entry.names, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
        text.append(NSAttributedString(string: "  \(entry.action)", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        return text
    }
    private static func text(_ value: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color])
    }
    /// 正文里的 `[doge]` 换成图片。图还没到时先用同样大小的空白占位，行高不变。
    private static func rich(_ value: String, size: CGFloat, color: NSColor,
                             emotes: [String: Comment.Content.Emote]) -> NSAttributedString {
        let height = (size * 1.45).rounded()
        return EmotePiece.split(value, emotes: emotes).reduce(into: NSMutableAttributedString()) { result, piece in
            switch piece {
            case .text(let string):
                result.append(text(string, size: size, color: color))
            case .emote(_, let emote):
                let attachment = NSTextAttachment()
                attachment.image = emoteImage(emote, side: height)
                attachment.bounds = NSRect(x: 0, y: -(height * 0.2).rounded(), width: height, height: height)
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttribute(.font, value: NSFont.systemFont(ofSize: size), range: NSRange(location: 0, length: piece.length))
                result.append(piece)
            }
        }
    }
    private static let emotePixelSize = 80
    private static func emoteURL(_ emote: Comment.Content.Emote) -> URL? {
        URL(string: emote.url.hasPrefix("//") ? "https:\(emote.url)" : emote.url.replacingOccurrences(of: "http://", with: "https://"))
    }
    /// 等比放进正方形。
    private static func emoteImage(_ emote: Comment.Content.Emote, side: CGFloat) -> NSImage {
        let source = emoteURL(emote).flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: emotePixelSize) }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let source, source.size.width > 0, source.size.height > 0 else { return true }
            let scale = min(rect.width / source.size.width, rect.height / source.size.height)
            let fitted = NSSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: NSRect(x: (rect.width - fitted.width) / 2, y: (rect.height - fitted.height) / 2,
                                   width: fitted.width, height: fitted.height))
            return true
        }
    }
    private static func bodyText(_ entry: MessageEntry) -> NSAttributedString {
        rich(entry.content, size: 13.5, color: .labelColor, emotes: entry.emotes)
    }
    /// 引用的原文只占一行，里面的换行当空格。
    private static func quoteText(_ entry: MessageEntry) -> NSAttributedString {
        rich(entry.quote.replacingOccurrences(of: "\n", with: " "), size: 12, color: .secondaryLabelColor, emotes: entry.emotes)
    }

    /// 量高度用的同一种标签。
    private static let prototype = label(lines: 1)
    private static func height(_ value: NSAttributedString, width: CGFloat, lines: Int) -> CGFloat {
        prototype.maximumNumberOfLines = lines
        prototype.attributedStringValue = value
        return ceil(prototype.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 17)
    }

    private static func column(hasCover: Bool, width: CGFloat) -> CGFloat {
        max(width - textX - inset - (hasCover ? coverSize.width + 16 : 0), 80)
    }

    static func height(of item: MessageRowItem, width: CGFloat) -> CGFloat {
        let entry = item.entry, column = column(hasCover: entry.cover != nil, width: width)
        var y: CGFloat = height(headlineText(entry), width: column, lines: 2)
        if !entry.content.isEmpty { y += 4 + height(bodyText(entry), width: column, lines: 4) }
        if !entry.quote.isEmpty { y += 4 + height(quoteText(entry), width: column, lines: 1) }
        y += 6 + 16
        return max(y, entry.cover == nil ? 36 : coverSize.height) + 28
    }

    func configure(_ item: MessageRowItem) {
        let entry = item.entry
        headline.attributedStringValue = Self.headlineText(entry)
        showText(entry)
        content.isHidden = entry.content.isEmpty
        quote.isHidden = entry.quote.isEmpty
        time.attributedStringValue = Self.text(Formatters.relativeDate(Int(entry.date.timeIntervalSince1970)), size: 11.5, color: .tertiaryLabelColor)
        reply.isHidden = entry.reply == nil
        onReply = item.onReply
        avatar.load(entry.users.first?.face, maximumPixelSize: 96)
        let mid = entry.users.first?.mid
        avatar.onClick = mid.map { mid in { item.onUser(mid) } }
        cover.isHidden = entry.cover == nil
        cover.load(entry.cover, maximumPixelSize: 240)
        setAccessibilityLabel([entry.names, entry.action, entry.content].joined(separator: " "))
        needsLayout = true
        needsDisplay = true
    }

    private func showText(_ entry: MessageEntry) {
        content.attributedStringValue = Self.bodyText(entry)
        quote.attributedStringValue = Self.quoteText(entry)
        emoteLoading?.cancel()
        let missing = Set(entry.emotes.values.compactMap(Self.emoteURL))
            .filter { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: Self.emotePixelSize) == nil }
        guard !missing.isEmpty else { return }
        emoteLoading = Task { [weak self] in
            for url in missing {
                _ = try? await ImageRepository.shared.image(for: url, maximumPixelSize: Self.emotePixelSize)
            }
            guard !Task.isCancelled, let self else { return }
            self.content.attributedStringValue = Self.bodyText(entry)
            self.quote.attributedStringValue = Self.quoteText(entry)
        }
    }

    override func layout() {
        super.layout()
        let column = Self.column(hasCover: !cover.isHidden, width: bounds.width), x = Self.textX
        highlight.frame = bounds.insetBy(dx: 0, dy: 2)
        avatar.frame = NSRect(x: Self.inset, y: 14, width: 36, height: 36)
        cover.frame = NSRect(x: bounds.width - Self.inset - Self.coverSize.width, y: 14,
                             width: Self.coverSize.width, height: Self.coverSize.height)
        var y: CGFloat = 14
        var h = Self.height(headline.attributedStringValue, width: column, lines: 2)
        headline.frame = NSRect(x: x, y: y, width: column, height: h)
        y += h
        if !content.isHidden {
            h = Self.height(content.attributedStringValue, width: column, lines: 4)
            content.frame = NSRect(x: x, y: y + 4, width: column, height: h)
            y += 4 + h
        }
        if !quote.isHidden {
            h = Self.height(quote.attributedStringValue, width: column, lines: 1)
            quote.frame = NSRect(x: x, y: y + 4, width: column, height: h)
            y += 4 + h
        }
        y += 6
        time.sizeToFit()
        time.frame = NSRect(x: x, y: y + (16 - time.frame.height) / 2, width: time.frame.width, height: time.frame.height)
        if !reply.isHidden {
            let width = ceil(reply.intrinsicContentSize.width)
            reply.frame = NSRect(x: time.frame.maxX + 10, y: y - 2, width: width, height: 20)
        }
        let hairline = 1 / (window?.backingScaleFactor ?? 2)
        separator.frame = NSRect(x: x, y: bounds.height - hairline, width: max(bounds.width - x - Self.inset, 0), height: hairline)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        highlight.layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.045).cgColor : NSColor.clear.cgColor
        separator.layer?.backgroundColor = hovering ? NSColor.clear.cgColor : NSColor.separatorColor.cgColor
    }
    override func hoverChanged() { needsDisplay = true }

    /// 整行可点，头像和「回复」自己接事件。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !reply.isHidden, reply.frame.contains(local) { return reply }
        if avatar.frame.contains(local) { return avatar }
        return super.hitTest(point)
    }

    @objc private func tapReply() { onReply() }
}

/// 行里的次要操作：只有文字，指针停上去变成强调色。
private final class TextLinkButton: NSButton {
    private var inside = false { didSet { if inside != oldValue { restyle() } } }

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func restyle() {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: inside ? NSColor.controlAccentColor : NSColor.secondaryLabelColor])
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { inside = true }
    override func mouseExited(with event: NSEvent) { inside = false }
    override func viewDidHide() { super.viewDidHide(); inside = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 回复

/// 从消息里直接回复。发出去的是真实评论。⌘↩ 发送，⎋ 取消。
private struct MessageReplySheet: View {
    let entry: MessageEntry
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ComposerModel()
    @StateObject private var editor = ComposerEditorController()
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("回复 @\(entry.users.first?.name ?? "")").font(.headline)
            if !entry.content.isEmpty {
                EmoteText(message: entry.content, emotes: entry.emotes, pointSize: 12)
                    .foregroundStyle(.secondary).lineLimit(3)
            }
            RichComposer(model: model, editor: editor, kind: .comment, placeholder: "说点什么…",
                         editorHeight: 96) { EmptyView() }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                if model.isSubmitting { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }.buttonStyle(.pill).keyboardShortcut(.cancelAction)
                Button("发送", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.pillProminent)
                    .help("发送（⌘↩）")
                    .disabled(!model.canSubmit(.comment))
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { editor.focus() }
    }

    private func submit() {
        guard model.canSubmit(.comment), let context = entry.reply else { return }
        let content = model.content, images = model.images
        model.isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await MessageCenterModel.shared.send(content, images: images, to: context)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            model.isSubmitting = false
        }
    }
}
