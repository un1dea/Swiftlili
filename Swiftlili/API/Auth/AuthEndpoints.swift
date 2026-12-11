import Foundation

struct QRCodeGenerateEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<QRCodePayload>
    let host = "passport.bilibili.com"
    let path = "/x/passport-login/web/qrcode/generate"
}

struct QRCodePollEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<QRCodePollPayload>
    let key: String
    let host = "passport.bilibili.com"
    let path = "/x/passport-login/web/qrcode/poll"
    var queryItems: [URLQueryItem] { [.init(name: "qrcode_key", value: key)] }
}

struct CurrentUserEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<CurrentUserPayload>
    let host = "api.bilibili.com"
    let path = "/x/web-interface/nav"
}

struct DeviceIdentityEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<DeviceIdentityPayload>
    let host = "api.bilibili.com"
    let path = "/x/frontend/finger/spi"
}

struct QRCodePayload: Decodable, Sendable {
    let url: String
    let qrcodeKey: String
    enum CodingKeys: String, CodingKey { case url; case qrcodeKey = "qrcode_key" }
}

struct QRCodePollPayload: Decodable, Sendable {
    let url: String?
    let code: Int
    let message: String
}

struct DeviceIdentityPayload: Decodable, Sendable {
    let buvid3: String
    let buvid4: String

    enum CodingKeys: String, CodingKey {
        case buvid3 = "b_3"
        case buvid4 = "b_4"
    }
}

struct CurrentUserPayload: Decodable, Sendable {
    let isLogin: Bool
    let mid: Int64?
    let uname: String?
    let face: String?
    let vipStatus: Int?
    let vipType: Int?
    let vipDueDate: Int64?
    /// 硬币数。`/x/web-interface/nav` 的 `data.money`（是 Double，形如 294.8）。
    let money: Double?

    enum CodingKeys: String, CodingKey {
        case isLogin = "isLogin"
        case mid, uname, face
        case vipStatus, vipType, vipDueDate
        case money
    }
}
