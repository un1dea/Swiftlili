import Foundation
import SwiftliliKit

public enum CommentSort: Int, CaseIterable, Identifiable {
    case hottest = 3
    case newest = 2

    public var id: Int { rawValue }
    public var title: String { self == .hottest ? "最热" : "最新" }
}

@MainActor
public final class CommentsViewModel: ObservableObject {
    @Published public private(set) var comments: [Comment] = []
    @Published public private(set) var pinnedReply: Comment?
    @Published public private(set) var totalCount = 0
    @Published public private(set) var sort: CommentSort = .hottest
    @Published public private(set) var expandedReplies: [Int64: [Comment]] = [:]
    @Published public private(set) var loadingReplyRoots: Set<Int64> = []
    @Published public private(set) var currentPage = 1
    @Published public private(set) var pageRevision = 0
    /// 服务端只给了一页、却声称还有很多条 —— 这是未登录会话被降级的特征。
    @Published public private(set) var isPageLimitReached = false
    @Published public var isLoading = false
    @Published public var errorMessage: String?

    public init() {}

    private var loadGeneration = 0
    /// 每页请求要带的 `pagination_str.offset`（原样回传上一页的 next_offset）。
    private var pageOffsets: [Int: String] = [1: ""]
    private var pageCache: [Int: [Comment]] = [:]
    private var replyPages: [Int64: Int] = [:]
    private var replyTotals: [Int64: Int] = [:]

    /// 真正要渲染的列表：置顶评论排在前面，并按 rpid 去重
    /// （置顶那条是单独下发的，可能同时出现在分页流里）。
    public var displayComments: [Comment] {
        var result: [Comment] = []
        var seen: Set<Int64> = []
        if let pinnedReply, seen.insert(pinnedReply.id).inserted {
            result.append(pinnedReply)
        }
        for comment in comments where seen.insert(comment.id).inserted {
            result.append(comment)
        }
        return result
    }

    /// 未登录时服务端会把评论截断在第一页且不再给游标，
    /// 这种情况下必须提示用户，而不是当作"就这么多"。

    public var canGoToPreviousPage: Bool { currentPage > 1 }
    public var canGoToNextPage: Bool { pageOffsets[currentPage + 1] != nil }


    public func reload(subject: CommentSubject, sort: CommentSort? = nil) async {
        if let sort { self.sort = sort }
        loadGeneration += 1
        comments = []
        pinnedReply = nil
        expandedReplies = [:]
        loadingReplyRoots = []
        replyPages = [:]
        replyTotals = [:]
        currentPage = 1
        pageOffsets = [1: ""]
        pageCache = [:]
        isPageLimitReached = false
        isLoading = false
        errorMessage = nil
        await showPageByLoading(1, subject: subject)
    }

    public func goToPage(_ page: Int, subject: CommentSubject) async {
        guard page > 0, !isLoading else { return }
        if let cached = pageCache[page] {
            showPage(page, comments: cached)
            return
        }
        guard pageOffsets[page] != nil else { return }
        await showPageByLoading(page, subject: subject)
    }

    private func showPageByLoading(_ page: Int, subject: CommentSubject) async {
        guard let offset = pageOffsets[page] else { return }
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration { isLoading = false }
        }
        do {
            let response = try await APIClient.shared.send(
                CommentsEndpoint(
                    subject: subject,
                    offset: offset,
                    mode: sort.rawValue,
                    isFirstPage: page == 1
                )
            )
            guard generation == loadGeneration else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known: Set<Int64> = []
            let pageComments = data.replies.filter { known.insert($0.id).inserted }
            pageCache[page] = pageComments
            totalCount = data.cursor.allCount
            if page == 1 { pinnedReply = data.pinnedReply }
            // 只有拿到非空 next_offset 才认为还有下一页。
            // 未登录时服务端给 is_end=true 且 pagination_reply={}，
            // 这里会走 else 分支并标记"到底了"，由 UI 去提示登录。
            if let nextOffset = data.cursor.nextOffset {
                pageOffsets[page + 1] = nextOffset
                isPageLimitReached = false
            } else {
                pageOffsets.removeValue(forKey: page + 1)
                // 正常翻到最后一页同样是 is_end=true。只有第一页就结束、且拿到的条数（含楼中楼）
                // 少于总数时才像是被截断；是否提示登录还要由界面结合登录状态决定。
                let received = (pageComments + [data.pinnedReply].compactMap { $0 })
                    .reduce(0) { $0 + 1 + $1.replyCount }
                isPageLimitReached = data.cursor.isEnd && page == 1 && totalCount > received
            }
            showPage(page, comments: pageComments)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func goToPreviousPage(subject: CommentSubject) async {
        guard canGoToPreviousPage else { return }
        await goToPage(currentPage - 1, subject: subject)
    }

    public func goToNextPage(subject: CommentSubject) async {
        guard canGoToNextPage else { return }
        await goToPage(currentPage + 1, subject: subject)
    }

    private func showPage(_ page: Int, comments: [Comment]) {
        self.comments = comments
        currentPage = page
        expandedReplies = [:]
        loadingReplyRoots = []
        replyPages = [:]
        replyTotals = [:]
        errorMessage = nil
        pageRevision += 1
    }

    public func replies(for comment: Comment) -> [Comment] {
        expandedReplies[comment.rpid] ?? comment.replies
    }

    public func canLoadMoreReplies(for comment: Comment) -> Bool {
        let displayedCount = replies(for: comment).count
        let total = replyTotals[comment.rpid] ?? comment.replyCount
        return displayedCount < total
    }

    public func loadMoreReplies(subject: CommentSubject, root: Comment) async {
        guard !loadingReplyRoots.contains(root.rpid) else { return }
        loadingReplyRoots.insert(root.rpid)
        defer { loadingReplyRoots.remove(root.rpid) }
        let page = (replyPages[root.rpid] ?? 0) + 1
        do {
            let response = try await APIClient.shared.send(
                CommentRepliesEndpoint(subject: subject, root: root.rpid, page: page)
            )
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let existing = page == 1 ? [] : (expandedReplies[root.rpid] ?? [])
            let known = Set(existing.map(\.id))
            expandedReplies[root.rpid] = existing + data.replies.filter { !known.contains($0.id) }
            replyPages[root.rpid] = page
            replyTotals[root.rpid] = data.page.count
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func postComment(subject: CommentSubject, message: String, replyingTo target: Comment?) async throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw APIError.server(code: -1, message: "评论内容不能为空")
        }
        let root = target.map { $0.root == 0 ? $0.rpid : $0.root }
        let response = try await APIClient.shared.send(AddCommentEndpoint(
            subject: subject,
            message: message,
            root: root,
            parent: target?.rpid,
            csrf: try await AuthService.shared.authenticatedCSRFToken()
        ))
        guard response.code == 0, let reply = response.data?.reply else {
            throw APIError.server(code: response.code, message: response.message)
        }

        if let root {
            let isShowingFullReplies = expandedReplies[root] != nil
            if isShowingFullReplies {
                let previousTotal = replyTotals[root] ?? expandedReplies[root]?.count ?? 0
                expandedReplies[root, default: []].append(reply)
                replyTotals[root] = previousTotal + 1
            }
            mutateComment(root) { comment in
                comment.replyCount += 1
                if !isShowingFullReplies { comment.replies.append(reply) }
            }
        } else {
            comments.insert(reply, at: 0)
            totalCount += 1
        }
        pageCache[currentPage] = comments
    }

    public func deleteComment(subject: CommentSubject, comment: Comment) async throws {
        let response = try await APIClient.shared.send(DeleteCommentEndpoint(
            subject: subject,
            rpid: comment.rpid,
            csrf: try await AuthService.shared.authenticatedCSRFToken()
        ))
        try validate(response)

        if let index = comments.firstIndex(where: { $0.rpid == comment.rpid }) {
            comments.remove(at: index)
            totalCount = max(0, totalCount - 1)
            expandedReplies.removeValue(forKey: comment.rpid)
            pageCache[currentPage] = comments
            return
        }

        let root = comment.root == 0 ? comment.rpid : comment.root
        removeComment(comment.rpid, from: &comments)
        if var replies = expandedReplies[root] {
            removeComment(comment.rpid, from: &replies)
            expandedReplies[root] = replies
        }
        mutateComment(root) { $0.replyCount = max(0, $0.replyCount - 1) }
        if let total = replyTotals[root] { replyTotals[root] = max(0, total - 1) }
        pageCache[currentPage] = comments
    }

    public func toggleLike(subject: CommentSubject, comment: Comment) async throws {
        let newValue = comment.action != 1
        let response = try await APIClient.shared.send(LikeCommentEndpoint(
            subject: subject,
            rpid: comment.rpid,
            isLike: newValue,
            csrf: try await AuthService.shared.authenticatedCSRFToken()
        ))
        try validate(response)
        mutateCommentEverywhere(comment.rpid) { value in
            value.action = newValue ? 1 : 0
            value.like = max(0, value.like + (newValue ? 1 : -1))
        }
        pageCache[currentPage] = comments
    }

    public func loadNote(cvid: String) async throws -> CommentNotePayload {
        let response = try await APIClient.shared.send(CommentNoteEndpoint(cvid: cvid))
        guard response.code == 0, let note = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return note
    }

    private func validate(_ response: VideoActionResponse) throws {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }
    }

    private func mutateComment(_ id: Int64, mutation: (inout Comment) -> Void) {
        _ = Self.mutateComment(id, in: &comments, mutation: mutation)
    }

    private func mutateCommentEverywhere(_ id: Int64, mutation: (inout Comment) -> Void) {
        _ = Self.mutateComment(id, in: &comments, mutation: mutation)
        for root in Array(expandedReplies.keys) {
            guard var replies = expandedReplies[root] else { continue }
            if Self.mutateComment(id, in: &replies, mutation: mutation) {
                expandedReplies[root] = replies
            }
        }
    }

    @discardableResult
    private static func mutateComment(
        _ id: Int64,
        in comments: inout [Comment],
        mutation: (inout Comment) -> Void
    ) -> Bool {
        for index in comments.indices {
            if comments[index].rpid == id {
                mutation(&comments[index])
                return true
            }
            if mutateComment(id, in: &comments[index].replies, mutation: mutation) { return true }
        }
        return false
    }

    private func removeComment(_ id: Int64, from comments: inout [Comment]) {
        if let index = comments.firstIndex(where: { $0.rpid == id }) {
            comments.remove(at: index)
            return
        }
        for index in comments.indices {
            removeComment(id, from: &comments[index].replies)
        }
    }
}
