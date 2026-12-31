import Foundation

public struct UserInfoEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserProfile>
    public let signedItems: WBISigner.SignedQuery
    public let host = "api.bilibili.com"
    public let path = "/x/space/wbi/acc/info"
    // 签名请求最终用的是签名结果里的 encodedQuery，这里留着只为满足协议。
    public var queryItems: [URLQueryItem] { signedItems.items }
    public init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }
}

/// 关注/粉丝数。**实测匿名可用**（`code 0`），不像 `acc/info` 那样要签名或登录。
public struct UserStatEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserStatPayload>
    public let mid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/relation/stat"
    public var queryItems: [URLQueryItem] { [.init(name: "vmid", value: String(mid))] }
    public init(mid: Int64) { self.mid = mid }
}

public struct UserStatPayload: Decodable, Sendable {
    public let follower: Int
    public let following: Int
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
public struct UserUpowerEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserUpowerPayload>
    public let mid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/upower/item/detail"
    public var queryItems: [URLQueryItem] { [.init(name: "up_mid", value: String(mid))] }
    public init(mid: Int64) { self.mid = mid }
}

public struct UserUpowerPayload: Decodable, Sendable {
    public struct Rank: Decodable, Sendable {
        /// 充电用户总数。
        public let total: Int
        /// 展示用字符串，如 `1万+`（未开通时为空串）。
        public let totalDesc: String

        public enum CodingKeys: String, CodingKey { case total; case totalDesc = "total_desc" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = (try? c.decode(Int.self, forKey: .total)) ?? 0
            totalDesc = (try? c.decode(String.self, forKey: .totalDesc)) ?? ""
        }
    }

    public let upowerRank: Rank?
    /// 1 = 非高档充电，2 = 高档充电。
    public let upowerLevel: Int?
    /// 未开通充电时为空对象。
    public let userCard: EmptyOrCard?

    public enum CodingKeys: String, CodingKey {
        case upowerRank = "upower_rank"
        case upowerLevel = "upower_level"
        case userCard = "user_card"
    }

    /// 是否开通了充电。用 `total > 0 || userCard 非空` 判断：
    /// 实测未开通时两者都为空/0。**不把"未开通"当成结论显示给用户** ——
    /// 调研发现 `ugcpay-rank` 与 `upower` 两个信号在个别账号上会互相矛盾。
    public var isChargingEnabled: Bool {
        (upowerRank?.total ?? 0) > 0 || (userCard?.isEmpty == false)
    }
    /// 是否为高档充电（`upower_level == 2`）。level 1 是默认档，不值得显示。
    public var isHighTier: Bool { (upowerLevel ?? 1) >= 2 }
}

/// `user_card` 未开通时是 `{}`、开通时是对象 —— 只关心"是不是空的"。
public struct EmptyOrCard: Decodable, Sendable {
    public let isEmpty: Bool
    public init(from decoder: Decoder) throws {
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
public struct UserRelationEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserRelationPayload>
    public let mid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/relation"
    public var queryItems: [URLQueryItem] { [.init(name: "fid", value: String(mid))] }
    public init(mid: Int64) { self.mid = mid }
}

public struct UserRelationPayload: Decodable, Sendable {
    public let attribute: Int
    /// 特别关注。
    public let special: Int?

    public var isFollowing: Bool { attribute == 2 || attribute == 6 || attribute == 128 }
    public var isMutual: Bool { attribute == 6 }
    public var isBlocked: Bool { attribute == 128 }
    public init(attribute: Int, special: Int?) { self.attribute = attribute; self.special = special }
}

/// 关注 / 取关。
///
/// `act`: `1 关注 / 2 取关 / 5 拉黑 / 6 取消拉黑`；`re_src=11` 表示来源是个人空间。
public struct ModifyRelationEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let mid: Int64
    public let isFollow: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/relation/modify"
    public let method: HTTPMethod = .post

    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "fid", value: String(mid)),
            .init(name: "act", value: isFollow ? "1" : "2"),
            // 来源：个人空间。B 站用它做统计。
            .init(name: "re_src", value: "11"),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(mid: Int64, isFollow: Bool, csrf: String) { self.mid = mid; self.isFollow = isFollow; self.csrf = csrf }
}

/// 投稿视频列表。支持排序与**在该 UP 主投稿内搜索**。
///
/// 文档给了 `order` 的取值（`docs/user/space.md`）：
/// `pubdate` 最新发布（默认） / `click` 最多播放 / `stow` 最多收藏。
/// `keyword` 就是"在这个 UP 主的投稿中搜索"，由服务端过滤。
public enum UserVideoOrder: String, CaseIterable, Identifiable {
    case pubdate, click, stow
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pubdate: return "最新发布"
        case .click: return "最多播放"
        case .stow: return "最多收藏"
        }
    }
}

public struct UserVideosEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserVideosPayload>
    public let signedItems: WBISigner.SignedQuery
    public let host = "api.bilibili.com"
    public let path = "/x/space/wbi/arc/search"
    public var queryItems: [URLQueryItem] { signedItems.items }


    /// 组装签名参数。集中在这里，避免调用方各处拼串。
    public static func parameters(mid: Int64, page: Int, order: UserVideoOrder, keyword: String?) -> [String: String] {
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
    public init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }
}

public struct FollowingsEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FollowingsPayload>
    public let mid: Int64
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/relation/followings"
    public var queryItems: [URLQueryItem] {
        [.init(name: "vmid", value: String(mid)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20"), .init(name: "order", value: "desc"),
         .init(name: "order_type", value: "attention")]
    }
    public init(mid: Int64, page: Int) { self.mid = mid; self.page = page }
}

/// 自己的粉丝列表（按关注时间倒序）。
public struct FansEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FansPayload>
    public let mid: Int64
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/relation/fans"
    public var queryItems: [URLQueryItem] {
        [.init(name: "vmid", value: String(mid)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "50"), .init(name: "order", value: "desc")]
    }
    public init(mid: Int64, page: Int) { self.mid = mid; self.page = page }
}

public struct FansPayload: Decodable, Sendable {
    public let list: [FanUser]
    public let total: Int
}

public struct FanUser: Decodable, Sendable, Identifiable {
    public struct VIP: Decodable, Sendable { public let vipStatus: Int? }
    public let mid: Int64
    public let uname: String
    public let face: String
    public let sign: String
    /// 我与 TA 的关系：0 未关注，2 已关注，6 互相关注。
    public let attribute: Int?
    public let vip: VIP?
    public var id: Int64 { mid }
}

public struct UserProfile: Decodable, Sendable {
    /// 官方认证信息。`role` 0 = 无认证，1/2/… = 个人/机构认证，`title` 是认证头衔。
    public struct Official: Decodable, Sendable {
        public let role: Int
        public let title: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = (try? c.decode(Int.self, forKey: .role)) ?? 0
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
        }
        private enum CodingKeys: String, CodingKey { case role, title }
        public init(role: Int, title: String) { self.role = role; self.title = title }
    }

    public init(mid: Int64, name: String, face: String, sign: String, level: Int, official: Official?, seniorMember: Int? = nil) {
        self.mid = mid; self.name = name; self.face = face; self.sign = sign
        self.level = level; self.official = official; self.liveRoom = nil
        self.seniorMember = seniorMember
    }

    public let mid: Int64
    public let name: String
    public let face: String
    public let sign: String
    public let level: Int
    public let official: Official?
    /// 硬核会员：1 是。
    public let seniorMember: Int?
    public var isSeniorMember: Bool { seniorMember == 1 }
    /// 个人直播间（`live_room`）。没有开通直播间时为 nil。
    public let liveRoom: LiveRoom?

    public struct LiveRoom: Decodable, Sendable {
        public let roomID: Int64?
        public let isLive: Bool
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            roomID = try? c.decode(Int64.self, forKey: .roomID)
            // liveStatus: 1 直播中；0 未开播；2 轮播。
            isLive = ((try? c.decode(Int.self, forKey: .liveStatus)) ?? 0) == 1
        }
        private enum CodingKeys: String, CodingKey { case roomID = "roomid", liveStatus }
    }

    /// 正在直播时的直播间号。
    public var liveRoomID: Int64? {
        guard let liveRoom, liveRoom.isLive, let id = liveRoom.roomID, id > 0 else { return nil }
        return id
    }

    private enum CodingKeys: String, CodingKey {
        case mid, name, face, sign, level, official
        case liveRoom = "live_room"
        case seniorMember = "is_senior_member"
    }

    /// 界面上要显示的认证头衔（无认证时为 nil）。
    public var officialRoleTitle: String? {
        guard let official, official.role > 0, !official.title.isEmpty else { return nil }
        return official.title
    }
}

public struct UserVideosPayload: Decodable, Sendable {
    public struct List: Decodable, Sendable {
        public let vlist: [UserVideo]
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            vlist = (try? c.decode([UserVideo].self, forKey: .vlist)) ?? []
        }
        private enum CodingKeys: String, CodingKey { case vlist }
    }
    /// 分页信息。`count` 是投稿总数，用它判断"还有没有下一页"比猜页大小可靠。
    public struct Page: Decodable, Sendable {
        public let count: Int
        public let pn: Int?
        public let ps: Int?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = (try? c.decode(Int.self, forKey: .count)) ?? 0
            pn = try? c.decodeIfPresent(Int.self, forKey: .pn)
            ps = try? c.decodeIfPresent(Int.self, forKey: .ps)
        }
        private enum CodingKeys: String, CodingKey { case count, pn, ps }
    }
    public let list: List
    public let page: Page?
}

public struct UserVideo: Decodable, Sendable {
    public let bvid: String; public let title: String; public let pic: String; public let length: String; public let play: Int; public let created: Int
    /// 评论数 / 弹幕数（空间接口字段名就是 comment / video_review）
    public let comment: Int?; public let videoReview: Int?
    private enum CodingKeys: String, CodingKey {
        case bvid, title, pic, length, play, created, comment
        case videoReview = "video_review"
    }

    /// 宽松解码：个别字段缺失 / 类型不对（如播放数是 "--"）不该让整页列表读取失败。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bvid = try c.decode(String.self, forKey: .bvid)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        pic = (try? c.decode(String.self, forKey: .pic)) ?? ""
        length = (try? c.decode(String.self, forKey: .length)) ?? ""
        play = (try? c.decode(Int.self, forKey: .play)) ?? 0
        created = (try? c.decode(Int.self, forKey: .created)) ?? 0
        comment = try? c.decodeIfPresent(Int.self, forKey: .comment)
        videoReview = try? c.decodeIfPresent(Int.self, forKey: .videoReview)
    }
}

public struct FollowingsPayload: Decodable, Sendable {
    public let list: [FollowingUser]
    public let total: Int
}

public struct FollowingUser: Decodable, Sendable, Identifiable {
    public let mid: Int64
    public let uname: String
    public let face: String
    public let sign: String
    public var id: Int64 { mid }
}

/// 名片接口：**匿名可用**（`acc/info` 没登录会被风控拦掉，拿不到昵称头像）。
/// 只用来在 `acc/info` 失败时兜底出昵称 / 头像 / 签名 / 等级 / 认证。
public struct UserCardEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserCardPayload>
    public let mid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/card"
    public var queryItems: [URLQueryItem] { [.init(name: "mid", value: String(mid))] }
    public init(mid: Int64) { self.mid = mid }
}

public struct UserCardPayload: Decodable, Sendable {
    struct Card: Decodable {
        struct Level: Decodable { let current_level: Int? }
        let name: String
        let face: String
        let sign: String?
        let level_info: Level?
        let Official: UserProfile.Official?
        let is_senior_member: Int?
    }
    let card: Card

    public func profile(mid: Int64) -> UserProfile {
        UserProfile(mid: mid, name: card.name, face: card.face, sign: card.sign ?? "",
                    level: card.level_info?.current_level ?? 0, official: card.Official,
                    seniorMember: card.is_senior_member)
    }
}
