import Foundation

enum CommentSort: Int, CaseIterable, Identifiable {
    case hottest = 3
    case newest = 2

    var id: Int { rawValue }
    var title: String { self == .hottest ? "最热" : "最新" }
}

@MainActor
final class CommentsViewModel: ObservableObject {
    @Published private(set) var comments: [Comment] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var sort: CommentSort = .hottest
    @Published private(set) var expandedReplies: [Int64: [Comment]] = [:]
    @Published private(set) var loadingReplyRoots: Set<Int64> = []
    @Published private(set) var currentPage = 1
    @Published private(set) var pageRevision = 0
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var loadGeneration = 0
    private var pageCursors: [Int: Int] = [1: 0]
    private var pageCache: [Int: [Comment]] = [:]
    private var replyPages: [Int64: Int] = [:]
    private var replyTotals: [Int64: Int] = [:]

    var canGoToPreviousPage: Bool { currentPage > 1 }
    var canGoToNextPage: Bool { pageCursors[currentPage + 1] != nil }

    var visiblePageNumbers: [Int] {
        let maximumPage = max(currentPage, pageCursors.keys.max() ?? 1)
        let start = max(1, min(currentPage - 2, maximumPage - 4))
        let end = min(maximumPage, start + 4)
        return end >= start ? Array(start...end) : [currentPage]
    }

    func reload(aid: Int64, sort: CommentSort? = nil) async {
        if let sort { self.sort = sort }
        loadGeneration += 1
        comments = []
        expandedReplies = [:]
        loadingReplyRoots = []
        replyPages = [:]
        replyTotals = [:]
        currentPage = 1
        pageCursors = [1: 0]
        pageCache = [:]
        isLoading = false
        errorMessage = nil
        await goToPage(1, aid: aid)
    }

    func goToPage(_ page: Int, aid: Int64) async {
        guard page > 0, !isLoading else { return }
        if let cached = pageCache[page] {
            showPage(page, comments: cached)
            return
        }
        guard let cursor = pageCursors[page] else { return }
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration { isLoading = false }
        }
        do {
            let response = try await APIClient.shared.send(
                CommentsEndpoint(aid: aid, next: cursor, mode: sort.rawValue)
            )
            guard generation == loadGeneration else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known: Set<Int64> = []
            let pageComments = data.replies.filter { known.insert($0.id).inserted }
            pageCache[page] = pageComments
            totalCount = data.cursor.allCount
            if data.cursor.isEnd {
                pageCursors.removeValue(forKey: page + 1)
            } else {
                pageCursors[page + 1] = data.cursor.next
            }
            showPage(page, comments: pageComments)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func goToPreviousPage(aid: Int64) async {
        guard canGoToPreviousPage else { return }
        await goToPage(currentPage - 1, aid: aid)
    }

    func goToNextPage(aid: Int64) async {
        guard canGoToNextPage else { return }
        await goToPage(currentPage + 1, aid: aid)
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

    func replies(for comment: Comment) -> [Comment] {
        expandedReplies[comment.rpid] ?? comment.replies
    }

    func canLoadMoreReplies(for comment: Comment) -> Bool {
        let displayedCount = replies(for: comment).count
        let total = replyTotals[comment.rpid] ?? comment.replyCount
        return displayedCount < total
    }

    func loadMoreReplies(aid: Int64, root: Comment) async {
        guard !loadingReplyRoots.contains(root.rpid) else { return }
        loadingReplyRoots.insert(root.rpid)
        defer { loadingReplyRoots.remove(root.rpid) }
        let page = (replyPages[root.rpid] ?? 0) + 1
        do {
            let response = try await APIClient.shared.send(
                CommentRepliesEndpoint(aid: aid, root: root.rpid, page: page)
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

    func postComment(aid: Int64, message: String, replyingTo target: Comment?) async throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw APIError.server(code: -1, message: "评论内容不能为空")
        }
        let root = target.map { $0.root == 0 ? $0.rpid : $0.root }
        let response = try await APIClient.shared.send(AddCommentEndpoint(
            aid: aid,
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

    func deleteComment(aid: Int64, comment: Comment) async throws {
        let response = try await APIClient.shared.send(DeleteCommentEndpoint(
            aid: aid,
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

    func toggleLike(aid: Int64, comment: Comment) async throws {
        let newValue = comment.action != 1
        let response = try await APIClient.shared.send(LikeCommentEndpoint(
            aid: aid,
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

    func loadNote(cvid: String) async throws -> CommentNotePayload {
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
