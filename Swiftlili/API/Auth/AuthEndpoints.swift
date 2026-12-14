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

// MARK: - 短信登录

struct LoginCaptchaEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LoginCaptchaPayload>
    let host = "passport.bilibili.com"
    let path = "/x/passport-login/captcha"
    var queryItems: [URLQueryItem] { [.init(name: "source", value: "main_web")] }
}

struct LoginCaptchaPayload: Decodable, Sendable {
    struct Geetest: Decodable, Sendable { let challenge: String; let gt: String }
    let token: String
    let geetest: Geetest
}

/// 极验通过后的结果。
struct GeetestResult: Sendable {
    let token: String
    let challenge: String
    let validate: String
    let seccode: String
}

struct SMSSendEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<SMSSendPayload>
    let cid: String
    let tel: String
    let captcha: GeetestResult
    let host = "passport.bilibili.com"
    let path = "/x/passport-login/web/sms/send"
    let method = HTTPMethod.post
    var bodyItems: [URLQueryItem] {
        [.init(name: "cid", value: cid), .init(name: "tel", value: tel),
         .init(name: "source", value: "main_web"), .init(name: "token", value: captcha.token),
         .init(name: "challenge", value: captcha.challenge), .init(name: "validate", value: captcha.validate),
         .init(name: "seccode", value: captcha.seccode)]
    }
}

struct SMSSendPayload: Decodable, Sendable {
    let captchaKey: String
    enum CodingKeys: String, CodingKey { case captchaKey = "captcha_key" }
}

struct SMSLoginEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<SMSLoginPayload>
    let cid: String
    let tel: String
    let code: String
    let captchaKey: String
    let host = "passport.bilibili.com"
    let path = "/x/passport-login/web/login/sms"
    let method = HTTPMethod.post
    var bodyItems: [URLQueryItem] {
        [.init(name: "cid", value: cid), .init(name: "tel", value: tel), .init(name: "code", value: code),
         .init(name: "source", value: "main_web"), .init(name: "captcha_key", value: captchaKey),
         .init(name: "keep", value: "true")]
    }
}

struct SMSLoginPayload: Decodable, Sendable {
    let status: Int?
    let message: String?
}
