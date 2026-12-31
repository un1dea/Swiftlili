import Foundation
import Combine

/// 账号屏蔽列表里的一条。
public struct DanmakuBlockRule: Identifiable, Equatable, Sendable, Codable {
    public enum Kind: Int, Sendable { case keyword = 0, pattern = 1, user = 2 }
    public let id: Int64
    public let type: Int
    public let filter: String
    public var kind: Kind { Kind(rawValue: type) ?? .keyword }
}

/// 账号屏蔽列表编译后的结果，过滤弹幕用。
public struct DanmakuBlockRules: Equatable, Sendable {
    private let source: [DanmakuBlockRule]
    private let keywords: [String]
    private let patterns: [NSRegularExpression]
    private let users: Set<String>

    public init(_ rules: [DanmakuBlockRule] = []) {
        source = rules
        keywords = rules.filter { $0.kind == .keyword && !$0.filter.isEmpty }.map(\.filter)
        users = Set(rules.filter { $0.kind == .user }.map { $0.filter.lowercased() })
        patterns = rules.filter { $0.kind == .pattern }.compactMap { rule in
            // 网页端存的正则可能带首尾斜杠。
            var text = rule.filter
            if text.count > 2, text.hasPrefix("/"), text.hasSuffix("/") { text = String(text.dropFirst().dropLast()) }
            return try? NSRegularExpression(pattern: text, options: .caseInsensitive)
        }
    }

    public static func == (a: DanmakuBlockRules, b: DanmakuBlockRules) -> Bool { a.source == b.source }

    public func blocks(_ message: DanmakuMessage) -> Bool {
        if source.isEmpty { return false }
        if !users.isEmpty, !message.midHash.isEmpty, users.contains(message.midHash.lowercased()) { return true }
        for keyword in keywords where message.text.localizedCaseInsensitiveContains(keyword) { return true }
        if !patterns.isEmpty {
            let range = NSRange(message.text.startIndex..., in: message.text)
            for pattern in patterns where pattern.firstMatch(in: message.text, range: range) != nil { return true }
        }
        return false
    }
}

struct DanmakuBlockListEndpoint: BiliEndpoint {
    struct Payload: Decodable, Sendable { let rule: [DanmakuBlockRule]? }
    typealias Response = BiliEnvelope<Payload>
    let host = "api.bilibili.com"
    let path = "/x/dm/filter/user"
}

struct DanmakuBlockAddEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<DanmakuBlockRule>
    let type: Int
    let filter: String
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/dm/filter/user/add"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [.init(name: "type", value: String(type)), .init(name: "filter", value: filter), .init(name: "csrf", value: csrf)]
    }
}

struct DanmakuBlockDeleteEndpoint: BiliEndpoint {
    struct Ignored: Decodable, Sendable {}
    typealias Response = BiliEnvelope<Ignored>
    let id: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/dm/filter/user/del"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] { [.init(name: "ids", value: String(id)), .init(name: "csrf", value: csrf)] }
}

/// B 站账号的弹幕屏蔽列表：读取、缓存、增删。开着「同步」时参与三端的弹幕过滤。
@MainActor
public final class DanmakuBlockList: ObservableObject {
    public static let shared = DanmakuBlockList()

    @Published public var isSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isSyncEnabled, forKey: Self.syncKey)
            if isSyncEnabled { Task { await refresh() } }
        }
    }
    /// 当前缓存的账号规则（新加的在前）。
    @Published public private(set) var rules: [DanmakuBlockRule] = [] { didSet { compiled = DanmakuBlockRules(rules) } }
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?

    private var compiled = DanmakuBlockRules()
    /// `rules` 属于哪个账号。
    private var owner: String?
    private var lastRefresh: Date?
    private static let syncKey = "danmakuSyncBlockList"
    private static let cacheKey = "danmakuBlockList.rules"
    private static let ownerKey = "danmakuBlockList.owner"

    private init() {
        let defaults = UserDefaults.standard
        isSyncEnabled = defaults.object(forKey: Self.syncKey) as? Bool ?? true
        owner = defaults.string(forKey: Self.ownerKey)
        if let data = defaults.data(forKey: Self.cacheKey), let cached = try? JSONDecoder().decode([DanmakuBlockRule].self, from: data) {
            rules = cached
            compiled = DanmakuBlockRules(cached)
        }
    }

    private static func cookie(_ name: String) -> String? {
        HTTPCookieStorage.shared.cookies?.first { $0.name == name && $0.domain.hasSuffix("bilibili.com") && !$0.value.isEmpty }?.value
    }

    public var isLoggedIn: Bool { Self.cookie("SESSDATA") != nil }

    /// 过滤弹幕时用的规则：没开同步、退出登录或换了账号时是空的。
    public var activeRules: DanmakuBlockRules {
        isSyncEnabled && owner != nil && owner == Self.cookie("DedeUserID") ? compiled : DanmakuBlockRules()
    }

    /// 开始播放时调用：十分钟内取过就不再取。
    public func refreshIfStale() {
        guard isSyncEnabled, isLoggedIn else { return }
        if owner == Self.cookie("DedeUserID"), let lastRefresh, Date().timeIntervalSince(lastRefresh) < 600 { return }
        Task { await refresh() }
    }

    public func refresh() async {
        guard !isLoading else { return }
        guard isLoggedIn, let mid = Self.cookie("DedeUserID") else { store([], owner: nil); return }
        if owner != mid { store([], owner: mid) }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(DanmakuBlockListEndpoint())
            guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
            guard mid == Self.cookie("DedeUserID") else { return }
            lastRefresh = Date()
            errorMessage = nil
            store((response.data?.rule ?? []).sorted { $0.id > $1.id }, owner: mid)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 写进 B 站账号。已经有一样的就什么都不做。
    public func add(_ text: String, kind: DanmakuBlockRule.Kind = .keyword) async throws {
        let filter = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty, !rules.contains(where: { $0.type == kind.rawValue && $0.filter == filter }) else { return }
        guard let csrf = Self.cookie("bili_jct"), let mid = Self.cookie("DedeUserID") else {
            throw APIError.server(code: -101, message: "请先登录")
        }
        let response = try await APIClient.shared.send(DanmakuBlockAddEndpoint(type: kind.rawValue, filter: filter, csrf: csrf))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        if let rule = response.data { store([rule] + rules, owner: mid) } else { await refresh() }
    }

    public func remove(_ rule: DanmakuBlockRule) async throws {
        guard let csrf = Self.cookie("bili_jct") else { throw APIError.server(code: -101, message: "请先登录") }
        let response = try await APIClient.shared.send(DanmakuBlockDeleteEndpoint(id: rule.id, csrf: csrf))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        store(rules.filter { $0.id != rule.id }, owner: owner)
    }

    private func store(_ rules: [DanmakuBlockRule], owner: String?) {
        self.owner = owner
        let defaults = UserDefaults.standard
        defaults.set(owner, forKey: Self.ownerKey)
        defaults.set(try? JSONEncoder().encode(rules), forKey: Self.cacheKey)
        if self.rules != rules { self.rules = rules }
    }
}
