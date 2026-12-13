import Foundation

struct UserInfoEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserProfile>
    let signedItems: WBISigner.SignedQuery
    let host = "api.bilibili.com"
    let path = "/x/space/wbi/acc/info"
    // 签名请求最终用的是签名结果里的 encodedQuery，这里留着只为满足协议。
    var queryItems: [URLQueryItem] { signedItems.items }
}

/// 关注/粉丝数。**实测匿名可用**（`code 0`），不像 `acc/info` 那样要签名或登录。
struct UserStatEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserStatPayload>
    let mid: Int64
    let host = "api.bilibili.com"
    let path = "/x/relation/stat"
    var queryItems: [URLQueryItem] { [.init(name: "vmid", value: String(mid))] }
}

struct UserStatPayload: Decodable, Sendable {
    let follower: Int
    let following: Int
}

/// UP 主的充电信息（包月充电）。
///
/// **实测匿名可用**（`code 0`，无需签名、无需登录），是充电人数最可靠的来源。
/// 参考文档：`docs/electric/monthly.md`（镜像）。
///
/// 实测样本：
/// - `up_mid=53456` → `total=13010`、`total_desc="1万+"`、`upower_level=2`
/// - `up_mid=2`     → `total=0`、`total_desc=""`、`user_card={}`（未开通充电也不报错，只是全 0）
///
/// 注意：`acc/info` 里那个 `elec.show_info` 只有"是否开通"，**没有人数**；
/// 而且它需要登录态 + 风控，所以人数一律从这里取。
struct UserUpowerEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserUpowerPayload>
    let mid: Int64
    let host = "api.bilibili.com"
    let path = "/x/upower/item/detail"
    var queryItems: [URLQueryItem] { [.init(name: "up_mid", value: String(mid))] }
}

struct UserUpowerPayload: Decodable, Sendable {
    struct Rank: Decodable, Sendable {
        /// 充电用户总数。
        let total: Int
        /// 展示用字符串，如 `1万+`（未开通时为空串）。
        let totalDesc: String

        enum CodingKeys: String, CodingKey { case total; case totalDesc = "total_desc" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = (try? c.decode(Int.self, forKey: .total)) ?? 0
            totalDesc = (try? c.decode(String.self, forKey: .totalDesc)) ?? ""
        }
    }

    let upowerRank: Rank?
    /// 1 = 非高档充电，2 = 高档充电。
    let upowerLevel: Int?
    /// 未开通充电时为空对象。
    let userCard: EmptyOrCard?

    enum CodingKeys: String, CodingKey {
        case upowerRank = "upower_rank"
        case upowerLevel = "upower_level"
        case userCard = "user_card"
    }

    /// 是否开通了充电。用 `total > 0 || userCard 非空` 判断：
    /// 实测未开通时两者都为空/0。**不把"未开通"当成结论显示给用户** ——
    /// 调研发现 `ugcpay-rank` 与 `upower` 两个信号在个别账号上会互相矛盾。
    var isChargingEnabled: Bool {
        (upowerRank?.total ?? 0) > 0 || (userCard?.isEmpty == false)
    }
    /// 是否为高档充电（`upower_level == 2`）。level 1 是默认档，不值得显示。
    var isHighTier: Bool { (upowerLevel ?? 1) >= 2 }
}

/// `user_card` 未开通时是 `{}`、开通时是对象 —— 只关心"是不是空的"。
struct EmptyOrCard: Decodable, Sendable {
    let isEmpty: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        isEmpty = c.allKeys.isEmpty
    }
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// 与某个 UP 主的关系（是否已关注 / 已拉黑）。
///
/// 选 `/x/relation` 而不是 `/x/space/wbi/acc/relation` 的原因：后者实测已进入
/// 鉴权（返回 `-101 账号未登录`，说明形状对），但它属于需要 `dm_img_*` 系列
/// 风控参数的接口族，参数既多又易碎。关注功能本来就只有登录后才有意义，
/// 而 `/x/relation` 在登录态下直接可用，**不需要那套风控参数**。
///
/// `attribute` 取值（文档）：`0 未关注 / 2 已关注 / 6 已互粉 / 128 已拉黑`
/// （`1 悄悄关注` 已下线）。
struct UserRelationEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserRelationPayload>
    let mid: Int64
    let host = "api.bilibili.com"
    let path = "/x/relation"
    var queryItems: [URLQueryItem] { [.init(name: "fid", value: String(mid))] }
}

struct UserRelationPayload: Decodable, Sendable {
    let attribute: Int
    /// 特别关注。
    let special: Int?

    var isFollowing: Bool { attribute == 2 || attribute == 6 || attribute == 128 }
    var isMutual: Bool { attribute == 6 }
    var isBlocked: Bool { attribute == 128 }
}

/// 关注 / 取关。
///
/// `act`: `1 关注 / 2 取关 / 5 拉黑 / 6 取消拉黑`；`re_src=11` 表示来源是个人空间。
struct ModifyRelationEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let mid: Int64
    let isFollow: Bool
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/relation/modify"
    let method: HTTPMethod = .post

    var bodyItems: [URLQueryItem] {
        [
            .init(name: "fid", value: String(mid)),
            .init(name: "act", value: isFollow ? "1" : "2"),
            // 来源：个人空间。B 站用它做统计。
            .init(name: "re_src", value: "11"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

/// 投稿视频列表。支持排序与**在该 UP 主投稿内搜索**。
///
/// 文档给了 `order` 的取值（`docs/user/space.md`）：
/// `pubdate` 最新发布（默认） / `click` 最多播放 / `stow` 最多收藏。
/// `keyword` 就是"在这个 UP 主的投稿中搜索"，由服务端过滤。
enum UserVideoOrder: String, CaseIterable, Identifiable {
    case pubdate, click, stow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pubdate: return "最新发布"
        case .click: return "最多播放"
        case .stow: return "最多收藏"
        }
    }
}

struct UserVideosEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserVideosPayload>
    let signedItems: WBISigner.SignedQuery
    let host = "api.bilibili.com"
    let path = "/x/space/wbi/arc/search"
    var queryItems: [URLQueryItem] { signedItems.items }

    init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }

    /// 组装签名参数。集中在这里，避免调用方各处拼串。
    static func parameters(mid: Int64, page: Int, order: UserVideoOrder, keyword: String?) -> [String: String] {
        var values: [String: String] = [
            "mid": String(mid),
            "pn": String(page),
            "ps": "30",
            "order": order.rawValue,
            // 0 = 不按分区筛选
            "tid": "0"
        ]
        let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { values["keyword"] = trimmed }
        return values
    }
}

struct FollowingsEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<FollowingsPayload>
    let mid: Int64
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/relation/followings"
    var queryItems: [URLQueryItem] {
        [.init(name: "vmid", value: String(mid)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20"), .init(name: "order", value: "desc"),
         .init(name: "order_type", value: "attention")]
    }
}

struct UserProfile: Decodable, Sendable {
    /// 官方认证信息。`role` 0 = 无认证，1/2/… = 个人/机构认证，`title` 是认证头衔。
    struct Official: Decodable, Sendable {
        let role: Int
        let title: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = (try? c.decode(Int.self, forKey: .role)) ?? 0
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
        }
        private enum CodingKeys: String, CodingKey { case role, title }
    }

    let mid: Int64
    let name: String
    let face: String
    let sign: String
    let level: Int
    let official: Official?
    /// 个人直播间（`live_room`）。没有开通直播间时为 nil。
    let liveRoom: LiveRoom?

    struct LiveRoom: Decodable, Sendable {
        let roomID: Int64?
        let isLive: Bool
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            roomID = try? c.decode(Int64.self, forKey: .roomID)
            // liveStatus: 1 直播中；0 未开播；2 轮播。
            isLive = ((try? c.decode(Int.self, forKey: .liveStatus)) ?? 0) == 1
        }
        private enum CodingKeys: String, CodingKey { case roomID = "roomid", liveStatus }
    }

    /// 正在直播时的直播间号。
    var liveRoomID: Int64? {
        guard let liveRoom, liveRoom.isLive, let id = liveRoom.roomID, id > 0 else { return nil }
        return id
    }

    private enum CodingKeys: String, CodingKey {
        case mid, name, face, sign, level, official
        case liveRoom = "live_room"
    }

    /// 界面上要显示的认证头衔（无认证时为 nil）。
    var officialRoleTitle: String? {
        guard let official, official.role > 0, !official.title.isEmpty else { return nil }
        return official.title
    }
}

struct UserVideosPayload: Decodable, Sendable {
    struct List: Decodable, Sendable { let vlist: [UserVideo] }
    /// 分页信息。`count` 是投稿总数，用它判断"还有没有下一页"比猜页大小可靠。
    struct Page: Decodable, Sendable {
        let count: Int
        let pn: Int?
        let ps: Int?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = (try? c.decode(Int.self, forKey: .count)) ?? 0
            pn = try? c.decodeIfPresent(Int.self, forKey: .pn)
            ps = try? c.decodeIfPresent(Int.self, forKey: .ps)
        }
        private enum CodingKeys: String, CodingKey { case count, pn, ps }
    }
    let list: List
    let page: Page?
}

struct UserVideo: Decodable, Sendable {
    let bvid: String; let title: String; let pic: String; let length: String; let play: Int; let created: Int
    /// 评论数 / 弹幕数（空间接口字段名就是 comment / video_review）
    let comment: Int?; let videoReview: Int?
    private enum CodingKeys: String, CodingKey {
        case bvid, title, pic, length, play, created, comment
        case videoReview = "video_review"
    }
}

struct FollowingsPayload: Decodable, Sendable {
    let list: [FollowingUser]
    let total: Int
}

struct FollowingUser: Decodable, Sendable, Identifiable {
    let mid: Int64
    let uname: String
    let face: String
    let sign: String
    var id: Int64 { mid }
}
