import Foundation

public actor APIClient {
    public static let shared = APIClient()

    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    public func send<E: BiliEndpoint>(_ endpoint: E) async throws -> E.Response {
        #if DEBUG
        // 启动参数 `-debugAPIDelay 秒数`：每个接口都晚到，用来看骨架屏。
        let delay = UserDefaults.standard.double(forKey: "debugAPIDelay")
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        #endif
        // 需要 WBI 签名的接口（目前只有评论列表）先取签名。
        // 签名结果里那份 encodedQuery 是**权威的最终查询串**：B 站校验 w_rid 时
        // 用的是规范化百分号编码，交给 URLQueryItem 会保留 `:` 不编码从而签名校验失败。
        var components = URLComponents()
        components.scheme = "https"
        components.host = endpoint.host
        components.path = endpoint.path

        if let signedItems = endpoint.signedItems {
            let signed = try await WBISigner.shared.sign(signedItems)
            // 防线：签名端点必须产出非空 query。否则说明参数在泛型上下文里被
            // 协议扩展的默认实现遮蔽了（曾经真的这样发过一个"裸 URL"出去，
            // 服务端只回 -403，排查了很久）。宁可在这里失败。
            guard !signed.encodedQuery.isEmpty else { throw APIError.invalidURL }
            components.percentEncodedQuery = signed.encodedQuery
        } else {
            components.queryItems = endpoint.queryItems.isEmpty ? nil : endpoint.queryItems
        }
        guard let url = components.url else { throw APIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.httpShouldHandleCookies = endpoint.sendsCookies
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        if let multipart = endpoint.multipart {
            let boundary = "Swiftlili-\(UUID().uuidString)"
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = multipart.body(boundary: boundary)
            // 传图比普通接口慢得多。
            request.timeoutInterval = 90
        } else if let jsonBody = endpoint.jsonBody {
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
            request.httpBody = jsonBody.data(using: .utf8)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        } else if !endpoint.bodyItems.isEmpty {
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
            var form = URLComponents()
            form.queryItems = endpoint.bodyItems
            // `URLComponents` 不转义加号，表单里的加号会被服务器当成空格。
            request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw APIError.httpStatus(http.statusCode) }
        return try JSONDecoder().decode(E.Response.self, from: data)
    }
}
