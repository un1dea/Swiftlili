import Foundation

/// 「不感兴趣」的原因，编号与官网网页版首页一致。
public enum DislikeReason: Int, Sendable, CaseIterable {
    case content = 1
    case uploader = 4
    /// 菜单里的文字。
    public var title: String { self == .content ? "内容不感兴趣" : "不想看此 UP 主" }
    /// 盖在卡片上的结果说明。
    public var notice: String { self == .content ? "将减少此类内容推荐" : "将减少该 UP 主的推荐" }
}

/// 一条推荐流条目上报反馈时要带的信息；只有推荐流给 `track_id`。
public struct FeedFeedback: Hashable, Sendable {
    public let aid: Int64
    public let mid: Int64
    public let goto: String
    public let trackID: String
    public init(aid: Int64, mid: Int64, goto: String, trackID: String) { self.aid = aid; self.mid = mid; self.goto = goto; self.trackID = trackID }
}

/// 首页推荐的「不感兴趣」及撤销（官网首页同一组接口和参数）。
public struct FeedDislikeEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let feedback: FeedFeedback
    public let reason: DislikeReason
    public let cancel: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public var path: String { "/x/web-interface/feedback/dislike" + (cancel ? "/cancel" : "") }
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "app_id", value: "100"),
            .init(name: "platform", value: "5"),
            .init(name: "from_spmid", value: ""),
            .init(name: "spmid", value: "333.1007.0.0"),
            .init(name: "goto", value: feedback.goto),
            .init(name: "id", value: String(feedback.aid)),
            .init(name: "mid", value: String(feedback.mid)),
            .init(name: "track_id", value: feedback.trackID),
            .init(name: "feedback_page", value: "1"),
            .init(name: "reason_id", value: String(reason.rawValue)),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(feedback: FeedFeedback, reason: DislikeReason, cancel: Bool, csrf: String) {
        self.feedback = feedback; self.reason = reason; self.cancel = cancel; self.csrf = csrf
    }
}
