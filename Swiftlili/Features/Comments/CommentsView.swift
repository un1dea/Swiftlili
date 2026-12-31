import SwiftUI
import AppKit
import SwiftliliKit

private struct CommentFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private struct CommentMediaPreview: Identifiable {
    enum Content {
        case note(title: String, body: String, images: [URL])
    }
    let id = UUID()
    let content: Content
}


struct CommentsView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: CommentsViewModel
    @State private var replyTarget: Comment?
    @State private var reveal: CommentReveal?
    @State private var workingCommentIDs: Set<Int64> = []
    @State private var pendingDeletion: Comment?
    @State private var feedback: CommentFeedback?
    @State private var mediaPreview: CommentMediaPreview?
    @State private var isLoadingNote = false
    /// 评论对象：视频（type=1）或动态（type=17）。
    /// 已经自动拉过回复的根评论（失败了不反复重试，留着按钮给用户点）。
    @State private var autoLoadedReplies: Set<Int64> = []
    let subject: CommentSubject
    /// 视频 / 动态的作者，他的评论带「UP 主」标记。
    var ownerMID: Int64?
    /// 标题区上方的额外间距：放在紧贴分隔线的容器（如评论 sheet）里时给排序切换器留出呼吸空间。
    var headerTopInset: CGFloat = 0

    private var rowInset: CGFloat { 14 }

    /// - Parameter model: 传入已有的评论数据时接着用（视频页从小窗回来），不传就自己新建。
    init(subject: CommentSubject, model: CommentsViewModel? = nil, ownerMID: Int64? = nil, headerTopInset: CGFloat = 0) {
        self.subject = subject
        self.ownerMID = ownerMID
        self.headerTopInset = headerTopInset
        _model = StateObject(wrappedValue: model ?? CommentsViewModel(accumulatesPages: true))
    }

    var body: some View {
        let rows = model.displayComments
        return VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, rowInset)
                .padding(.top, headerTopInset)
                .padding(.bottom, 2)

            // 评论列表是 AppKit 的原生绘制列表（`CommentList`）：每行一次画完、排版缓存，滚动时只搬运位图。
            ZStack {
                CommentList(
                    rows: rows.map(rowInput(for:)),
                    footer: listFooter,
                    actions: actions,
                    reveal: reveal,
                    pageRevision: model.pageRevision,
                    onNearEnd: { if !model.isNextPageFailed { loadNextPage() } }
                )
                if rows.isEmpty {
                    if let error = model.errorMessage {
                        VStack(spacing: 12) {
                            Text(error).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("重试") { Task { await model.reload(subject: subject) } }.buttonStyle(.pill)
                        }
                        .padding(.horizontal, 24)
                    } else if model.isLoading || model.pageRevision == 0 {
                        // 首次加载、换排序都是整页替换。
                        CommentsSkeleton().allowsHitTesting(false)
                    } else {
                        Text("还没有评论，来说第一句吧").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            CommentComposer(replyTarget: $replyTarget, onSubmit: submit) { error in
                feedback = CommentFeedback(title: "发送失败", message: error.localizedDescription)
            }
        }
        .task(id: subject) {
            autoLoadedReplies = []
            replyTarget = nil
            if model.loadedSubject != subject { await model.reload(subject: subject) }
        }
        // 没登录时只给第一页，登录后重新取，才能接着往下看。
        .onChange(of: appState.user?.id) { id in
            if id != nil, model.isPageLimitReached { Task { await model.reload(subject: subject) } }
        }
        .onChange(of: model.displayComments.map(\.rpid)) { _ in expandShortThreads() }
        .sheet(item: $mediaPreview) { preview in CommentMediaPreviewView(preview: preview) }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SwiftliliDebugNote"))) {
            if let cvid = $0.object as? String { openNote(cvid: cvid, fallback: "") }
        }
        #endif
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
                }
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        }
        .alert(item: $feedback) { value in
            Alert(title: Text(value.title), message: Text(value.message), dismissButton: .default(Text("好")))
        }
    }

    // MARK: 行数据与动作

    /// 回复不超过 3 条不折叠（与 iOS 一致）：列表接口没带全预览回复时，自动拉下来直接显示。
    private func expandShortThreads() {
        for comment in model.displayComments
        where (1...3).contains(comment.replyCount) && model.replies(for: comment).count < comment.replyCount
            && !autoLoadedReplies.contains(comment.rpid) {
            autoLoadedReplies.insert(comment.rpid)
            // 自动补的失败了不打扰，「查看全部」还在。
            Task {
                await model.loadMoreReplies(subject: subject, root: comment)
                if !model.displayComments.isEmpty { model.errorMessage = nil }
            }
        }
    }

    private func loadMoreReplies(_ comment: Comment) {
        Task {
            await model.loadMoreReplies(subject: subject, root: comment)
            guard let error = model.errorMessage else { return }
            model.errorMessage = nil
            feedback = CommentFeedback(title: "回复加载失败", message: error)
        }
    }

    private func loadNextPage() {
        guard model.canGoToNextPage, !model.isLoading else { return }
        Task { await model.goToNextPage(subject: subject) }
    }

    private func submit(_ content: ComposedContent, images: [ComposerImage], replyingTo target: Comment?) async throws {
        let sent = try await model.postComment(subject: subject, content: content, images: images, replyingTo: target)
        let root = target.map { $0.root == 0 ? $0.rpid : $0.root } ?? sent.rpid
        reveal = CommentReveal(root: root, id: sent.rpid)
    }

    private func rowInput(for comment: Comment) -> CommentRowInput {
        let replies = model.replies(for: comment)
        let total = comment.replyCount
        return CommentRowInput(
            root: comment,
            replies: replies,
            moreTitle: model.canLoadMoreReplies(for: comment)
                ? (model.isShowingFullReplies(for: comment) ? "加载更多回复" : "查看全部 \(total) 条回复") : nil,
            isLoadingMore: model.loadingReplyRoots.contains(comment.rpid),
            working: workingCommentIDs,
            isPinned: comment.rpid == model.pinnedReply?.rpid,
            ownerMID: ownerMID.map { String($0) },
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
                }
            },
            reply: { comment in
                guard appState.user != nil else { appState.isShowingLogin = true; return }
                replyTarget = comment
                reveal = CommentReveal(root: comment.root == 0 ? comment.rpid : comment.root, id: comment.rpid)
            },
            delete: { comment in pendingDeletion = comment },
            picture: { urls, index, rect, thumb in appState.lightbox = LightboxState(urls: urls, index: index, sourceRect: rect, thumbnail: thumb) },
            note: { cvid, fallback in openNote(cvid: cvid, fallback: fallback) },
            more: loadMoreReplies
        )
    }

    // MARK: 排序 / 列表末尾

    /// 上面已经有「评论 / 相关推荐」的切换器，排序只用文字区分，不再放一个同样的胶囊。
    private var header: some View {
        HStack(spacing: 4) {
            ForEach(CommentSort.allCases) { sort in
                let isSelected = model.sort == sort
                Button {
                    guard !isSelected else { return }
                    replyTarget = nil
                    Task { await model.reload(subject: subject, sort: sort) }
                } label: {
                    Text(sort.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, -6)      // 文字的左边与下面的头像对齐
    }

    private var listFooter: AnyView? {
        if model.displayComments.isEmpty { return nil }
        if model.isNextPageFailed {
            return AnyView(HStack(spacing: 10) {
                Text("加载失败").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("重试", action: loadNextPage).buttonStyle(.pill)
            }.frame(maxWidth: .infinity).padding(.vertical, 12))
        }
        if model.canGoToNextPage { return AnyView(CommentsSkeleton(rows: 3, fillsHeight: false)) }
        if model.isPageLimitReached, appState.user == nil { return AnyView(signInForMoreCommentsHint) }
        return nil
    }

    /// 未登录时 B 站只下发第一页评论，且不再给翻页游标（网页端同样如此，也会提示登录）。
    private var signInForMoreCommentsHint: some View {
        HStack(spacing: 9) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .foregroundStyle(Color.accentColor)
            Text("登录后可查看全部 \(Formatters.count(model.totalCount)) 条评论")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button("登录") { appState.isShowingLogin = true }
                .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    // MARK: 操作

    private func performCommentAction(_ comment: Comment, action: @escaping () async throws -> Void) {
        guard !workingCommentIDs.contains(comment.rpid) else { return }
        workingCommentIDs.insert(comment.rpid)
        Task {
            defer { workingCommentIDs.remove(comment.rpid) }
            do {
                try await action()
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

/// 固定在列表下方的输入栏：平时一行，点进去或正在回复时变高并出现工具和发送按钮。
private struct CommentComposer: View {
    @Binding var replyTarget: Comment?
    let onSubmit: (ComposedContent, [ComposerImage], Comment?) async throws -> Void
    let onFailure: (Error) -> Void

    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = ComposerModel()
    @StateObject private var editor = ComposerEditorController()

    private var isSignedIn: Bool { appState.user != nil }
    private var isExpanded: Bool {
        isSignedIn && (editor.isFocused || editor.isPicking || replyTarget != nil || !model.text.isEmpty || !model.images.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let target = replyTarget {
                HStack(spacing: 8) {
                    Text("回复 @\(target.member.uname)").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { replyTarget = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).pointerCursor()
                    .help("取消回复").accessibilityLabel("取消回复")
                }
                .padding(.leading, 2)
            }
            if isSignedIn {
                RichComposer(model: model, editor: editor, kind: .comment, placeholder: "说点什么…",
                             isExpanded: isExpanded, onCancel: { replyTarget = nil }) { sendButton }
            } else {
                loginField
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isExpanded)
        .onChange(of: replyTarget?.rpid) { id in if id != nil { editor.focus() } }
        .onChange(of: editor.isFocused) { appState.isTextInputFocused = $0 }
        .onDisappear { if editor.isFocused { appState.isTextInputFocused = false } }
    }

    private var loginField: some View {
        Button { appState.isShowingLogin = true } label: {
            Text("登录后参与评论").font(.system(size: 13)).foregroundStyle(.secondary)
                .padding(.horizontal, 13)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerCursor()
    }

    private var sendButton: some View {
        let canSend = model.canSubmit(.comment)
        return Button(action: submit) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(canSend || model.isSubmitting ? 1 : 0.4))
                if model.isSubmitting { ProgressView().controlSize(.small).colorScheme(.dark) } else {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSend)
        .help("发送（⌘↩）")
        .accessibilityLabel("发送")
    }

    private func submit() {
        guard model.canSubmit(.comment) else { return }
        let content = model.content, images = model.images, target = replyTarget
        model.isSubmitting = true
        Task {
            defer { model.isSubmitting = false }
            do {
                try await onSubmit(content, images, target)
                model.reset()
                if replyTarget?.rpid == target?.rpid { replyTarget = nil }
                // 发完收回一行。
                editor.resign()
            } catch { onFailure(error) }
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
                // 标题多半就是视频名，单看认不出是笔记。
                VStack(alignment: .leading, spacing: 3) {
                    Label("视频笔记", systemImage: "note.text")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                }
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
                            CachedAsyncImage(url: url, contentMode: .fit, showsStatus: true)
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
        case let .note(title, _, _): title
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
