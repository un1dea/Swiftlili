import Foundation

enum HTTPMethod: String { case get = "GET", post = "POST" }

protocol BiliEndpoint {
    associatedtype Response: Decodable & Sendable
    var host: String { get }
    var path: String { get }
    var method: HTTPMethod { get }
    var queryItems: [URLQueryItem] { get }
    var bodyItems: [URLQueryItem] { get }
    var sendsCookies: Bool { get }
}

extension BiliEndpoint {
    var method: HTTPMethod { .get }
    var queryItems: [URLQueryItem] { [] }
    var bodyItems: [URLQueryItem] { [] }
    var sendsCookies: Bool { true }
}

enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
    case server(code: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "无法生成请求地址"
        case .invalidResponse: "服务器返回了无效响应"
        case .httpStatus(412): "请求过于频繁，请稍后重试"
        case let .httpStatus(status): "服务器返回 HTTP \(status)"
        case let .server(_, message): message
        }
    }
}

struct BiliEnvelope<Value: Decodable & Sendable>: Decodable, Sendable {
    let code: Int
    let message: String
    let data: Value?
}
