import SwiftUI
import AppKit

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
    @State private var replyTarget: Comment?
    @State private var workingCommentIDs: Set<Int64> = []
    @State private var pendingDeletion: Comment?
    @State private var feedback: CommentFeedback?
    @State private var mediaPreview: CommentMediaPreview?
    @State private var isLoadingNote = false
    /// 评论对象：视频（type=1）或动态（type=17）。
    let subject: CommentSubject
    let paneWidth: CGFloat
    /// 兼容旧调用；右侧栏里不再是卡片。
    var embeddedInCard = false

    private var rowInset: CGFloat { 14 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, rowInset)
                .padding(.bottom, 8)

            // 评论列表是 AppKit 的原生绘制列表（`CommentList`）：每行一次画完、排版缓存，滚动时只搬运位图。
            ZStack {
                CommentList(
                    rows: model.displayComments.map(rowInput(for:)),
                    header: AnyView(composer(placeholder: appState.user == nil ? "登录后参与评论" : "友善地发表一条评论…",
                                             button: "发表评论", height: 72, replyingTo: nil)
                        .padding(.horizontal, rowInset).padding(.top, 4).padding(.bottom, 10)),
                    actions: actions,
                    composer: { target in
                        AnyView(composer(placeholder: "回复 @\(target.member.uname)…", button: "回复", height: 66,
                                         replyingTo: target, accent: true))
                    },
                    revealID: replyTarget.map { $0.root == 0 ? $0.rpid : $0.root }
                )
                if model.displayComments.isEmpty, !model.isLoading, model.errorMessage == nil {
                    Text("还没有评论，来发表第一条评论吧")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.top, 120).frame(maxHeight: .infinity, alignment: .top)
                }
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.red)
                        .padding(16).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if model.isLoading {
                    ZStack {
                        Color.clear.background(.ultraThinMaterial.opacity(model.displayComments.isEmpty ? 0.9 : 0.5))
                        ProgressView().controlSize(.small)
                    }
                    .allowsHitTesting(false)
                }
            }

            if model.isPageLimitReached { signInForMoreCommentsHint }

            Divider()
            pagination
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .task(id: subject) { await model.reload(subject: subject) }
        .sheet(item: $mediaPreview) { preview in CommentMediaPreviewView(preview: preview) }
        .confirmationDialog(
            "确定删除这条评论？",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button("删除评论", role: .destructive) {
                guard let comment = pendingDeletion else { return }
                pendingDeletion = nil
                performCommentAction(comment) {
                    try await model.deleteComment(subject: subject, comment: comment)
                    if replyTarget?.rpid == comment.rpid { replyTarget = nil }
                    return "评论已删除"
                }
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        }
        .alert(item: $feedback) { value in
            Alert(title: Text(value.title), message: Text(value.message), dismissButton: .default(Text("好")))
        }
    }

    // MARK: 行数据与动作

    private func rowInput(for comment: Comment) -> CommentRowInput {
        let replies = model.replies(for: comment)
        let total = comment.replyCount
        return CommentRowInput(
            root: comment,
            replies: replies,
            moreTitle: model.canLoadMoreReplies(for: comment)
                ? (replies.isEmpty ? "查看全部 \(total) 条回复" : "加载更多回复") : nil,
            isLoadingMore: model.loadingReplyRoots.contains(comment.rpid),
            working: workingCommentIDs,
            composerFor: ([comment] + replies).first { $0.rpid == replyTarget?.rpid },
            userMID: appState.user.map { String($0.id) },
            isLoadingNote: isLoadingNote)
    }

    private var actions: CommentRowActions {
        CommentRowActions(
            openUser: { mid in if let id = Int64(mid), id > 0 { appState.openUser(id) } },
            like: { comment in
                guard appState.user != nil else {
                    feedback = CommentFeedback(title: "需要登录", message: "请先登录后再点赞评论")
                    return
                }
                performCommentAction(comment) {
                    try await model.toggleLike(subject: subject, comment: comment)
                    return comment.action == 1 ? "已取消点赞" : "已点赞"
                }
            },
            reply: { comment in replyTarget = (replyTarget?.rpid == comment.rpid) ? nil : comment },
            delete: { comment in pendingDeletion = comment },
            picture: { url in mediaPreview = CommentMediaPreview(content: .image(url)) },
            note: { cvid, fallback in openNote(cvid: cvid, fallback: fallback) },
            more: { comment in Task { await model.loadMoreReplies(subject: subject, root: comment) } }
        )
    }

    // MARK: 头部 / 翻页

    private var header: some View {
        HStack(spacing: 10) {
            Text("共 \(Formatters.count(model.totalCount)) 条")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Picker("排序", selection: Binding(
                get: { model.sort },
                set: { sort in
                    guard model.sort != sort else { return }
                    Task { await model.reload(subject: subject, sort: sort) }
                }
            )) {
                ForEach(CommentSort.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 110)
        }
    }

    private var pagination: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            pageButton("chevron.left", "上一页") { Task { await model.goToPreviousPage(subject: subject) } }
                .disabled(!model.canGoToPreviousPage || model.isLoading)
            pageButton("chevron.right", "下一页") { Task { await model.goToNextPage(subject: subject) } }
                .disabled(!model.canGoToNextPage || model.isLoading)
        }
    }

    private func pageButton(_ symbol: String, _ tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 24)
        }
        .buttonStyle(.bordered)
        .help(tip)
        .accessibilityLabel(tip)
    }

    /// 未登录时 B 站只下发第一页评论，且不再给翻页游标（网页端同样如此，也会提示登录）。
    private var signInForMoreCommentsHint: some View {
        HStack(spacing: 9) {
            Image(systemName: appState.user == nil ? "person.crop.circle.badge.exclamationmark" : "info.circle")
                .foregroundStyle(appState.user == nil ? Color.accentColor : .secondary)
            Text(appState.user == nil
                 ? "登录后可查看全部 \(Formatters.count(model.totalCount)) 条评论"
                 : "当前只加载了部分评论（共 \(Formatters.count(model.totalCount)) 条）")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if appState.user == nil {
                Button("登录") { appState.isShowingLogin = true }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: 输入框

    /// 发表评论 / 行内回复共用的输入框。**自己持有草稿和焦点状态**：它被放进列表页头 / 列表行里的独立视图，
    /// 不能依赖外层视图的 `@State`（外层重绘不会驱动它们）。
    private func composer(placeholder: String, button: String, height: CGFloat,
                          replyingTo target: Comment?, accent: Bool = false) -> some View {
        CommentComposer(
            placeholder: placeholder, buttonTitle: button, height: height, emphasized: accent,
            isSignedIn: appState.user != nil,
            onLogin: { appState.isShowingLogin = true },
            onCancel: target == nil ? nil : { replyTarget = nil },
            onSubmit: { message in
                try await model.postComment(subject: subject, message: message, replyingTo: target)
                if target != nil { replyTarget = nil }
                feedback = CommentFeedback(title: "发送成功", message: target == nil ? "评论已发布" : "回复已发布")
            },
            onFailure: { error in feedback = CommentFeedback(title: "发送失败", message: error.localizedDescription) }
        )
    }

    // MARK: 操作

    private func performCommentAction(_ comment: Comment, action: @escaping () async throws -> String) {
        guard !workingCommentIDs.contains(comment.rpid) else { return }
        workingCommentIDs.insert(comment.rpid)
        Task {
            defer { workingCommentIDs.remove(comment.rpid) }
            do {
                feedback = CommentFeedback(title: "操作成功", message: try await action())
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
                let images = note.imageURLs.compactMap(CommentRowLayout.secureURL)
                let body = note.summary?.nonEmpty ?? fallback.nonEmpty ?? "暂无笔记摘要"
                mediaPreview = CommentMediaPreview(
                    content: .note(title: note.title?.nonEmpty ?? "视频笔记", body: body, images: images))
            } catch {
                feedback = CommentFeedback(title: "笔记加载失败", message: error.localizedDescription)
            }
        }
    }
}

/// 输入框：文字编辑器 + 发送按钮。草稿、焦点、发送中状态都在自己里面。
private struct CommentComposer: View {
    let placeholder: String
    let buttonTitle: String
    let height: CGFloat
    let emphasized: Bool
    let isSignedIn: Bool
    let onLogin: () -> Void
    let onCancel: (() -> Void)?
    let onSubmit: (String) async throws -> Void
    let onFailure: (Error) -> Void

    @EnvironmentObject private var appState: AppState
    @State private var draft = ""
    @State private var focused = false
    @State private var isSubmitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CommentTextEditor(text: $draft, isFocused: $focused, isEditable: isSignedIn && !isSubmitting, placeholder: placeholder)
                .frame(height: height)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(emphasized ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12), lineWidth: 1)
                }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if let onCancel { Button("取消", action: onCancel).buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12)) }
                Button(isSignedIn ? (isSubmitting ? "发送中…" : buttonTitle) : "登录") {
                    if isSignedIn { submit() } else { onLogin() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSubmitting || (isSignedIn && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .onChange(of: focused) { appState.isTextInputFocused = $0 }
        .onDisappear { if focused { appState.isTextInputFocused = false } }
    }

    private func submit() {
        guard !isSubmitting else { return }
        let message = draft
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do { try await onSubmit(message); draft = "" } catch { onFailure(error) }
        }
    }
}

private struct CommentMediaPreviewView: View {
    /// 可选中文本的选中高亮色（说明见 CommentsView 同名属性）。
    private var systemSelectionTint: Color { Color(nsColor: .controlAccentColor) }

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
                .pointerCursor()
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
                            .tint(systemSelectionTint)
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


