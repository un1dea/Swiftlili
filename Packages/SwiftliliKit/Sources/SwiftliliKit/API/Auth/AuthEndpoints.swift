import Foundation

public struct QRCodeGenerateEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<QRCodePayload>
    public let host = "passport.bilibili.com"
    public let path = "/x/passport-login/web/qrcode/generate"
    public init() {}
}

public struct QRCodePollEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<QRCodePollPayload>
    public let key: String
    public let host = "passport.bilibili.com"
    public let path = "/x/passport-login/web/qrcode/poll"
    public var queryItems: [URLQueryItem] { [.init(name: "qrcode_key", value: key)] }
    public init(key: String) { self.key = key }
}

public struct CurrentUserEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CurrentUserPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/nav"
    public init() {}
}

/// 自己的关注 / 粉丝 / 动态数。
public struct NavStatEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<NavStatPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/nav/stat"
    public init() {}
}

public struct NavStatPayload: Decodable, Sendable {
    public let following: Int
    public let follower: Int
    public let dynamicCount: Int
    public enum CodingKeys: String, CodingKey { case following, follower; case dynamicCount = "dynamic_count" }
}

public struct DeviceIdentityEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<DeviceIdentityPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/frontend/finger/spi"
    public init() {}
}

public struct QRCodePayload: Decodable, Sendable {
    public let url: String
    public let qrcodeKey: String
    public enum CodingKeys: String, CodingKey { case url; case qrcodeKey = "qrcode_key" }
}

public struct QRCodePollPayload: Decodable, Sendable {
    public let url: String?
    public let code: Int
    public let message: String
}

public struct DeviceIdentityPayload: Decodable, Sendable {
    public let buvid3: String
    public let buvid4: String

    public enum CodingKeys: String, CodingKey {
        case buvid3 = "b_3"
        case buvid4 = "b_4"
    }
}

public struct CurrentUserPayload: Decodable, Sendable {
    public let isLogin: Bool
    public let mid: Int64?
    public let uname: String?
    public let face: String?
    public let vipStatus: Int?
    public let vipType: Int?
    public let vipDueDate: Int64?
    /// 硬币数。`/x/web-interface/nav` 的 `data.money`（是 Double，形如 294.8）。
    public let money: Double?
    public struct LevelInfo: Decodable, Sendable {
        public let currentLevel: Int
        public enum CodingKeys: String, CodingKey { case currentLevel = "current_level" }
    }
    public struct Wallet: Decodable, Sendable {
        public let bcoinBalance: Double
        public enum CodingKeys: String, CodingKey { case bcoinBalance = "bcoin_balance" }
    }
    public let levelInfo: LevelInfo?
    /// 硬核会员：1 是。
    public let seniorMember: Int?
    public var isSeniorMember: Bool { seniorMember == 1 }
    public let wallet: Wallet?

    public enum CodingKeys: String, CodingKey {
        case isLogin = "isLogin"
        case mid, uname, face
        case vipStatus, vipType, vipDueDate
        case money, wallet
        case levelInfo = "level_info"
        case seniorMember = "is_senior_member"
    }
}

// MARK: - 短信登录

public struct LoginCaptchaEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LoginCaptchaPayload>
    public let host = "passport.bilibili.com"
    public let path = "/x/passport-login/captcha"
    public var queryItems: [URLQueryItem] { [.init(name: "source", value: "main_web")] }
    public init() {}
}

public struct LoginCaptchaPayload: Decodable, Sendable {
    public struct Geetest: Decodable, Sendable { public let challenge: String; public let gt: String }
    public let token: String
    public let geetest: Geetest
}

/// 极验通过后的结果。
public struct GeetestResult: Sendable {
    public let token: String
    public let challenge: String
    public let validate: String
    public let seccode: String
    public init(token: String, challenge: String, validate: String, seccode: String) { self.token = token; self.challenge = challenge; self.validate = validate; self.seccode = seccode }
}

public struct SMSSendEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<SMSSendPayload>
    public let cid: String
    public let tel: String
    public let captcha: GeetestResult
    public let host = "passport.bilibili.com"
    public let path = "/x/passport-login/web/sms/send"
    public let method = HTTPMethod.post
    public var bodyItems: [URLQueryItem] {
        [.init(name: "cid", value: cid), .init(name: "tel", value: tel),
         .init(name: "source", value: "main_web"), .init(name: "token", value: captcha.token),
         .init(name: "challenge", value: captcha.challenge), .init(name: "validate", value: captcha.validate),
         .init(name: "seccode", value: captcha.seccode)]
    }
    public init(cid: String, tel: String, captcha: GeetestResult) { self.cid = cid; self.tel = tel; self.captcha = captcha }
}

public struct SMSSendPayload: Decodable, Sendable {
    public let captchaKey: String
    public enum CodingKeys: String, CodingKey { case captchaKey = "captcha_key" }
}

public struct SMSLoginEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<SMSLoginPayload>
    public let cid: String
    public let tel: String
    public let code: String
    public let captchaKey: String
    public let host = "passport.bilibili.com"
    public let path = "/x/passport-login/web/login/sms"
    public let method = HTTPMethod.post
    public var bodyItems: [URLQueryItem] {
        [.init(name: "cid", value: cid), .init(name: "tel", value: tel), .init(name: "code", value: code),
         .init(name: "source", value: "main_web"), .init(name: "captcha_key", value: captchaKey),
         .init(name: "keep", value: "true")]
    }
    public init(cid: String, tel: String, code: String, captchaKey: String) { self.cid = cid; self.tel = tel; self.code = code; self.captchaKey = captchaKey }
}

public struct SMSLoginPayload: Decodable, Sendable {
    public let status: Int?
    public let message: String?
}
