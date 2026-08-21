import Foundation

struct UserInfoEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserProfile>
    let signedItems: [URLQueryItem]
    let host = "api.bilibili.com"
    let path = "/x/space/wbi/acc/info"
    var queryItems: [URLQueryItem] { signedItems }
}

struct UserVideosEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserVideosPayload>
    let signedItems: [URLQueryItem]
    let host = "api.bilibili.com"
    let path = "/x/space/wbi/arc/search"
    var queryItems: [URLQueryItem] { signedItems }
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
    let mid: Int64; let name: String; let face: String; let sign: String; let level: Int
}

struct UserVideosPayload: Decodable, Sendable {
    struct List: Decodable, Sendable { let vlist: [UserVideo] }
    let list: List
}

struct UserVideo: Decodable, Sendable {
    let bvid: String; let title: String; let pic: String; let length: String; let play: Int; let created: Int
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
