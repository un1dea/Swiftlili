import Foundation

// MARK: - 追番 / 追剧

/// 账号的两个追剧列表：番剧和国创在「追番」，电影、电视剧、纪录片、综艺在「追剧」。
public enum BangumiFollowKind: Int, CaseIterable, Identifiable, Sendable {
    case bangumi = 1, drama = 2
    public var id: Int { rawValue }
    public var title: String { self == .bangumi ? "追番" : "追剧" }

    /// `seasonType`：1 番剧 / 2 电影 / 3 纪录片 / 4 国创 / 5 电视剧 / 7 综艺。
    public init(seasonType: Int) { self = seasonType == 1 || seasonType == 4 ? .bangumi : .drama }
}

/// 追番状态。
public enum BangumiFollowStatus: Int, CaseIterable, Identifiable, Sendable {
    case want = 1, watching = 2, watched = 3
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .want: "想看"
        case .watching: "在看"
        case .watched: "看过"
        }
    }
}

public struct BangumiFollowListEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<BangumiFollowPayload>
    public let mid: Int64
    public let kind: BangumiFollowKind
    /// nil = 全部。
    public let status: BangumiFollowStatus?
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/space/bangumi/follow/list"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "vmid", value: String(mid)),
            .init(name: "type", value: String(kind.rawValue)),
            .init(name: "follow_status", value: String(status?.rawValue ?? 0)),
            .init(name: "pn", value: String(page)),
            .init(name: "ps", value: "30")
        ]
    }
}

public struct BangumiFollowPayload: Decodable, Sendable {
    public struct Item: Decodable, Sendable {
        struct NewEp: Decodable, Sendable { let index_show: String? }
        let season_id: Int64
        let title: String?
        let cover: String?
        let badge: String?
        let season_type_name: String?
        let follow_status: Int?
        let progress: String?
        let new_ep: NewEp?
    }
    public let list: [Item]?
    public let total: Int?
}

public struct BangumiFollowItem: Identifiable, Equatable, Sendable {
    public let card: BangumiCard
    public var status: BangumiFollowStatus
    public var id: Int64 { card.seasonID }
}

public struct BangumiUserStatusEndpoint: BiliEndpoint {
    public struct Status: Decodable, Sendable {
        public let follow: Int?
        public let follow_status: Int?
    }
    public typealias Response = PGCEnvelope<Status>
    public let seasonID: Int64
    public let host = "api.bilibili.com"
    public let path = "/pgc/view/web/season/user/status"
    public var queryItems: [URLQueryItem] { [.init(name: "season_id", value: String(seasonID))] }
}

public struct BangumiFollowActionEndpoint: BiliEndpoint {
    public struct Result: Decodable, Sendable { public let toast: String? }
    public typealias Response = PGCEnvelope<Result>
    public enum Action: Sendable { case follow, unfollow, status(BangumiFollowStatus) }
    public let seasonID: Int64
    public let action: Action
    public let csrf: String
    public let host = "api.bilibili.com"
    public let method: HTTPMethod = .post
    public var path: String {
        switch action {
        case .follow: "/pgc/web/follow/add"
        case .unfollow: "/pgc/web/follow/del"
        case .status: "/pgc/web/follow/status/update"
        }
    }
    public var bodyItems: [URLQueryItem] {
        var items: [URLQueryItem] = [.init(name: "season_id", value: String(seasonID)), .init(name: "csrf", value: csrf)]
        if case .status(let status) = action { items.append(.init(name: "status", value: String(status.rawValue))) }
        return items
    }
}

@MainActor
public enum BangumiFollowService {
    public static let didChange = Notification.Name("swiftlili.bangumiFollowDidChange")

    /// nil = 没追。
    public static func status(seasonID: Int64) async throws -> BangumiFollowStatus? {
        let response = try await APIClient.shared.send(BangumiUserStatusEndpoint(seasonID: seasonID))
        guard response.code == 0, let data = response.result else {
            throw APIError.server(code: response.code, message: response.message)
        }
        guard data.follow == 1 else { return nil }
        return BangumiFollowStatus(rawValue: data.follow_status ?? 2) ?? .watching
    }

    /// 返回接口给的提示语。
    @discardableResult
    public static func perform(_ action: BangumiFollowActionEndpoint.Action, seasonID: Int64) async throws -> String {
        let response = try await APIClient.shared.send(BangumiFollowActionEndpoint(
            seasonID: seasonID, action: action, csrf: try await AuthService.shared.authenticatedCSRFToken()))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        NotificationCenter.default.post(name: didChange, object: seasonID)
        return response.result?.toast ?? ""
    }
}

/// 一部番的追番状态（详情页、播放页的按钮用）。
@MainActor
public final class BangumiFollowState: ObservableObject {
    /// nil = 没追。
    @Published public private(set) var status: BangumiFollowStatus?
    @Published public private(set) var isBusy = false
    private var seasonID: Int64?

    public init() {}

    /// 未登录时传 nil。
    public func load(seasonID: Int64?) async {
        if self.seasonID != seasonID { status = nil }
        self.seasonID = seasonID
        guard let seasonID else { return }
        let value = try? await BangumiFollowService.status(seasonID: seasonID)
        if self.seasonID == seasonID, let value { status = value } else if self.seasonID == seasonID { status = nil }
    }

    /// 返回要提示的文字。
    public func perform(_ action: BangumiFollowActionEndpoint.Action) async throws -> String {
        guard let seasonID, !isBusy else { return "" }
        isBusy = true
        defer { isBusy = false }
        let toast = try await BangumiFollowService.perform(action, seasonID: seasonID)
        switch action {
        case .follow: status = .watching
        case .unfollow: status = nil
        case .status(let value): status = value
        }
        return toast
    }
}

/// 「追番 / 追剧」列表。
@MainActor
public final class BangumiFollowListModel: ObservableObject {
    public static let shared = BangumiFollowListModel()

    @Published public var kind: BangumiFollowKind = .bangumi { didSet { if kind != oldValue { restart() } } }
    @Published public var filter: BangumiFollowStatus? { didSet { if filter != oldValue { restart() } } }
    @Published public private(set) var items: [BangumiFollowItem] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var hasMore = true

    /// 海报网格用的条目：看「全部」时副标题前面带上状态。
    public var cards: [BangumiCard] {
        guard filter == nil else { return items.map(\.card) }
        return items.map { item in
            let c = item.card
            return BangumiCard(seasonID: c.seasonID, title: c.title, cover: c.cover, horizontalCover: nil,
                               subtitle: [item.status.title, c.subtitle].filter { !$0.isEmpty }.joined(separator: " · "),
                               badge: c.badge, score: "", follow: "", rank: nil)
        }
    }

    private var mid: Int64?
    private var page = 0
    private var generation = 0
    private var isStale = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: BangumiFollowService.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isStale = true }
        }
    }

    /// 页面出现时调：换账号或追番有变动才重新拉。
    public func appear(mid: Int64?) async {
        if self.mid != mid {
            self.mid = mid
            items = []
            await reload()
        } else if isStale || (items.isEmpty && !isLoading) {
            await reload()
        }
    }

    public func reload() async {
        generation += 1
        page = 0
        hasMore = true
        isStale = false
        isLoading = false
        await loadMore(replacing: true)
    }

    public func loadMore(replacing: Bool = false) async {
        guard !isLoading, hasMore, let mid else { return }
        let gen = generation
        isLoading = true
        errorMessage = nil
        defer { if gen == generation { isLoading = false } }
        do {
            let response = try await APIClient.shared.send(
                BangumiFollowListEndpoint(mid: mid, kind: kind, status: filter, page: page + 1))
            guard gen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let next = (data.list ?? []).map(Self.item)
            var seen = Set(replacing ? [] : items.map(\.id))
            items = (replacing ? [] : items) + next.filter { seen.insert($0.id).inserted }
            page += 1
            hasMore = !next.isEmpty && items.count < (data.total ?? 0)
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
            if replacing { items = [] }
        }
    }

    /// 在列表里改状态 / 取消：就地更新，不整页刷新。
    public func perform(_ action: BangumiFollowActionEndpoint.Action, seasonID: Int64) async throws -> String {
        let toast = try await BangumiFollowService.perform(action, seasonID: seasonID)
        switch action {
        case .unfollow:
            items.removeAll { $0.id == seasonID }
        case .status(let value):
            if filter != nil, filter != value { items.removeAll { $0.id == seasonID } }
            else if let index = items.firstIndex(where: { $0.id == seasonID }) { items[index].status = value }
        case .follow:
            break
        }
        isStale = false
        return toast
    }

    private func restart() {
        items = []
        Task { await reload() }
    }

    private static func item(_ raw: BangumiFollowPayload.Item) -> BangumiFollowItem {
        func url(_ value: String?) -> URL? {
            value.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
        }
        let progress = raw.progress ?? ""
        let card = BangumiCard(
            seasonID: raw.season_id, title: raw.title ?? "", cover: url(raw.cover), horizontalCover: nil,
            subtitle: progress.isEmpty ? (raw.new_ep?.index_show ?? raw.season_type_name ?? "") : progress,
            badge: raw.badge ?? "", score: "", follow: "", rank: nil)
        return BangumiFollowItem(card: card, status: BangumiFollowStatus(rawValue: raw.follow_status ?? 2) ?? .watching)
    }
}
