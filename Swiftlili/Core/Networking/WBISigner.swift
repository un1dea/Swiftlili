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

actor WBISigner {
    static let shared = WBISigner()
    private let mixinTable = [46,47,18,2,53,8,23,32,15,50,10,31,58,3,45,35,27,43,5,49,33,9,42,19,29,28,14,39,12,38,41,13,37,48,7,16,24,55,40,61,26,17,0,1,60,51,30,4,22,25,54,21,56,59,6,63,57,62,11,36,20,34,44,52]

    func sign(_ parameters: [String: String]) async throws -> [URLQueryItem] {
        let response = try await APIClient.shared.send(WBIKeyEndpoint())
        guard response.code == 0, let image = response.data?.wbiImg else { throw APIError.invalidResponse }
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
        return values.keys.sorted().map { URLQueryItem(name: $0, value: values[$0]) }
    }

    private func key(from url: String) -> String { URL(string: url)?.deletingPathExtension().lastPathComponent ?? "" }
    private func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? value }
}

