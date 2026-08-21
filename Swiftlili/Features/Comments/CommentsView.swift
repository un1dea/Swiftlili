import SwiftUI

private struct CommentFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private struct CommentMediaPreview: Identifiable {
    enum Content {
        case image(URL)
        case note(title: String, body: String, images: [URL])
    }
    let id = UUID()
    let content: Content
}

struct CommentsView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = CommentsViewModel()
    @State private var draft = ""
    @State private var replyTarget: Comment?
    @State private var isSubmitting = false
    @State private var workingCommentIDs: Set<Int64> = []
    @State private var pendingDeletion: Comment?
    @State private var feedback: CommentFeedback?
    @State private var mediaPreview: CommentMediaPreview?
    @State private var isLoadingNote = false
    @State private var composerFocused = false
    let aid: Int64
    let paneWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.vertical, 14)

            Divider()

            ScrollViewReader { proxy in
                List {
                    commentComposer
                        .id("comments-list-top")
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(AppTheme.background)

                    ForEach(model.comments) { comment in
                        rootComment(comment)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowBackground(AppTheme.background)
                    }

                    if model.comments.isEmpty, !model.isLoading, model.errorMessage == nil {
                        Text("还没有评论，来发表第一条评论吧")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 34)
                            .listRowBackground(AppTheme.background)
                    }

                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                            .padding(16)
                            .listRowBackground(AppTheme.background)
                    }
                }
                .listStyle(.plain)
                .background(AppTheme.background)
                .overlay {
                    if model.isLoading {
                        ZStack {
                            AppTheme.background.opacity(model.comments.isEmpty ? 0.9 : 0.68)
                            ProgressView("正在加载评论…")
                                .controlSize(.small)
                        }
                    }
                }
                .onChange(of: model.pageRevision) { _ in
                    proxy.scrollTo("comments-list-top", anchor: .top)
                }
            }

            Divider()
            pagination
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
        }
        .background(AppTheme.background)
        .task(id: aid) { await model.reload(aid: aid) }
        .onChange(of: composerFocused) { focused in
            appState.isTextInputFocused = focused
        }
        .onDisappear {
            if composerFocused { appState.isTextInputFocused = false }
        }
        .sheet(item: $mediaPreview) { preview in
            CommentMediaPreviewView(preview: preview)
        }
        .confirmationDialog(
            "确定删除这条评论？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            )
        ) {
            Button("删除评论", role: .destructive) {
                guard let comment = pendingDeletion else { return }
                pendingDeletion = nil
                performCommentAction(comment) {
                    try await model.deleteComment(aid: aid, comment: comment)
                    if replyTarget?.rpid == comment.rpid { replyTarget = nil }
                    return "评论已删除"
                }
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        }
        .alert(item: $feedback) { value in
            Alert(
                title: Text(value.title),
                message: Text(value.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("评论")
                    .font(.system(size: 20, weight: .semibold))
                Text("共 \(Formatters.count(model.totalCount)) 条")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
            HStack(spacing: 4) {
                ForEach(CommentSort.allCases) { sort in
                    Button(sort.title) {
                        guard model.sort != sort else { return }
                        Task { await model.reload(aid: aid, sort: sort) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.sort == sort ? Color.white : AppTheme.secondaryText)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(
                        model.sort == sort ? Color.accentColor : Color.clear,
                        in: Capsule()
                    )
                }
            }
            .padding(3)
            .background(AppTheme.hover, in: Capsule())

        }
        .foregroundStyle(AppTheme.primaryText)
    }

    private var pagination: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)

            pageNavigationButton(symbol: "chevron.left", tooltip: "上一页") {
                Task { await model.goToPreviousPage(aid: aid) }
            }
            .disabled(!model.canGoToPreviousPage || model.isLoading)

            pageNavigationButton(symbol: "chevron.right", tooltip: "下一页") {
                Task { await model.goToNextPage(aid: aid) }
            }
            .disabled(!model.canGoToNextPage || model.isLoading)
        }
    }

    private func pageNavigationButton(
        symbol: String,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
            .foregroundStyle(AppTheme.secondaryText)
            .frame(width: 28, height: 28)
            .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private var commentComposer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let replyTarget {
                HStack(spacing: 6) {
                    Text("回复 @\(replyTarget.member.uname)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button { self.replyTarget = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.secondaryText)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                CommentTextEditor(
                    text: $draft,
                    isFocused: $composerFocused,
                    isEditable: appState.user != nil && !isSubmitting,
                    placeholder: appState.user == nil ? "登录后参与评论" : "友善地发表一条评论…"
                )
                .frame(height: 72)
                .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(AppTheme.separator.opacity(0.8), lineWidth: 1)
                }
                .frame(maxWidth: .infinity)

                HStack {
                    Spacer()
                    Button(appState.user == nil ? "登录" : (isSubmitting ? "发送中…" : "发表评论")) {
                        if appState.user == nil {
                            appState.isShowingLogin = true
                        } else {
                            submitComment()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
                    .controlSize(.large)
                    .disabled(isSubmitting || (appState.user != nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
    }

    @ViewBuilder
    private func rootComment(_ comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            commentBody(comment, isReply: false)

            let replies = model.replies(for: comment)
            if !replies.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(replies) { reply in
                        commentBody(reply, isReply: true)
                        if reply.id != replies.last?.id {
                            Divider().padding(.leading, 39)
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 3)
                .background(AppTheme.hover.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                .padding(.leading, 50)
            }

            if model.canLoadMoreReplies(for: comment) {
                Button {
                    Task { await model.loadMoreReplies(aid: aid, root: comment) }
                } label: {
                    HStack(spacing: 6) {
                        if model.loadingReplyRoots.contains(comment.rpid) {
                            ProgressView().controlSize(.small)
                        }
                        Text(replies.isEmpty ? "查看全部 \(comment.replyCount) 条回复" : "加载更多回复")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.leading, 50)
                .padding(.top, 8)
                .disabled(model.loadingReplyRoots.contains(comment.rpid))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 17)
    }

    private func commentBody(_ comment: Comment, isReply: Bool) -> some View {
        HStack(alignment: .top, spacing: isReply ? 9 : 12) {
            Button {
                if let mid = Int64(comment.member.mid), mid > 0 { appState.openUser(mid) }
            } label: {
                CachedAsyncImage.avatar(
                    url: secureURL(comment.member.avatar),
                    pointSize: isReply ? 30 : 38
                )
                    .frame(width: isReply ? 30 : 38, height: isReply ? 30 : 38)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            // No `.help` here on purpose. Each tooltip is an NSTrackingArea, and
            // AppKit recomputes every tracking area inside a scroll view each
            // time the clip view's bounds change - i.e. on every wheel tick, for
            // every comment row currently realised.

            VStack(alignment: .leading, spacing: 7) {
                Text(comment.member.uname)
                    .font(.system(size: isReply ? 12 : 13, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)

                if !comment.content.message.isEmpty {
                    commentMessage(comment.content.message, isReply: isReply)
                }

                commentPictures(comment.content.pictures, isReply: isReply)

                if let cvid = comment.noteCVID, cvid != "0", !cvid.isEmpty {
                    Button { openNote(cvid: cvid, fallback: comment.content.message) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "note.text")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("视频笔记")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("点击查看完整笔记")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            Spacer()
                            if isLoadingNote { ProgressView().controlSize(.small) }
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingNote)
                }

                HStack(spacing: 14) {
                    Text(commentTime(comment))
                    Button("回复") { replyTarget = comment }
                        .buttonStyle(.plain)
                    Button {
                        guard appState.user != nil else {
                            feedback = CommentFeedback(title: "需要登录", message: "请先登录后再点赞评论")
                            return
                        }
                        performCommentAction(comment) {
                            try await model.toggleLike(aid: aid, comment: comment)
                            return comment.action == 1 ? "已取消点赞" : "已点赞"
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: comment.action == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                            if comment.like > 0 { Text(Formatters.count(comment.like)) }
                        }
                        .foregroundStyle(comment.action == 1 ? Color.accentColor : AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)

                    if isOwnComment(comment) {
                        Button("删除") { pendingDeletion = comment }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red.opacity(0.85))
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.secondaryText)
                .disabled(workingCommentIDs.contains(comment.rpid))
                .opacity(workingCommentIDs.contains(comment.rpid) ? 0.55 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, isReply ? 9 : 2)
    }

    /// Selectable text is the most expensive thing a comment row builds on
    /// macOS: every `Text` that allows selection carries its own selection
    /// machinery, and with a lazy list that cost lands while you scroll.
    ///
    /// It is on by default. To measure what it costs on a given machine, run
    /// `defaults write life.vae.Swiftlili commentTextSelection -bool NO`,
    /// relaunch, and scroll the same page again.
    @ViewBuilder
    private func commentMessage(_ message: String, isReply: Bool) -> some View {
        let text = Text(message)
            .font(.system(size: isReply ? 13.5 : 14.5))
            .foregroundStyle(AppTheme.primaryText)
            .lineSpacing(4)
        if Self.isCommentTextSelectable {
            text.textSelection(.enabled)
        } else {
            text
        }
    }

    private static let isCommentTextSelectable =
        UserDefaults.standard.object(forKey: "commentTextSelection") as? Bool ?? true

    @ViewBuilder
    private func commentPictures(
        _ pictures: [Comment.Content.Picture],
        isReply: Bool
    ) -> some View {
        let availableWidth = commentMediaWidth(isReply: isReply)

        if pictures.count == 1, let picture = pictures.first, let url = secureURL(picture.source) {
            pictureButton(
                url: url,
                width: availableWidth,
                height: singlePictureHeight(picture, width: availableWidth)
            )
                .padding(.vertical, 2)
        } else if !pictures.isEmpty {
            let spacing: CGFloat = 8
            let columnCount = max(1, min(3, Int((availableWidth + spacing) / 96)))
            let cellWidth = floor(
                (availableWidth - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount)
            )
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(cellWidth), spacing: spacing),
                    count: columnCount
                ),
                alignment: .leading,
                spacing: spacing
            ) {
                ForEach(pictures) { picture in
                    if let url = secureURL(picture.source) {
                        pictureButton(url: url, width: cellWidth, height: cellWidth * 0.78)
                    }
                }
            }
            .frame(width: availableWidth, alignment: .leading)
            .padding(.vertical, 2)
        }
    }

    private func commentMediaWidth(isReply: Bool) -> CGFloat {
        // Account for the List row insets, avatar, body spacing and the extra
        // indentation used by nested replies. Keeping this width explicit also
        // prevents AppKit-backed List rows from retaining an old image width
        // after the window is resized.
        let horizontalChrome: CGFloat = isReply ? 158 : 96
        return max(120, min(320, paneWidth - horizontalChrome))
    }

    private func pictureButton(url: URL, width: CGFloat, height: CGFloat) -> some View {
        Button {
            mediaPreview = CommentMediaPreview(content: .image(url))
        } label: {
            CachedAsyncImage(
                url: url,
                maximumPixelSize: Int((max(width, height) * 2).rounded(.up))
            )
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.55), in: Circle())
                        .padding(5)
                }
        }
        .buttonStyle(.plain)
    }

    private func singlePictureHeight(
        _ picture: Comment.Content.Picture,
        width: CGFloat
    ) -> CGFloat {
        guard picture.width > 0, picture.height > 0 else { return 180 }
        return min(220, max(120, width * CGFloat(picture.height) / CGFloat(picture.width)))
    }

    private func submitComment() {
        guard !isSubmitting, appState.user != nil else { return }
        let message = draft
        let target = replyTarget
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await model.postComment(aid: aid, message: message, replyingTo: target)
                draft = ""
                replyTarget = nil
                feedback = CommentFeedback(title: "发送成功", message: target == nil ? "评论已发布" : "回复已发布")
            } catch {
                feedback = CommentFeedback(title: "发送失败", message: error.localizedDescription)
            }
        }
    }

    private func performCommentAction(
        _ comment: Comment,
        action: @escaping () async throws -> String
    ) {
        guard !workingCommentIDs.contains(comment.rpid) else { return }
        workingCommentIDs.insert(comment.rpid)
        Task {
            defer { workingCommentIDs.remove(comment.rpid) }
            do {
                let message = try await action()
                feedback = CommentFeedback(title: "操作成功", message: message)
            } catch {
                feedback = CommentFeedback(title: "操作失败", message: error.localizedDescription)
            }
        }
    }

    private func openNote(cvid: String, fallback: String) {
        guard !isLoadingNote else { return }
        isLoadingNote = true
        Task {
            defer { isLoadingNote = false }
            do {
                let note = try await model.loadNote(cvid: cvid)
                let images = note.imageURLs.compactMap(secureURL)
                let body = note.summary?.nonEmpty ?? fallback.nonEmpty ?? "暂无笔记摘要"
                mediaPreview = CommentMediaPreview(
                    content: .note(title: note.title?.nonEmpty ?? "视频笔记", body: body, images: images)
                )
            } catch {
                feedback = CommentFeedback(title: "笔记加载失败", message: error.localizedDescription)
            }
        }
    }

    private func isOwnComment(_ comment: Comment) -> Bool {
        guard let user = appState.user else { return false }
        return comment.member.mid == String(user.id)
    }

    private func commentTime(_ comment: Comment) -> String {
        if let value = comment.replyControl?.timeDescription?.nonEmpty { return value }
        guard comment.ctime > 0 else { return "" }
        return Self.commentDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(comment.ctime)))
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }

    private static let commentDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}

private struct CommentMediaPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let preview: CommentMediaPreview

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(16)

            Divider()

            switch preview.content {
            case let .image(url):
                CommentPreviewImage(url: url)
                    .padding(18)
            case let .note(_, body, images):
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(body)
                            .font(.system(size: 14))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineSpacing(5)
                            .textSelection(.enabled)
                        ForEach(images, id: \.absoluteString) { url in
                            CachedAsyncImage(url: url, contentMode: .fit)
                                .frame(maxWidth: 720, minHeight: 180, maxHeight: 520)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
                .frame(width: 760, height: 560)
            }
        }
        .background(AppTheme.background)
    }

    private var title: String {
        switch preview.content {
        case .image: "查看图片"
        case let .note(title, _, _): title
        }
    }
}

private struct CommentPreviewImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .frame(width: fittedSize.width, height: fittedSize.height)
        .task(id: url) {
            image = try? await ImageRepository.shared.image(for: url)
        }
    }

    private var fittedSize: CGSize {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return CGSize(width: 520, height: 360)
        }
        let visibleSize = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let maximum = CGSize(
            width: min(960, visibleSize.width * 0.72),
            height: min(680, visibleSize.height * 0.68)
        )
        let scale = min(1, maximum.width / image.size.width, maximum.height / image.size.height)
        return CGSize(
            width: max(360, image.size.width * scale),
            height: max(240, image.size.height * scale)
        )
    }
}

private struct CommentTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let isEditable: Bool
    let placeholder: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CommentTextEditor

        init(parent: CommentTextEditor) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused = false
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private final class EditorScrollView: NSScrollView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class EditorTextView: NSTextView {
        var placeholder = "" {
            didSet { needsDisplay = true }
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
            let font = font ?? NSFont.systemFont(ofSize: 13.5)
            let padding = textContainer?.lineFragmentPadding ?? 0
            let origin = NSPoint(
                x: textContainerInset.width + padding,
                y: textContainerInset.height
            )
            (placeholder as NSString).draw(
                at: origin,
                withAttributes: [
                    .font: font,
                    .foregroundColor: NSColor.placeholderTextColor
                ]
            )
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = EditorScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let textView = EditorTextView()
        textView.delegate = context.coordinator
        textView.string = text
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.font = .systemFont(ofSize: 13.5)
        textView.placeholder = placeholder
        textView.textContainerInset = NSSize(width: 10, height: 9)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? EditorTextView else { return }
        context.coordinator.parent = self
        textView.isEditable = isEditable
        textView.isSelectable = isEditable
        textView.textColor = .labelColor
        textView.placeholder = placeholder

        if textView.string != text {
            textView.string = text
        }

        if isFocused, isEditable, textView.window?.firstResponder !== textView {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
