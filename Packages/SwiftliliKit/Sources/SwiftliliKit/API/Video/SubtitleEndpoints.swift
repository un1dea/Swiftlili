import Foundation

/// 播放器信息接口里的字幕列表（外挂字幕；烧录在画面里的字幕不在这里）。
public struct SubtitleListEndpoint: BiliEndpoint {
    public struct Item: Decodable, Sendable {
        public let id: Int64?
        public let lan: String
        public let lanDoc: String
        public let subtitleURL: String
        /// `ai_type`：1 = B 站 AI 识别生成的字幕（网页端会标注「自动生成」）。
        public let aiType: Int
        enum CodingKeys: String, CodingKey { case id, lan, lanDoc = "lan_doc", subtitleURL = "subtitle_url", aiType = "ai_type" }
        /// AI 识别字幕：`ai_type == 1`，或语言代码以 `ai-` 开头。
        public var isAI: Bool { aiType == 1 || lan.hasPrefix("ai-") }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try? c.decode(Int64.self, forKey: .id)
            lan = (try? c.decode(String.self, forKey: .lan)) ?? ""
            lanDoc = (try? c.decode(String.self, forKey: .lanDoc)) ?? ""
            subtitleURL = (try? c.decode(String.self, forKey: .subtitleURL)) ?? ""
            aiType = (try? c.decode(Int.self, forKey: .aiType)) ?? 0
        }
    }
    public struct Payload: Decodable, Sendable {
        public struct Subtitle: Decodable, Sendable { public let subtitles: [Item]? }
        public let subtitle: Subtitle?
        /// 视频章节（UP 主分的段）；`type == 2` 是章节，其它是互动点。
        public let viewPoints: [ViewPoint]?
        enum CodingKeys: String, CodingKey { case subtitle, viewPoints = "view_points" }
    }
    public typealias Response = BiliEnvelope<Payload>
    public let aid: Int64
    public let bvid: String
    public let cid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/player/wbi/v2"
    public var signedItems: [String: String]? { ["aid": String(aid), "bvid": bvid, "cid": String(cid)] }
    public init(aid: Int64, bvid: String, cid: Int64) { self.aid = aid; self.bvid = bvid; self.cid = cid }
}

/// 一句字幕，文字没有转义。
public struct SubtitleCue: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
}

public extension Array where Element == SubtitleCue {
    /// 某一时刻要显示的文字（按开始时间排好的列表）；同时有几句时分行。没有就是空的。
    func text(at time: Double) -> String {
        prefix { $0.start <= time }.filter { $0.end > time }.map(\.text).joined(separator: "\n")
    }
}

/// 一条可选字幕，已转成 WebVTT，交给本机 HLS 桥作为字幕轨（系统播放器负责解析和选择）。
public struct SubtitleFile: Sendable, Identifiable {
    public let id: String
    /// 语言代码（`LANGUAGE=`），B 站的 `ai-zh` 归一成 `zh`。
    public let language: String
    public let name: String
    public let isAI: Bool
    public let vtt: String
    /// 最后一条字幕的结束秒数，用来给字幕播放列表定时长。
    public let lastEnd: Double
    /// 和 `vtt` 同样的内容，给系统画不了字幕、要自己画的时候用（见 `LocalHLSBridge.carriesSubtitles`）。
    public let cues: [SubtitleCue]
    public init(id: String, language: String, name: String, isAI: Bool = false, vtt: String, lastEnd: Double, cues: [SubtitleCue] = []) {
        self.id = id; self.language = language; self.name = name; self.isAI = isAI; self.vtt = vtt; self.lastEnd = lastEnd; self.cues = cues
    }
}

public enum SubtitleService {
    /// 取这个视频的外挂字幕。任何一步失败都当作没有字幕（字幕是锦上添花，不能拖慢起播），整体限时。
    public static func load(aid: Int64, bvid: String, cid: Int64) async -> [SubtitleFile] {
        guard let envelope = try? await APIClient.shared.send(SubtitleListEndpoint(aid: aid, bvid: bvid, cid: cid)),
              envelope.code == 0, let items = envelope.data?.subtitle?.subtitles, !items.isEmpty else { return [] }
        var found: [(Int, SubtitleFile)] = []
        await withTaskGroup(of: (Int, SubtitleFile?).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask { (index, await file(for: item, id: String(index))) }
            }
            for await (index, file) in group { if let file { found.append((index, file)) } }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// 菜单里显示的名称：AI 识别的字幕一律带「AI 识别」标记（接口自带的「自动生成」不重复加）。
    static func displayName(for item: SubtitleListEndpoint.Item) -> String {
        var name = item.lanDoc.isEmpty ? item.lan : item.lanDoc
        if item.isAI, !name.contains("AI"), !name.contains("自动") { name += "（AI 识别）" }
        return name
    }

    private static func file(for item: SubtitleListEndpoint.Item, id: String) async -> SubtitleFile? {
        var raw = item.subtitleURL
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { raw = "https:" + raw } else if raw.hasPrefix("http://") { raw = "https://" + raw.dropFirst(7) }
        guard let url = URL(string: raw) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let converted = WebVTT.convert(json: data) else { return nil }
        let language = item.lan.hasPrefix("ai-") ? String(item.lan.dropFirst(3)) : item.lan
        return SubtitleFile(id: id, language: language.isEmpty ? "und" : language,
                            name: displayName(for: item), isAI: item.isAI,
                            vtt: converted.text, lastEnd: converted.lastEnd, cues: converted.cues)
    }
}

/// B 站字幕 JSON（`{"body":[{"from","to","content"}]}`）→ WebVTT。
public enum WebVTT {
    private struct Document: Decodable {
        struct Cue: Decodable { let from: Double; let to: Double; let content: String }
        let body: [Cue]
    }

    public static func convert(json: Data) -> (text: String, lastEnd: Double, cues: [SubtitleCue])? {
        guard let document = try? JSONDecoder().decode(Document.self, from: json), !document.body.isEmpty else { return nil }
        var out = "WEBVTT\n\n"
        var last = 0.0
        var cues: [SubtitleCue] = []
        for cue in document.body where cue.to > cue.from {
            let plain = cue.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { continue }
            let text = plain
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            out += "\(stamp(cue.from)) --> \(stamp(cue.to))\n\(text)\n\n"
            last = max(last, cue.to)
            cues.append(SubtitleCue(start: cue.from, end: cue.to, text: plain))
        }
        return last > 0 ? (out, last, cues.sorted { $0.start < $1.start }) : nil
    }

    static func stamp(_ seconds: Double) -> String {
        let ms = Int((max(seconds, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}

/// 接口里的一个时间点。
public struct ViewPoint: Decodable, Sendable {
    public let type: Int?
    public let from: Double
    public let to: Double
    public let content: String
    public let imgUrl: String?
}

/// 一个视频章节。
public struct VideoChapter: Sendable, Equatable, Identifiable {
    public let start: Double
    public let end: Double
    public let title: String
    /// 章节缩略图（接口给的是 http，这里已换成 https）。
    public let imageURL: URL?
    public var id: Double { start }
}

public enum ChapterService {
    /// 取这一集的章节；取不到或不足两段都当作没有。
    public static func load(aid: Int64, bvid: String, cid: Int64) async -> [VideoChapter] {
        guard let envelope = try? await APIClient.shared.send(SubtitleListEndpoint(aid: aid, bvid: bvid, cid: cid)),
              envelope.code == 0, let points = envelope.data?.viewPoints else { return [] }
        let chapters = points.filter { $0.type == 2 && $0.to > $0.from && !$0.content.isEmpty }
            .map { point in
                let image = point.imgUrl.flatMap { $0.isEmpty ? nil : URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
                return VideoChapter(start: point.from, end: point.to, title: point.content, imageURL: image)
            }
            .sorted { $0.start < $1.start }
        return chapters.count > 1 ? chapters : []
    }
}

public extension Array where Element == VideoChapter {
    /// 某一时刻所在的章节。
    func chapter(at time: Double) -> VideoChapter? { last { $0.start <= time + 0.5 } }
}
