import SwiftUI
import SwiftliliKit

/// 评论区（视频页的一个标签）：排序、分页累加、回复预览与展开、点赞。
/// 数据层 `CommentsViewModel` 与 macOS 版是同一份（`SwiftliliKit`）。
@MainActor
final class MobileCommentsModel: ObservableObject {
    let vm = CommentsViewModel()
    /// 手机上评论是"一直往下滚、不断加载"：把每一页累加起来（`vm` 自己一次只持有一页）。
    @Published private(set) var items: [Comment] = []
    @Published var message: String?
    @Published private(set) var hasLoaded = false
    /// 展开了全部回复的评论、自动补过回复的评论。放在这里而不是行里：格子会被复用，滚走再回来要还在。
    @Published var expandedReplies: Set<Int64> = []
    @Published var autoLoadedReplies: Set<Int64> = []
    /// 顶部输入框里还没发出去的内容。单独的对象：打字时不重算整个评论列表。
    let draft = ComposerModel()
    let editor = ComposerEditorController()
    /// 评论弹层开着。
    var isSheetOpen = false
    var isWriting: Bool { isSheetOpen || editor.isFocused || !draft.text.isEmpty || !draft.images.isEmpty }
    private var subject: CommentSubject?
    private var seenRevision = -1

    func note(_ cvid: String) async throws -> CommentNotePayload { try await vm.loadNote(cvid: cvid) }
    var sort: CommentSort { vm.sort }
    var total: Int { vm.totalCount }
    var isLoading: Bool { vm.isLoading }
    var canLoadMore: Bool { vm.canGoToNextPage }
    var pageLimitReached: Bool { vm.isPageLimitReached }

    func load(aid: Int64) async { await load(subject: .video(aid: aid)) }

    func load(subject: CommentSubject) async {
        guard !hasLoaded else { return }
        self.subject = subject
        #if DEBUG
        await DebugSlowLoad.wait()
        #endif
        await reload()
    }

    func reload(sort: CommentSort? = nil) async {
        guard let subject else { return }
        items = []; seenRevision = -1
        await vm.reload(subject: subject, sort: sort)
        absorb()
        // 中途被取消不算加载过，下次出现时重新请求。
        hasLoaded = !Task.isCancelled
    }

    func loadMore() async {
        guard let subject, vm.canGoToNextPage, !vm.isLoading else { return }
        await vm.goToNextPage(subject: subject)
        absorb()
    }

    private func absorb() {
        guard seenRevision != vm.pageRevision else { return }
        seenRevision = vm.pageRevision
        var known = Set(items.map(\.id))
        let fresh = vm.displayComments.filter { known.insert($0.id).inserted }
        items.append(contentsOf: fresh)
        if let error = vm.errorMessage, items.isEmpty { message = error }
    }

    func replies(_ comment: Comment) -> [Comment] { vm.replies(for: comment) }
    func canLoadMoreReplies(_ comment: Comment) -> Bool { vm.canLoadMoreReplies(for: comment) }
    func isLoadingReplies(_ comment: Comment) -> Bool { vm.loadingReplyRoots.contains(comment.rpid) }

    func loadReplies(_ comment: Comment) async {
        guard let subject else { return }
        // 开始时也要通知界面，加载中的骨架才出得来。
        objectWillChange.send()
        await vm.loadMoreReplies(subject: subject, root: comment)
        objectWillChange.send()
    }

    func like(_ comment: Comment) async {
        guard let subject else { return }
        do {
            try await vm.toggleLike(subject: subject, comment: comment)
            // 点赞改的是 `vm.comments`：同步回累加列表。
            let latest = Dictionary(uniqueKeysWithValues: vm.comments.map { ($0.id, $0) })
            items = items.map { latest[$0.id] ?? $0 }
        } catch {
            message = error.localizedDescription
        }
    }

    @Published var isSubmitting = false

    func post(_ content: ComposedContent, images: [ComposerImage], replyingTo target: Comment?) async -> Bool {
        guard let subject, !isSubmitting else { return false }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await vm.postComment(subject: subject, content: content, images: images, replyingTo: target)
            if target == nil, let inserted = vm.comments.first, !items.contains(where: { $0.id == inserted.id }) {
                items.insert(inserted, at: 0)
            } else {
                let latest = Dictionary(uniqueKeysWithValues: vm.comments.map { ($0.id, $0) })
                items = items.map { latest[$0.id] ?? $0 }
            }
            objectWillChange.send()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func delete(_ comment: Comment) async {
        guard let subject else { return }
        do {
            try await vm.deleteComment(subject: subject, comment: comment)
            if comment.root == 0 {
                items.removeAll { $0.rpid == comment.rpid }
            } else {
                let latest = Dictionary(uniqueKeysWithValues: vm.comments.map { ($0.id, $0) })
                items = items.map { item in
                    if let updated = latest[item.id] { return updated }
                    var copy = item
                    if copy.rpid == comment.root {
                        copy.replies.removeAll { $0.rpid == comment.rpid }
                        copy.replyCount = max(0, copy.replyCount - 1)
                    }
                    return copy
                }
            }
            objectWillChange.send()
        } catch {
            message = error.localizedDescription
        }
    }

    var errorText: String? { vm.errorMessage }
}

/// 评论区顶部的发评论框：点进去直接打字。
private struct InlineCommentComposer: View {
    let model: MobileCommentsModel
    @ObservedObject var draft: ComposerModel
    @ObservedObject var editor: ComposerEditorController
    let isLoggedIn: Bool
    /// 这里放不下（键盘会盖住）：改用弹层输入。
    let onBlocked: () -> Void

    var body: some View {
        // 平时只占一行；点进去或有草稿时才多出工具和按钮。
        let expanded = editor.isFocused || editor.isPicking || !draft.text.isEmpty || !draft.images.isEmpty
        let canSend = draft.canSubmit(.comment)
        return VStack(alignment: .leading, spacing: 0) {
            if isLoggedIn {
                RichComposer(model: draft, editor: editor, kind: .comment, placeholder: "发一条友善的评论…",
                             isExpanded: expanded) {
                    HStack(spacing: 14) {
                        Button("取消") { editor.resign() }
                            .foregroundStyle(.secondary)
                            .opacity(editor.isFocused ? 1 : 0)
                            .disabled(!editor.isFocused)
                        Button(action: send) {
                            Group {
                                if draft.isSubmitting { ProgressView().controlSize(.small) } else { Text("发送").fontWeight(.semibold) }
                            }
                            .frame(width: 56, height: 28)
                            .foregroundStyle(canSend ? .white : .secondary)
                            .background(canSend ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
                        }
                        .disabled(!canSend)
                    }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                }
            } else {
                Text("登录后发表评论…").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(KeyboardAvoider(active: editor.isFocused) {
            editor.resign()
            onBlocked()
        })
        .contentShape(Rectangle())
        .onTapGesture {
            if isLoggedIn { editor.focus() } else { model.message = "请先登录后再发表评论" }
        }
    }

    private func send() {
        guard draft.canSubmit(.comment) else { return }
        let content = draft.content, images = draft.images
        draft.isSubmitting = true
        Task {
            if await model.post(content, images: images, replyingTo: nil) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                draft.reset()
                editor.resign()
            }
            draft.isSubmitting = false
        }
    }
}

/// 整个评论区就是一个列表：`header` 随评论一起滚动，外面不要再套滚动视图。
struct CommentsList: View {
    @ObservedObject var model: MobileCommentsModel
    /// 还不知道评论对象（视频详情没到）时为 nil，显示骨架屏。
    let subject: CommentSubject?
    let currentUserID: Int64?
    /// 视频打不开，不会再有评论对象：不显示骨架屏，直接说明。
    var isUnavailable = false
    var header: AnyView?
    var contentTop: CGFloat = 0
    var bottomInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    var maxWidth: CGFloat = .infinity

    @State private var composerRequest: ComposerRequest?
    @State private var pendingDelete: Comment?
    @State private var openedNote: CommentNoteRequest?

    struct ComposerRequest: Identifiable {
        let id = UUID()
        /// nil = 直接评论（顶部的框放不下时才走弹层）。
        let replyingTo: Comment?
        /// 跟着这次请求走：页面刷新不能换掉它。直接评论时是顶部框的那份草稿。
        let draft: ComposerModel
    }

    /// 排序 + 发评论入口。排序只是两个文字，和上面的页面切换器分出主次。
    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 20) {
                ForEach(CommentSort.allCases, id: \.self) { sort in
                    Button {
                        guard model.sort != sort else { return }
                        Task { await model.reload(sort: sort) }
                    } label: {
                        Text(sort.title).font(.subheadline.weight(.semibold))
                            .foregroundStyle(model.sort == sort ? .primary : .secondary)
                            .frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.sort == sort ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 16)

            // 直接在框里输入。
            InlineCommentComposer(model: model, draft: model.draft, editor: model.editor, isLoggedIn: currentUserID != nil) {
                composerRequest = ComposerRequest(replyingTo: nil, draft: model.draft)
            }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
        }
    }

    var body: some View {
        RowCollection(
            items: subject == nil ? [] : model.items,
            key: { [AnyHashable($0.like), AnyHashable($0.action), AnyHashable($0.replyCount), AnyHashable($0.replies.count), AnyHashable(currentUserID)] },
            maxWidth: maxWidth, estimatedHeight: 120,
            contentTop: contentTop, bottomInset: bottomInset, trailingInset: trailingInset,
            header: AnyView(VStack(alignment: .leading, spacing: 0) {
                header
                // 评论对象还没到也先放好，免得骨架屏先贴顶、随后被顶下去。
                if !isUnavailable { controls.allowsHitTesting(subject != nil) }
            }),
            footer: subject != nil ? AnyView(footer) : isUnavailable
                ? AnyView(Text("视频无法打开，暂无评论").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30))
                : AnyView(CommentsSkeleton()),
            onNearEnd: { Task { await model.loadMore() } }
        ) { comment in
            VStack(spacing: 0) {
                CommentRowView(
                    model: model,
                    comment: comment,
                    currentUserID: currentUserID,
                    onReply: { target in
                        if currentUserID == nil {
                            model.message = "请先登录后再回复评论"
                        } else {
                            composerRequest = ComposerRequest(replyingTo: target, draft: ComposerModel())
                        }
                    },
                    onDelete: { target in
                        pendingDelete = target
                    },
                    onNote: { openedNote = $0 }
                )
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 64)
            }
            .id(comment.id)
        }
        .task(id: subject?.oid) { if let subject { await model.load(subject: subject) } }
        .onChange(of: composerRequest?.id) { model.isSheetOpen = $0 != nil }
        .sheet(item: $composerRequest) { req in
            CommentComposerSheet(
                replyingTo: req.replyingTo.map { ($0.member.uname, $0.content.message) },
                emotes: req.replyingTo?.content.emotes ?? [:],
                draft: req.draft,
                isSubmitting: model.isSubmitting
            ) { content, images in
                await model.post(content, images: images, replyingTo: req.replyingTo)
            }
            .presentationDetents([.height(300), .medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $openedNote) { request in
            CommentNoteSheet(request: request) { try await model.note($0) }
        }
        #if DEBUG
        .task {
            if let cvid = UserDefaults.standard.string(forKey: "debugNote") { openedNote = .init(cvid: cvid, fallback: "") }
        }
        #endif
        .alert("删除评论", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let target = pendingDelete {
                    pendingDelete = nil
                    Task { await model.delete(target) }
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("确定要删除这条评论吗？")
        }
        .alert("提示", isPresented: Binding(get: { model.message != nil },
                                          set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(model.message ?? "") }
    }

    @ViewBuilder private var footer: some View {
        if model.isLoading || !model.hasLoaded {
            if model.items.isEmpty { CommentsSkeleton() } else { CommentsSkeleton(count: 2).padding(.vertical, 12) }
        } else if let error = model.errorText, model.items.isEmpty {
            VStack(spacing: 8) {
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("重试") { Task { await model.reload() } }.buttonStyle(.bordered)
            }.frame(maxWidth: .infinity).padding(20)
        } else if model.items.isEmpty {
            Text("还没有评论").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
        } else if model.pageLimitReached, currentUserID == nil {
            Text("登录后可查看更多评论").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(20)
        } else if !model.canLoadMore {
            Text("没有更多了").font(.footnote).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(20)
        }
    }
}

struct CommentRowView: View {
    @ObservedObject var model: MobileCommentsModel
    let comment: Comment
    let currentUserID: Int64?
    let onReply: (Comment) -> Void
    let onDelete: (Comment) -> Void
    let onNote: (CommentNoteRequest) -> Void
    private var showAllReplies: Bool { model.expandedReplies.contains(comment.rpid) }
    private var triedAutoLoad: Bool { model.autoLoadedReplies.contains(comment.rpid) }

    private var isOwnComment: Bool {
        guard let currentUserID else { return false }
        return String(currentUserID) == comment.member.mid
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            avatar(comment.member.avatar, size: 36).opensUserPage(Int64(comment.member.mid))
            VStack(alignment: .leading, spacing: 6) {
                Text(comment.member.uname).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .opensUserPage(Int64(comment.member.mid))
                CommentText(content: comment.content)
                if !comment.content.pictures.isEmpty { pictures }
                if let cvid = comment.noteCVID, cvid != "0", !cvid.isEmpty { noteButton(cvid) }
                HStack(spacing: 16) {
                    Text(timeText).font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    if isOwnComment {
                        Button { onDelete(comment) } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除评论")
                    }
                    Button { onReply(comment) } label: {
                        Label("回复", systemImage: "bubble.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    Button { Task { await model.like(comment) } } label: {
                        HStack(spacing: 4) {
                            Image(comment.action == 1 ? "IconActionLikeFill" : "IconActionLike")
                                .renderingMode(.template).resizable().scaledToFit().frame(width: 15, height: 15)
                                .accessibilityHidden(true)
                            Text(comment.like > 0 ? Formatters.count(comment.like) : "赞")
                        }
                            .font(.caption)
                            .foregroundStyle(comment.action == 1 ? Color("AccentColor") : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((comment.action == 1 ? "取消点赞" : "点赞") + "，\(comment.like)")
                }
                if !model.replies(comment).isEmpty || comment.replyCount > 0 { repliesBox.padding(.top, 4) }
            }
        }
    }

    private var timeText: String {
        comment.replyControl?.timeDescription ?? Formatters.relativeDate(comment.ctime)
    }

    private func noteButton(_ cvid: String) -> some View {
        Button { onNote(CommentNoteRequest(cvid: cvid, fallback: comment.content.message)) } label: {
            HStack(spacing: 10) {
                Image(systemName: "note.text").foregroundStyle(Color("AccentColor"))
                VStack(alignment: .leading, spacing: 2) {
                    Text("视频笔记").font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                    Text("点按查看完整笔记").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: 280, minHeight: 44, alignment: .leading)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var pictures: some View {
        let columns = [GridItem(.adaptive(minimum: 90, maximum: 140), spacing: 6)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(Array(comment.content.pictures.enumerated()), id: \.element.id) { offset, picture in
                // 图片铺在固定大小的格子上：横图直接 scaledToFill 会撑出格子、互相压住。
                Color.clear
                    .frame(height: 100)
                    .overlay { CachedImage(url: URL(string: picture.source.replacingOccurrences(of: "http://", with: "https://")).map { ImageLightbox.thumbnail($0, width: 360) }, showsStatus: true) }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .lightboxSource("comment-\(comment.rpid)", index: offset)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let urls = comment.content.pictures.compactMap {
                            URL(string: $0.source.replacingOccurrences(of: "http://", with: "https://"))
                        }
                        ImageLightbox.present(urls: urls, index: offset, sourceID: "comment-\(comment.rpid)")
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("查看大图")
            }
        }
    }

    private var repliesBox: some View {
        let shown = showAllReplies ? model.replies(comment) : Array(model.replies(comment).prefix(3))
        // 回复的头像单独占一栏，名字和正文一起再缩进一级，和主评论分得开。
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(shown) { reply in
                let isOwnReply = currentUserID.map { String($0) == reply.member.mid } ?? false
                Button { onReply(reply) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        avatar(reply.member.avatar, size: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(reply.member.uname).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                            CommentText(content: reply.content, isReply: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button { onReply(reply) } label: {
                        Label("回复", systemImage: "bubble.right")
                    }
                    if isOwnReply {
                        Button(role: .destructive) { onDelete(reply) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            if model.isLoadingReplies(comment) || shown.isEmpty && comment.replyCount <= 3 && !triedAutoLoad {
                HStack(alignment: .top, spacing: 8) {
                    SkeletonCircle(size: 22)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 100, height: 10)
                        SkeletonBar(height: 10)
                        if shown.isEmpty { SkeletonBar(width: 150, height: 10) }
                    }
                }
                .padding(.vertical, 2)
                .skeleton()
            } else if !showAllReplies && comment.replyCount > 3 && comment.replyCount > shown.count
                        || showAllReplies && model.canLoadMoreReplies(comment) || shown.isEmpty {
                Button(showAllReplies ? "查看更多回复" : "共 \(comment.replyCount) 条回复 ›") {
                    model.expandedReplies.insert(comment.rpid)
                    Task { await model.loadReplies(comment) }
                }
                .font(.footnote).buttonStyle(.plain).foregroundStyle(Color("AccentColor"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 回复不超过 3 条：不折叠。列表接口没带预览回复时，自动把它们拉下来直接显示。
        .task {
            guard !triedAutoLoad, comment.replyCount <= 3,
                  model.replies(comment).count < comment.replyCount else { return }
            model.autoLoadedReplies.insert(comment.rpid)
            // 单独的 Task：行滚出屏幕会取消 `.task`，但已经开始的请求要拉完。
            await Task { await model.loadReplies(comment) }.value
        }
    }
}

/// 回复某条评论的弹层。直接评论平时在列表顶部的框里输入，那里放不下时也用它。
struct CommentComposerSheet: View {
    /// 回复的是谁、原话。
    let replyingTo: (name: String, message: String)?
    /// 原话里表情占位对应的图。
    var emotes: [String: Comment.Content.Emote] = [:]
    let isSubmitting: Bool
    let onSubmit: (ComposedContent, [ComposerImage]) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model: ComposerModel
    @StateObject private var editor = ComposerEditorController()

    init(replyingTo: (name: String, message: String)?, emotes: [String: Comment.Content.Emote] = [:], draft: ComposerModel, isSubmitting: Bool,
         onSubmit: @escaping (ComposedContent, [ComposerImage]) async -> Bool) {
        self.replyingTo = replyingTo
        self.emotes = emotes
        self.isSubmitting = isSubmitting
        self.onSubmit = onSubmit
        _model = ObservedObject(wrappedValue: draft)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let replyingTo {
                        HStack(spacing: 6) {
                            Text("回复 @\(replyingTo.name)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color("AccentColor"))
                            EmoteText(message: replyingTo.message, emotes: emotes, height: 15)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    RichComposer(model: model, editor: editor, kind: .comment,
                                 placeholder: replyingTo.map { "回复 @\($0.name)…" } ?? "发一条友善的评论…",
                                 lines: 3...6) { EmptyView() }
                        .padding(12)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .background(KeyboardAvoider(active: editor.isFocused))
                        .contentShape(Rectangle())
                        .onTapGesture { editor.focus() }
                }
                .sheetContentMargins()
                .padding(.top, 8)
            }
            .navigationTitle(replyingTo == nil ? "发表评论" : "回复评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let content = model.content, images = model.images
                        model.isSubmitting = true
                        Task {
                            let ok = await onSubmit(content, images)
                            model.isSubmitting = false
                            if ok {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                model.reset()
                                dismiss()
                            }
                        }
                    } label: {
                        if model.isSubmitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("发送").fontWeight(.semibold)
                        }
                    }
                    .disabled(!model.canSubmit(.comment) || isSubmitting)
                }
            }
            .onAppear { editor.focus() }
        }
    }
}

/// 评论正文：文字 + 内嵌表情（`[doge]` 换成图片）。
struct CommentText: View {
    let content: Comment.Content
    /// 楼中楼预览：小一号字。
    var isReply = false

    var body: some View {
        EmoteText(message: content.message, emotes: content.emotes, height: isReply ? 17 : 20)
            .font(isReply ? .footnote : .subheadline)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 带行内表情的文字，评论和动态共用。字体由外面给。
struct EmoteText: View {
    let message: String
    let emotes: [String: Comment.Content.Emote]
    var lead: Text?
    /// 小表情的高度，大表情按比例放大。
    var height: CGFloat = 20
    @State private var images: [String: UIImage] = [:]
    @State private var failed: Set<String> = []

    var body: some View {
        composed.task(id: message) { await loadEmotes() }
    }

    private var composed: Text {
        EmotePiece.split(message, emotes: emotes).reduce(lead ?? Text(verbatim: "")) { result, piece in
            switch piece {
            case .text(let string):
                return result + Text(verbatim: string)
            case .emote(let key, let emote):
                let height = emote.size == 1 ? height : (height * 1.8).rounded()
                // 缓存里有的第一帧就显示；还没到的用同样大小的透明图占位，图片到了行高不变。
                let image = images[key] ?? Self.url(emote).flatMap { EmoteCache.shared.object(forKey: $0 as NSURL) }
                    ?? (failed.contains(key) ? nil : EmoteCache.blank)
                guard let image else { return result + Text(verbatim: key).foregroundColor(.secondary) }
                // 内嵌图片默认坐在基线上、整体偏高：下沉一点，让表情与文字视觉居中。
                return result + Text(Image(uiImage: image.scaled(toHeight: height))).baselineOffset(-height * 0.2)
            }
        }
    }

    private func loadEmotes() async {
        for (key, emote) in emotes where images[key] == nil {
            guard let url = Self.url(emote) else { failed.insert(key); continue }
            if let cached = EmoteCache.shared.object(forKey: url as NSURL) { images[key] = cached; continue }
            if let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) {
                EmoteCache.shared.setObject(image, forKey: url as NSURL)
                images[key] = image
            } else if !Task.isCancelled {
                failed.insert(key)
            }
        }
    }

    private static func url(_ emote: Comment.Content.Emote) -> URL? {
        URL(string: emote.url.replacingOccurrences(of: "http://", with: "https://"))
    }
}

private enum EmoteCache {
    nonisolated(unsafe) static let blank = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }

    nonisolated(unsafe) static let shared: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>(); cache.countLimit = 300; return cache
    }()
}

private extension UIImage {
    /// `Text(Image)` 按位图的点尺寸排版：先缩到目标高度。
    func scaled(toHeight height: CGFloat) -> UIImage {
        guard size.height > 0 else { return self }
        let target = CGSize(width: size.width * height / size.height, height: height)
        return UIGraphicsImageRenderer(size: target).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}

@ViewBuilder
func avatar(_ urlString: String, size: CGFloat) -> some View {
    CachedImage(url: URL(string: urlString.replacingOccurrences(of: "http://", with: "https://")),
                placeholder: Color.secondary.opacity(0.2), shimmers: true)
        .frame(width: size, height: size).clipShape(Circle())
}
