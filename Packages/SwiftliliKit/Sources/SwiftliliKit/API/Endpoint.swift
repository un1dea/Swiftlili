import Foundation

public enum HTTPMethod: String, Sendable { case get = "GET", post = "POST" }

public protocol BiliEndpoint: Sendable {
    associatedtype Response: Decodable & Sendable
    var host: String { get }
    var path: String { get }
    var method: HTTPMethod { get }
    var queryItems: [URLQueryItem] { get }
    var bodyItems: [URLQueryItem] { get }
    var sendsCookies: Bool { get }
    /// 需要 WBI 签名的接口实现这个属性。返回值由 `WBISigner` 取下，不能自己拼。
    /// 带签名的请求会用签名结果里的 `encodedQuery` 作为完整 query，`queryItems` 不再参与。
    var signedItems: [String: String]? { get }
    /// 以 `application/json` 提交的正文（与 `bodyItems` 的表单编码二选一）。
    ///
    /// 动态点赞这类接口要求 JSON 正文，而原来 `APIClient` 只会发表单编码。
    var jsonBody: String? { get }
}

extension BiliEndpoint {
    public var method: HTTPMethod { .get }
    public var queryItems: [URLQueryItem] { [] }
    public var bodyItems: [URLQueryItem] { [] }
    public var sendsCookies: Bool { true }
    public var signedItems: [String: String]? { nil }
    public var jsonBody: String? { nil }
}

public enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
    case server(code: Int, message: String)
    /// 番剧在当前地区没有版权。
    case regionLocked

    public static func isRegionLocked(_ error: Error) -> Bool {
        if case APIError.regionLocked = error { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "无法生成请求地址"
        case .invalidResponse: "服务器返回了无效响应"
        case .httpStatus(412): "请求过于频繁，请稍后重试"
        case let .httpStatus(status): "服务器返回 HTTP \(status)"
        case let .server(_, message): message
        case .regionLocked: "因版权限制，该内容在你所在的地区无法播放。"
        }
    }
}

public struct BiliEnvelope<Value: Decodable & Sendable>: Decodable, Sendable {
    public let code: Int
    public let message: String
    public let data: Value?
}
