import Foundation
import SwiftliliKit

@MainActor
public final class PlaybackService {
    public static let shared = PlaybackService()

    /// 一次取流的结果：**候选地址列表**（按节点优劣排好）+ 原始载荷。
    public struct StreamCandidates: Sendable {
        public let video: [URL]
        public let audio: [URL]
        /// 实际选中的视频流（档位以它为准）。
        public let videoStream: DASHStream
        public let payload: PlayURLPayload

        public var first: (URL, URL)? {
            guard let v = video.first, let a = audio.first else { return nil }
            return (v, a)
        }
    }

    /// 取流，并保留每个流的**全部候选节点**。
    ///
    /// 之所以不只返回一条：B 站的 CDN 节点会间歇性拒服务（实测同一条 URL、
    /// 同一套请求头，curl 与独立播放器都正常，App 内约一半概率 400）。
    /// 把候选留全，加载失败才能换节点重试。
    public func streamCandidates(bvid: String, cid: Int64, quality: Int) async throws -> StreamCandidates {
        let best = quality == CodecSelector.bestQuality
        // qn=0 在 B 站等于没指定（只给默认低档），取最高档要按 127 请求。
        let envelope = try await APIClient.shared.send(PlayURLEndpoint(bvid: bvid, cid: cid, quality: best ? 127 : quality))
        guard envelope.code == 0, let payload = envelope.data,
              let video = CodecSelector.video(from: payload.dash.video, quality: best ? quality : payload.quality),
              let audio = CodecSelector.audio(from: payload.dash.audio) else {
            throw APIError.server(code: envelope.code, message: envelope.message)
        }
        let videoURLs = candidateURLs(for: video)
        let audioURLs = candidateURLs(for: audio)
        guard !videoURLs.isEmpty, !audioURLs.isEmpty else {
            throw APIError.server(code: envelope.code, message: envelope.message)
        }
        return StreamCandidates(video: videoURLs, audio: audioURLs, videoStream: video, payload: payload)
    }

    /// 兼容用的便捷入口：只要每个流的首选地址。
    public func dashStreams(bvid: String, cid: Int64, quality: Int) async throws -> (URL, URL, PlayURLPayload) {
        let result = try await streamCandidates(bvid: bvid, cid: cid, quality: quality)
        guard let first = result.first else {
            throw APIError.server(code: -1, message: "没有可用的播放地址")
        }
        return (first.0, first.1, result.payload)
    }

    /// 按优先级排好的候选地址。
    ///
    /// `preferredURL` 只挑了"第一个看起来最合适的"，但 B 站的 CDN 节点会**间歇性
    /// 返回 400/403**（实测：同一条 URL、同一套请求头，curl 与独立播放器都正常，
    /// App 内却约一半概率被拒）。因此这里保留**全部候选**，从优到劣：
    ///
    /// 1. 非 mcdn 的 https 且不带端口（最稳，B 站的 mcdn 节点对第三方客户端不友好）
    /// 2. 其余 https
    /// 3. 剩下的（包括 mcdn / 带端口）
    ///
    /// 同一个 baseUrl 与 backupUrl 混在一起去重，避免重复试同一个节点。
    public func candidateURLs(for stream: DASHStream) -> [URL] {
        let raw = ([stream.baseURL] + (stream.backupURL ?? [])).compactMap(URL.init(string:))
        var seen = Set<String>()
        let unique = raw.filter { seen.insert($0.absoluteString).inserted }

        func rank(_ url: URL) -> Int {
            let isHTTPS = url.scheme == "https"
            let hasPort = url.port != nil
            let isMcdn = url.host?.contains("mcdn") ?? false
            if isHTTPS, !hasPort, !isMcdn { return 0 }
            if isHTTPS, !isMcdn { return 1 }
            if isHTTPS { return 2 }
            return 3
        }
        return unique.sorted { rank($0) < rank($1) }
    }
}
