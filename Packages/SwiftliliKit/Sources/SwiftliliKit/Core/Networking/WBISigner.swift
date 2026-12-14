import CryptoKit
import Foundation

private struct WBIKeyPayload: Decodable, Sendable {
    struct Image: Decodable, Sendable { let imgURL: String; let subURL: String; enum CodingKeys: String, CodingKey { case imgURL = "img_url"; case subURL = "sub_url" } }
    let wbiImg: Image
    enum CodingKeys: String, CodingKey { case wbiImg = "wbi_img" }
}

private struct WBIKeyEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<WBIKeyPayload>
    let host = "api.bilibili.com"; let path = "/x/web-interface/nav"
}

public actor WBISigner {
    public static let shared = WBISigner()
    private let mixinTable = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13,37,48,7,16,24,55,40,61,26,17,0,1,60,51,30,4,22,25,54,21,56,59,6,63,57,62,11,36,20,34,44,52]

    /// WBI 签名结果：既可当查询项用，也带一份**签名时用的原始查询串**。
    ///
    /// 后者是必须的：B 站校验 `w_rid` 时用的是规范化百分号编码后的查询串
    /// （`:` 要编成 `%3A`），而 `URLQueryItem` 会保留 `:` 不编码。实测同一份
    /// 参数，用 `URLQueryItem` 拼出来的 URL 会被判 `-403 访问权限不足`，
    /// 用签名时的原始查询串则 `code: 0`。所以最终 URL 必须用后者。
    public struct SignedQuery: Sendable {
        public let items: [URLQueryItem]
        public let encodedQuery: String
    }

    public func sign(_ parameters: [String: String]) async throws -> SignedQuery {
        let response = try await APIClient.shared.send(WBIKeyEndpoint())
        // Do NOT require `code == 0` here. `/x/web-interface/nav` answers
        // `-101 账号未登录` for a logged-out client yet still returns `wbi_img`,
        // and WBI signing works fine anonymously (verified against
        // `/x/web-interface/wbi/search/type`, which answers `code: 0` with real
        // results when signed without a login). Requiring `code == 0` made every
        // WBI feature fail for logged-out users with the misleading
        // "服务器返回了无效响应": UP-主 search, UP-主 主页资料, and 投稿视频列表.
        guard let image = response.data?.wbiImg else { throw APIError.invalidResponse }
        let source = key(from: image.imgURL) + key(from: image.subURL)
        let mixin = String(mixinTable.compactMap { source.indices.contains(source.index(source.startIndex, offsetBy: $0)) ? source[source.index(source.startIndex, offsetBy: $0)] : nil }.prefix(32))
        var values = parameters; values["wts"] = String(Int(Date().timeIntervalSince1970))
        let forbidden = CharacterSet(charactersIn: "!'()*")
        let query = values.keys.sorted().map { name -> String in
            let value = values[name]!.components(separatedBy: forbidden).joined()
            return "\(encode(name))=\(encode(value))"
        }.joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((query + mixin).utf8)).map { String(format: "%02x", $0) }.joined()
        values["w_rid"] = digest
        // 返回**未编码**的值给 items：上面的 query 已经编码过了，
        // 若再交给 URLComponents，`%7B` 会被二次编码成 `%257B`。
        // 真正下发的 URL 用 encodedQuery，编码只做一次。
        return SignedQuery(
            items: values.keys.sorted().map { URLQueryItem(name: $0, value: values[$0]) },
            encodedQuery: query + "&w_rid=" + digest
        )
    }

    private func key(from url: String) -> String { URL(string: url)?.deletingPathExtension().lastPathComponent ?? "" }

    /// 规范化百分号编码（等价于 JS 的 `encodeURIComponent`）：只保留
    /// 字母、数字、`-._~`，其余一律转义。
    ///
    /// 这里**不能**用 `urlQueryAllowed`：它不转义 `:` `{` `}` `"` 等字符，
    /// 会生成 `%7B%22offset%22:%22%22%7D` 这种"半编码"形态。B 站校验 `w_rid`
    /// 时用的是规范化编码（`:` → `%3A`），两者不一致就会返回
    /// `-403 访问权限不足`。实测：半编码 → -403；规范化 → code 0。
    private func encode(_ value: String) -> String {
        value.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        ) ?? value
    }
}

