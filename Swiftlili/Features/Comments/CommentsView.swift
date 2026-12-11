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
    @State private var draft = ""
    @State private var replyTarget: Comment?
    @State private var isSubmitting = false
    @State private var workingCommentIDs: Set<Int64> = []
    @State private var pendingDeletion: Comment?
    @State private var feedback: CommentFeedback?
    @State private var mediaPreview: CommentMediaPreview?
    @State private var isLoadingNote = false
    @State private var composerFocused = false
    /// 行内回复框的输入与焦点。与顶部的"发表新评论"分开：回复就在被回复的那条评论底下写，
    /// 不用再翻回列表顶部。
    @State private var replyDraft = ""
    @State private var replyComposerFocused = false
    /// 评论对象：视频（type=1）或动态（type=17）。
    let subject: CommentSubject
    let paneWidth: CGFloat
    /// 放在圆角卡片里时为 true：评论区自己的底色换成卡片底色，不然会在卡片里露出一块不一样的灰。
    var embeddedInCard = false
    private var surface: Color { embeddedInCard ? AppTheme.cardBackground : AppTheme.background }

    /// 栏宽很窄（视频页右侧栏只有导航栏那么宽）时的紧凑排版：
    /// 头部上下两行、头像缩小、回复不带头像、操作行分两行，免得字被挤成一列一列的。
    private var isCompact: Bool { paneWidth < 280 }
    private var rowInset: CGFloat { isCompact ? 10 : 16 }
    /// 评论正文与头像左缘的缩进（回复整块也按这个缩进）。
    private var replyIndent: CGFloat { isCompact ? 36 : 50 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, isCompact ? 12 : 18)
                .padding(.vertical, isCompact ? 10 : 14)

            Divider()

            ScrollViewReader { proxy in
                List {
                    commentComposer
                        .id("comments-list-top")
                        .listRowInsets(EdgeInsets(top: 12, leading: rowInset, bottom: 8, trailing: rowInset))
                        .listRowBackground(surface)

                    ForEach(model.displayComments) { comment in
                        // 每条评论是一个独立的"相等即跳过"的单元：打字、点赞别的评论、
                        // appState 变化这些让 CommentsView 重算的事，不会把没变的评论行也重算一遍。
                        EquatableCommentRow(key: rowKey(for: comment)) {
                            rootComment(comment)
                        }
                        .equatable()
                        .listRowInsets(EdgeInsets(top: 0, leading: rowInset, bottom: 0, trailing: rowInset))
                        .listRowBackground(surface)
                    }

                    if model.displayComments.isEmpty, !model.isLoading, model.errorMessage == nil {
                        Text("还没有评论，来发表第一条评论吧")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 34)
                            .listRowBackground(surface)
                    }

                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                            .padding(16)
                            .listRowBackground(surface)
                    }
                }
                .listStyle(.plain)
                .background(surface)
                .overlay {
                    if model.isLoading {
                        ZStack {
                            surface.opacity(model.displayComments.isEmpty ? 0.9 : 0.68)
                            ProgressView("正在加载评论…")
                                .controlSize(.small)
                        }
                    }
                }
                .onChange(of: model.pageRevision) { _ in
                    proxy.scrollTo("comments-list-top", anchor: .top)
                }
                // 点"回复"后行内回复框会撑高这一行，可能落在可视区外：等布局完成后把这一行挪进视野。
                .onChange(of: replyTarget?.rpid) { _ in
                    guard let target = replyTarget else { return }
                    let rootID = target.root == 0 ? target.rpid : target.root
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(rootID, anchor: .center)
                        }
                    }
                }
            }

            if model.isPageLimitReached {
                signInForMoreCommentsHint
            }

            Divider()
            pagination
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
        }
        .background(surface)
        .task(id: subject) { await model.reload(subject: subject) }
        .onChange(of: composerFocused) { _ in
            appState.isTextInputFocused = composerFocused || replyComposerFocused
        }
        .onChange(of: replyComposerFocused) { _ in
            appState.isTextInputFocused = composerFocused || replyComposerFocused
        }
        .onDisappear {
            if composerFocused || replyComposerFocused { appState.isTextInputFocused = false }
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
                    try await model.deleteComment(subject: subject, comment: comment)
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

    /// 可选中文本的选中高亮色（见 VideoDetailView 同名属性说明）。
    private var systemSelectionTint: Color { Color(nsColor: .controlAccentColor) }

    private var header: some View {
        Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("评论")
                            .font(.system(size: 16, weight: .semibold))
                        Text("\(Formatters.count(model.totalCount)) 条")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer(minLength: 0)
                    }
                    sortPills(fill: true)
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("评论")
                            .font(.system(size: 20, weight: .semibold))
                        Text("共 \(Formatters.count(model.totalCount)) 条")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    sortPills(fill: false)
                }
            }
        }
        .foregroundStyle(AppTheme.primaryText)
    }

    private func sortPills(fill: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(CommentSort.allCases) { sort in
                Button {
                    guard model.sort != sort else { return }
                    Task { await model.reload(subject: subject, sort: sort) }
                } label: {
                    Text(sort.title)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .padding(.horizontal, fill ? 0 : 11)
                        .frame(height: fill ? 26 : 28)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.sort == sort ? Color.white : AppTheme.secondaryText)
                .background(
                    model.sort == sort ? Color.accentColor : Color.clear,
                    in: Capsule()
                )
            }
        }
        .padding(3)
        .background(AppTheme.hover, in: Capsule())
    }

    private var pagination: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)

            pageNavigationButton(symbol: "chevron.left", tooltip: "上一页") {
                Task { await model.goToPreviousPage(subject: subject) }
            }
            .disabled(!model.canGoToPreviousPage || model.isLoading)

            pageNavigationButton(symbol: "chevron.right", tooltip: "下一页") {
                Task { await model.goToNextPage(subject: subject) }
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
                .pointerCursor()
        .help(tooltip)
    }

    /// 未登录时 B 站只下发第一页评论，且不再给翻页游标（网页端同样如此，
    /// 也会提示登录）。这里照做：明确告诉用户原因，而不是把"只有几条"当成全部。
    private var signInForMoreCommentsHint: some View {
        HStack(spacing: 9) {
            Image(systemName: appState.user == nil ? "person.crop.circle.badge.exclamationmark" : "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(appState.user == nil ? Color.accentColor : AppTheme.secondaryText)

            Text(appState.user == nil
                 ? "登录后可查看全部 \(Formatters.count(model.totalCount)) 条评论"
                 : "当前只加载了部分评论（共 \(Formatters.count(model.totalCount)) 条）")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 6)

            if appState.user == nil {
                Button("登录") { appState.isShowingLogin = true }
                    .buttonStyle(.plain)
                .pointerCursor()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .help("扫码登录后可查看全部评论")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var commentComposer: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 10) {
                CommentTextEditor(
                    text: $draft,
                    isFocused: $composerFocused,
                    isEditable: appState.user != nil && !isSubmitting,
                    placeholder: appState.user == nil ? "登录后参与评论" : "友善地发表一条评论…"
                )
                .frame(height: isCompact ? 60 : 72)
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
                    .controlSize(isCompact ? .regular : .large)
                    .disabled(isSubmitting || (appState.user != nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
    }

    /// 这一行**会影响渲染的全部输入**。键相等就跳过这一行的 body，所以凡是 `rootComment`
    /// 里读到的、会变的东西都必须在这里：评论内容本身发布后不会变，会变的是点赞状态与数量、
    /// 回复列表、展开 / 加载状态、正在操作的评论、笔记加载中、当前用户、排版。
    private func rowKey(for comment: Comment) -> CommentRowKey {
        let replies = model.replies(for: comment)
        return CommentRowKey(
            rpid: comment.rpid,
            like: comment.like,
            action: comment.action,
            replyCount: comment.replyCount,
            replies: replies.map { CommentRowKey.Reply(rpid: $0.rpid, like: $0.like, action: $0.action) },
            canLoadMoreReplies: model.canLoadMoreReplies(for: comment),
            isLoadingReplies: model.loadingReplyRoots.contains(comment.rpid),
            workingIDs: Set(([comment.rpid] + replies.map(\.rpid)).filter { workingCommentIDs.contains($0) }),
            isLoadingNote: isLoadingNote,
            replyTargetHere: ([comment.rpid] + replies.map(\.rpid)).contains(replyTarget?.rpid ?? -1) ? replyTarget?.rpid : nil,
            isSubmitting: isSubmitting,
            userID: appState.user?.id,
            isCompact: isCompact,
            paneWidth: paneWidth
        )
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
                            if !isCompact { Divider().padding(.leading, 39) } else { Divider() }
                        }
                    }
                }
                .padding(.horizontal, isCompact ? 8 : 13)
                .padding(.vertical, 3)
                .background(AppTheme.hover.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                .padding(.leading, replyIndent)
            }

            if model.canLoadMoreReplies(for: comment) {
                Button {
                    Task { await model.loadMoreReplies(subject: subject, root: comment) }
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
                .pointerCursor()
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.leading, replyIndent)
                .padding(.top, 8)
                .disabled(model.loadingReplyRoots.contains(comment.rpid))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 17)
    }

    private func commentBody(_ comment: Comment, isReply: Bool) -> some View {
        // 紧凑排版里回复不放头像：回复整块已经缩进，再放头像正文就只剩一条窄缝。
        let showsAvatar = !(isCompact && isReply)
        let avatarSize: CGFloat = isCompact ? 28 : (isReply ? 30 : 38)
        return HStack(alignment: .top, spacing: isCompact ? 8 : (isReply ? 9 : 12)) {
            if showsAvatar {
            Button {
                if let mid = Int64(comment.member.mid), mid > 0 { appState.openUser(mid) }
            } label: {
                CachedAsyncImage.avatar(
                    url: secureURL(comment.member.avatar),
                    pointSize: avatarSize
                )
                    .frame(width: avatarSize, height: avatarSize)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
                .pointerCursor()
            }
            // No `.help` here on purpose. Each tooltip is an NSTrackingArea, and
            // AppKit recomputes every tracking area inside a scroll view each
            // time the clip view's bounds change - i.e. on every wheel tick, for
            // every comment row currently realised.

            VStack(alignment: .leading, spacing: 7) {
                Text(comment.member.uname)
                    .font(.system(size: isReply ? 12 : 13, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)

                if !comment.content.message.isEmpty {
                    commentMessage(comment.content.message, emotes: comment.content.emotes, isReply: isReply)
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
                .pointerCursor()
                    .disabled(isLoadingNote)
                }

                // 紧凑排版把时间单独放一行，回复 / 点赞 / 删除放下一行，免得挤出栏外。
                if isCompact {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(commentTime(comment)).lineLimit(1)
                        HStack(spacing: 12) { commentActionButtons(comment) }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .disabled(workingCommentIDs.contains(comment.rpid))
                    .opacity(workingCommentIDs.contains(comment.rpid) ? 0.55 : 1)
                } else {
                    HStack(spacing: 14) {
                        Text(commentTime(comment))
                        commentActionButtons(comment)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .disabled(workingCommentIDs.contains(comment.rpid))
                    .opacity(workingCommentIDs.contains(comment.rpid) ? 0.55 : 1)
                }

                if replyTarget?.rpid == comment.rpid {
                    inlineReplyComposer(for: comment)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, isReply ? 9 : 2)
    }

    /// 评论操作：回复 / 点赞 / （自己的评论）删除。
    @ViewBuilder
    private func commentActionButtons(_ comment: Comment) -> some View {
        Button("回复") { beginReply(to: comment) }
            .buttonStyle(.plain)
            .pointerCursor()
        Button {
            guard appState.user != nil else {
                feedback = CommentFeedback(title: "需要登录", message: "请先登录后再点赞评论")
                return
            }
            performCommentAction(comment) {
                try await model.toggleLike(subject: subject, comment: comment)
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
        .pointerCursor()
        if isOwnComment(comment) {
            Button("删除") { pendingDeletion = comment }
                .buttonStyle(.plain)
                .pointerCursor()
                .foregroundStyle(.red.opacity(0.85))
        }
    }

    /// 可选中文字是评论行里最贵的东西：每个允许选中的 `Text` 都带一套自己的选择机制，
    /// 列表是懒加载的，这笔开销就落在捲动的时候。
    ///
    /// 所以**默认关闭**，改用右键菜单的「复制评论」取文字。想恢复成可直接划选：
    /// `defaults write life.vae.Swiftlili commentTextSelectionEnabled -bool YES`，重启生效。
    ///
    /// 键名特意换成了 `...Enabled`：旧键 `commentTextSelection` 的默认值是"开"，
    /// 已经有机器上存着旧值 `1`，沿用旧键会让新的默认值永远不生效。
    @ViewBuilder
    private func commentMessage(
        _ message: String,
        emotes: [String: Comment.Content.Emote],
        isReply: Bool
    ) -> some View {
        let fontSize: CGFloat = isReply ? 13.5 : 14.5
        let text = CommentEmoteText(message: message, emotes: emotes, fontSize: fontSize)
            .font(.system(size: fontSize))
            .foregroundStyle(AppTheme.primaryText)
            .lineSpacing(4)
        if Self.isCommentTextSelectable {
            text.textSelection(.enabled).tint(systemSelectionTint)
        } else {
            text.contextMenu {
                Button("复制评论") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(message, forType: .string)
                }
            }
        }
    }

    private static let isCommentTextSelectable =
        UserDefaults.standard.object(forKey: "commentTextSelectionEnabled") as? Bool ?? false

    @ViewBuilder
    private func commentPictures(
        _ pictures: [Comment.Content.Picture],
        isReply: Bool
    ) -> some View {
        let availableWidth = commentMediaWidth(isReply: isReply)
        // 先把解析得出 URL 的图片挑出来。
        // 旧实现是"在渲染时 if let"：单图那条 URL 解析失败时会掉进多图分支，
        // 而多图分支同样解析失败，于是**渲染一片空白**，既没有占位也没有提示。
        let valid = pictures.compactMap { picture -> (Comment.Content.Picture, URL)? in
            guard let url = secureURL(picture.source) else { return nil }
            return (picture, url)
        }

        if valid.isEmpty {
            if !pictures.isEmpty {
                // 有图但一张都取不到地址：明确说一句，不要静默留白。
                Text("图片无法显示")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryText)
                    .padding(.vertical, 3)
            }
        } else if valid.count == 1, let (picture, url) = valid.first {
            pictureButton(
                url: url,
                width: availableWidth,
                height: singlePictureHeight(picture, width: availableWidth)
            )
                .padding(.vertical, 2)
        } else {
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
                ForEach(valid, id: \.0.id) { _, url in
                    pictureButton(url: url, width: cellWidth, height: cellWidth * 0.78)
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
        let horizontalChrome: CGFloat = isCompact ? (isReply ? 92 : 56) : (isReply ? 158 : 96)
        return max(isCompact ? 80 : 120, min(320, paneWidth - horizontalChrome))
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
                .pointerCursor()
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
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await model.postComment(subject: subject, message: message, replyingTo: nil)
                draft = ""
                feedback = CommentFeedback(title: "发送成功", message: "评论已发布")
            } catch {
                feedback = CommentFeedback(title: "发送失败", message: error.localizedDescription)
            }
        }
    }

    /// 行内回复：发到 `replyTarget` 底下。
    private func submitReply() {
        guard !isSubmitting, appState.user != nil, let target = replyTarget else { return }
        let message = replyDraft
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                try await model.postComment(subject: subject, message: message, replyingTo: target)
                replyDraft = ""
                replyTarget = nil
                replyComposerFocused = false
                feedback = CommentFeedback(title: "发送成功", message: "回复已发布")
            } catch {
                feedback = CommentFeedback(title: "发送失败", message: error.localizedDescription)
            }
        }
    }

    private func beginReply(to comment: Comment) {
        guard replyTarget?.rpid != comment.rpid else {
            replyComposerFocused = true
            return
        }
        replyTarget = comment
        replyComposerFocused = true
    }

    private func cancelReply() {
        replyTarget = nil
        replyDraft = ""
        replyComposerFocused = false
    }

    /// 写在被回复评论底下的回复框。
    private func inlineReplyComposer(for comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CommentTextEditor(
                text: $replyDraft,
                isFocused: $replyComposerFocused,
                isEditable: appState.user != nil && !isSubmitting,
                placeholder: appState.user == nil ? "登录后参与评论" : "回复 @\(comment.member.uname)…"
            )
            .frame(height: isCompact ? 58 : 66)
            .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("取消") { cancelReply() }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                Button(appState.user == nil ? "登录" : (isSubmitting ? "发送中…" : "回复")) {
                    if appState.user == nil {
                        appState.isShowingLogin = true
                    } else {
                        submitReply()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .controlSize(.small)
                .disabled(isSubmitting || (appState.user != nil && replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(.top, 2)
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


/// 评论正文，把 `[doge]` 这类占位文本换成 B 站表情图。
///
/// 做法是 `Text` 拼接：文字段用 `Text(String)`，表情用 `Text(Image(nsImage:))`，
/// 这样表情是**行内**的，跟文字一起换行、一起被选中。`Text` 里的图片按
/// `NSImage.size` 的点尺寸画，所以下面把图缩成"字号的若干倍"再放进去。
///
/// 表情图是异步取的：没取到之前先显示原来的占位文本，取到后再替换，
/// 没有表情的评论完全不走这条路，开销不变。
private struct CommentEmoteText: View {
    let message: String
    let emotes: [String: Comment.Content.Emote]
    let fontSize: CGFloat

    @State private var images: [String: NSImage] = [:]

    private static let placeholder = try? NSRegularExpression(pattern: "\\[[^\\[\\]]+\\]")

    /// 正文里真正有对应图片地址的表情名，按出现顺序。
    private var emoteNames: [String] {
        guard !emotes.isEmpty, let regex = Self.placeholder else { return [] }
        let ns = message as NSString
        return regex.matches(in: message, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
            .filter { emotes[$0] != nil }
    }

    var body: some View {
        let names = emoteNames
        if names.isEmpty {
            Text(message)
        } else {
            composed
                .task(id: names) { await loadImages(for: names) }
        }
    }

    private var composed: Text {
        guard let regex = Self.placeholder else { return Text(message) }
        let ns = message as NSString
        var result = Text("")
        var cursor = 0
        for match in regex.matches(in: message, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range)
            guard let image = images[name] else { continue }   // 没取到：留在文字段里原样显示
            if match.range.location > cursor {
                result = result + Text(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            // 往下压一点，让图片垂直居中在文字的 x-height 附近。
            result = result + Text(Image(nsImage: image)).baselineOffset(-fontSize * 0.22)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result = result + Text(ns.substring(from: cursor))
        }
        return result
    }

    private func loadImages(for names: [String]) async {
        for name in Set(names) where images[name] == nil {
            guard let emote = emotes[name], let url = Self.secureURL(emote.url) else { continue }
            let points = fontSize * (emote.size >= 2 ? 2.4 : 1.45)
            // 按 3 倍像素取，Retina 下也清楚。
            guard let loaded = try? await ImageRepository.shared.image(
                for: url,
                maximumPixelSize: Int((points * 3).rounded(.up))
            ) else { continue }
            let sized = (loaded.copy() as? NSImage) ?? loaded
            sized.size = NSSize(width: points, height: points)
            images[name] = sized
        }
    }

    private static func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}


/// 评论行的"相等键"，见 `CommentsView.rowKey(for:)`。
private struct CommentRowKey: Equatable {
    struct Reply: Equatable {
        let rpid: Int64
        let like: Int
        let action: Int
    }
    let rpid: Int64
    let like: Int
    let action: Int
    let replyCount: Int
    let replies: [Reply]
    let canLoadMoreReplies: Bool
    let isLoadingReplies: Bool
    let workingIDs: Set<Int64>
    let isLoadingNote: Bool
    /// 行内回复框开在这一行的哪条评论底下（不在这一行就是 nil）。
    let replyTargetHere: Int64?
    let isSubmitting: Bool
    let userID: Int64?
    let isCompact: Bool
    let paneWidth: CGFloat
}

/// 键相等就不重算内容的包装。内容闭包捕获的是创建它时的 `CommentsView`，
/// 动作里写的 `@State` / 模型都指向同一份存储，闭包过期不影响行为；
/// 而渲染用的输入全在 `key` 里，变了就会换上新的闭包。
private struct EquatableCommentRow<Content: View>: View, Equatable {
    let key: CommentRowKey
    let content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    var body: some View { content() }
}
