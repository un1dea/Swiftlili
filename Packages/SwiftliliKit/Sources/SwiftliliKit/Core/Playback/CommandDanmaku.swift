import Foundation

/// 视频内的评分 / 投票互动（B 站"指令弹幕"）。
public struct CommandDanmaku: Identifiable, Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        public let id: Int
        public let title: String
        public var count: Int
    }
    public enum Kind: Equatable, Sendable {
        case grade(id: Int64, average: Double)
        case vote(id: Int64, options: [Option])
    }

    public let id: String
    /// 出现时间与显示时长（秒）。
    public let start: Double
    public let duration: Double
    public let title: String
    /// 卡片中心在画面上的位置（0...1）。
    public let x: Double
    public let y: Double
    public var kind: Kind
    public var count: Int
    /// 自己已经给的星数（1...5）或选中的选项；0 表示还没参与。
    public var mine: Int

    /// 提交成功后就地更新。
    public mutating func apply(_ value: Int) {
        mine = value
        count += 1
        if case .vote(let id, var options) = kind, let choice = options.firstIndex(where: { $0.id == value }) {
            options[choice].count += 1
            kind = .vote(id: id, options: options)
        }
    }
}

public enum CommandDanmakuService {
    /// 取这一集的互动；取不到当作没有。带 Cookie 请求，才能拿到"我是否已参与"。
    public static func load(aid: Int64, cid: Int64) async -> [CommandDanmaku] {
        var components = URLComponents(string: "https://api.bilibili.com/x/v2/dm/web/view")!
        components.queryItems = [.init(name: "type", value: "1"), .init(name: "oid", value: String(cid)), .init(name: "pid", value: String(aid))]
        var request = URLRequest(url: components.url!)
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [CommandDanmaku] {
        var reader = WireReader(data)
        var items: [CommandDanmaku] = []
        while let tag = reader.varint() {
            if tag >> 3 == 9, tag & 7 == 2, let bytes = reader.bytes() {
                if let item = element(bytes) { items.append(item) }
            } else {
                reader.skip(wire: tag & 7)
            }
        }
        return items.sorted { $0.start < $1.start }
    }

    private static func element(_ data: Data) -> CommandDanmaku? {
        var reader = WireReader(data)
        var command = "", extra = "", id = ""
        var progress: UInt64 = 0
        while let tag = reader.varint() {
            switch (tag >> 3, tag & 7) {
            case (4, 2): command = reader.bytes().flatMap { String(data: $0, encoding: .utf8) } ?? ""
            case (6, 0): progress = reader.varint() ?? 0
            case (9, 2): extra = reader.bytes().flatMap { String(data: $0, encoding: .utf8) } ?? ""
            case (10, 2): id = reader.bytes().flatMap { String(data: $0, encoding: .utf8) } ?? ""
            default: reader.skip(wire: tag & 7)
            }
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any] else { return nil }
        func number(_ key: String, in object: [String: Any]) -> Double { (object[key] as? NSNumber)?.doubleValue ?? 0 }

        let title: String
        let kind: CommandDanmaku.Kind
        let mine: Int
        switch command {
        case "#GRADE#":
            let gradeID = Int64(number("grade_id", in: json))
            guard gradeID > 0 else { return nil }
            title = json["msg"] as? String ?? "评分"
            kind = .grade(id: gradeID, average: number("avg_score", in: json))
            mine = Int((number("mid_score", in: json) / 2).rounded())
        case "#VOTE#":
            let voteID = Int64(number("vote_id", in: json))
            let options = (json["options"] as? [[String: Any]] ?? []).map {
                CommandDanmaku.Option(id: Int(number("idx", in: $0)), title: $0["desc"] as? String ?? "",
                                      count: Int(number("cnt", in: $0)))
            }
            guard voteID > 0, !options.isEmpty else { return nil }
            title = json["question"] as? String ?? "投票"
            kind = .vote(id: voteID, options: options)
            mine = Int(number("my_vote", in: json))
        default:
            return nil
        }
        let duration = number("duration", in: json) / 1000
        return CommandDanmaku(id: id, start: Double(progress) / 1000, duration: duration > 0 ? duration : 5, title: title,
                              x: (json["posX_2"] as? NSNumber).map { $0.doubleValue / 100 } ?? 0.5,
                              y: (json["posY_2"] as? NSNumber).map { $0.doubleValue / 100 } ?? 0.7,
                              kind: kind, count: Int(number(command == "#VOTE#" ? "cnt" : "count", in: json)), mine: mine)
    }

    /// 提交评分（`value` 为 1...5 星）或投票（`value` 为选项序号）。
    public static func submit(_ item: CommandDanmaku, value: Int, aid: Int64, cid: Int64, progress: Double) async throws {
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        var body: [URLQueryItem] = [
            .init(name: "aid", value: String(aid)),
            .init(name: "cid", value: String(cid)),
            .init(name: "progress", value: String(Int(progress * 1000))),
            .init(name: "csrf", value: csrf)
        ]
        let path: String
        switch item.kind {
        case .grade(let id, _):
            path = "/x/v2/dm/command/grade/post"
            body += [.init(name: "grade_id", value: String(id)), .init(name: "grade_score", value: String(value * 2))]
        case .vote(let id, _):
            path = "/x/v2/dm/command/vote/post"
            body += [.init(name: "vote_id", value: String(id)), .init(name: "option_id", value: String(value)),
                     .init(name: "cmd_id_str", value: item.id)]
        }
        let response = try await APIClient.shared.send(CommandSubmitEndpoint(path: path, bodyItems: body))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
    }
}

struct CommandSubmitEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let host = "api.bilibili.com"
    let path: String
    let method: HTTPMethod = .post
    let bodyItems: [URLQueryItem]
}
