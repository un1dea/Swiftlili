import Foundation
import AVFoundation
import Network
import SwiftliliKit

/// B 站点播是 DASH：视频、音频各一条 fMP4（`.m4s`），AVFoundation 不认。
/// 之前把两条流用 `AVMutableComposition` 合起来，结果 AVFoundation 要**把整条文件下载完**才能建好索引 —— 长视频一直"加载中"。
///
/// 这里换成**本机 HLS 桥**：读出每条 `.m4s` 自带的 `sidx`（分片索引），生成一份 HLS 播放列表（`EXT-X-BYTERANGE`），
/// 视频、音频作为同一个 master 下的两条轨道；分片请求由本机小服务器带着 Referer / Cookie 转发给 CDN。
/// 这样 AVPlayer 走的就是它最擅长的**边下边播的 HLS**：秒开、按需缓冲、拖动只取需要的分片。
public final class LocalHLSBridge: @unchecked Sendable {
    public static let shared = LocalHLSBridge()

    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private struct Session {
        var isHDR = false
        /// 同一条流的各个节点，第一个是当前在用的（见 `promote`）。
        var video: [URL]
        var audio: [URL]
        var headers: [String: String]
        var files: [String: String]   // 路径 → 播放列表文本
        var segments: [String: [(offset: Int, size: Int)]] = [:]   // 媒体文件 → 分片表（用于预取）
        var muxer: FragmentMuxer?      // 有值时音视频合成一条提供（`m.m3u8`）
    }

    private let queue = DispatchQueue(label: "life.vae.Swiftlili.hls")
    /// 是否向后预取分片。默认开。需要"起播阶段不预取"的播放器（macOS）在装载时关掉、真正开始播放后再打开：
    /// 切清晰度会带着播放位置，AVPlayer 会先取第 0 个分片确认轨道、再跳到播放位置所在的分片，
    /// 这时若按"第 0 个之后"去预取，几十 MB 的无关分片会和真正要播的那一段抢带宽。
    private var prefetchEnabled = true
    public func setPrefetchEnabled(_ on: Bool) { queue.async { self.prefetchEnabled = on } }
    /// 调试日志（带时间戳）。由 App 在需要时设置；没设置就什么都不做。
    nonisolated(unsafe) public static var logger: (@Sendable (String) -> Void)?
    private static func log(_ s: @autoclosure () -> String) {
        guard let logger else { return }
        logger(String(format: "[hls %.3f] ", CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 1000)) + s())
    }
    // 本机桥从 CDN 收到的累计字节数（加载提示里的网速用）。
    private static let meterLock = NSLock()
    nonisolated(unsafe) private static var meterTotal: Int64 = 0
    public static var receivedBytes: Int64 {
        meterLock.lock(); defer { meterLock.unlock() }
        return meterTotal
    }
    private static func meter(_ count: Int) {
        meterLock.lock(); meterTotal += Int64(count); meterLock.unlock()
    }
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var sessions: [String: Session] = [:]
    private var order: [String] = []
    private let urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    // MARK: - 对外

    /// 为一对 DASH 流准备好 HLS，返回 master 播放列表的本机地址。
    /// `video` / `audio` 是同一条流在各个节点上的地址，按优先级排好；哪个节点不通或给的数据不完整，就换下一个，播放中也一样。
    public func prepare(video: [URL], audio: [URL], headers: [String: String],
                 resolution: (Int, Int)? = nil, frameRate: Double? = nil, bandwidth: Int = 2_000_000,
                 subtitles: [SubtitleFile] = []) async throws -> URL {
        let port = try await ensureStarted()
        Self.log("prepare 开始 流式转发=\(streamToPlayer)")
        async let v = index(of: video, headers: headers)
        async let a = index(of: audio, headers: headers)
        let ((vi, video), (ai, audio)) = try await (v, a)
        Self.log("prepare 索引完成 video: init \(vi.initLength)B 分片 \(vi.segments.count) 个 前3个 \(vi.segments.prefix(3).map { "\($0.size / 1024)KB/\(String(format: "%.1f", $0.duration))s" }) | audio: init \(ai.initLength)B 分片 \(ai.segments.count) 个 前3个 \(ai.segments.prefix(3).map { "\($0.size / 1024)KB/\(String(format: "%.1f", $0.duration))s" })")
        let id = UUID().uuidString.prefix(8).lowercased()
        let vCodec = Self.codec(in: vi.initData, isVideo: true)
        let aCodec = Self.codec(in: ai.initData, isVideo: false)
        var master = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        master += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"a.m3u8\"\n"
        // 外挂字幕作为 HLS 的 WebVTT 字幕轨：系统播放器负责解析、选择（DEFAULT=NO / AUTOSELECT=NO = 默认关闭），
        // 画中画 / AirPlay 也由系统直接显示。
        var subtitleFiles: [String: String] = [:]
        let totalDuration = max(vi.segments.reduce(0) { $0 + $1.duration }, 1)
        for (i, sub) in subtitles.enumerated() {
            let name = sub.name.replacingOccurrences(of: "\"", with: "'")
            master += "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"sub\",NAME=\"\(name)\",LANGUAGE=\"\(sub.language)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"s\(i).m3u8\"\n"
            let length = max(totalDuration, sub.lastEnd)
            subtitleFiles["s\(i).m3u8"] = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(Int(length.rounded(.up)))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:\(String(format: "%.3f", length)),\ns\(i).vtt\n#EXT-X-ENDLIST\n"
            subtitleFiles["s\(i).vtt"] = sub.vtt
        }
        var info = "#EXT-X-STREAM-INF:BANDWIDTH=\(max(bandwidth, 100_000)),AUDIO=\"aud\",CLOSED-CAPTIONS=NONE"
        if !subtitles.isEmpty { info += ",SUBTITLES=\"sub\"" }
        var videoCodec = vCodec
        // HDR / 杜比视界要在 master 里声明（三端一样）：不声明，iOS 按 SDR 处理、亮度不对，macOS 直接打不开（-12927）。
        var hdr = ""
        if AVPlayer.eligibleForHDRPlayback {
            let range = Self.dynamicRange(in: vi.initData)
            if let replacement = range.codec { videoCodec = replacement }
            if let supplemental = range.supplemental { hdr += ",SUPPLEMENTAL-CODECS=\"\(supplemental)\"" }
            if let value = range.range { hdr += ",VIDEO-RANGE=\(value)" }
        }
        info += hdr
        // 带 HDR 声明的条目必须同时写分辨率和帧率，缺了会整条丢弃，报「不支持的 URL」。
        if !hdr.isEmpty {
            let size = resolution ?? (1920, 1080)
            info += ",RESOLUTION=\(size.0)x\(size.1)" + String(format: ",FRAME-RATE=%.3f", frameRate ?? 30)
        }
        if let videoCodec, let aCodec { info += ",CODECS=\"\(videoCodec),\(aCodec)\"" }
        if let resolution, !info.contains(",RESOLUTION=") { info += ",RESOLUTION=\(resolution.0)x\(resolution.1)" }
        master += info + "\nv.m3u8\n"
        var session = Session(video: video, audio: audio, headers: headers, files: [
            "master.m3u8": master,
            "v.m3u8": Self.playlist(for: vi, file: "v.m4s"),
            "a.m3u8": Self.playlist(for: ai, file: "a.m4s"),
        ].merging(subtitleFiles) { $1 })
        // 有的 HDR 流不写 `colr`，10 位 HEVC 也算上：误判只是少一个取色效果，漏判会让画面过曝。
        session.isHDR = Self.dynamicRange(in: vi.initData).range != nil || vCodec?.dropFirst(4).hasPrefix(".2.") == true
        session.segments["v.m4s"] = vi.segments.map { ($0.offset, $0.size) }
        session.segments["a.m4s"] = ai.segments.map { ($0.offset, $0.size) }
        // 系统认为没有 HDR 屏、屏幕其实能显示时（见 `CodecSelector.showsHDR`），PQ 流走 master 怎么写都打不开：
        // 不声明报 -12927，声明了整条流被拒绝（-11868）。只有单独一条媒体列表不做这项检查，所以把音视频合成一条。
        // 媒体列表带不了外挂字幕（macOS 由 `OverlaySubtitles` 自己画），只在必须时这样用；HLG（含杜比视界 8.4）不声明也能播，不走这里。
        if !AVPlayer.eligibleForHDRPlayback, Self.needsDeclaration(vi.initData, isHDR: session.isHDR),
           let muxer = FragmentMuxer(video: vi, audio: ai) {
            session.muxer = muxer
            session.files["m.m3u8"] = Self.playlist(for: muxer)
        }
        let entrance = session.muxer == nil ? "master.m3u8" : "m.m3u8"
        queue.sync {
            sessions[String(id)] = session
            order.append(String(id))
            while order.count > 4 { sessions[order.removeFirst()] = nil }
        }
        return URL(string: "http://127.0.0.1:\(port)/\(id)/\(entrance)")!
    }

    /// `prepare` 返回的地址是不是 HDR / 杜比视界。
    public func isHDR(_ master: URL) -> Bool {
        guard master.pathComponents.count > 1 else { return false }
        return queue.sync { sessions[master.pathComponents[1]]?.isHDR ?? false }
    }

    /// `prepare` 返回的地址里有没有外挂字幕轨。音视频合成一条的没有（媒体列表带不了），要显示只能界面自己画。
    public func carriesSubtitles(_ master: URL) -> Bool {
        guard master.pathComponents.count > 1 else { return true }
        return queue.sync { sessions[master.pathComponents[1]]?.muxer == nil }
    }

    /// 只播音频（听视频模式）：master 里只有音频流，不拉视频分片，省流量，后台播放也更稳。
    public func prepareAudioOnly(audio: [URL], headers: [String: String]) async throws -> URL {
        let port = try await ensureStarted()
        let (ai, audio) = try await index(of: audio, headers: headers)
        let id = UUID().uuidString.prefix(8).lowercased()
        var info = "#EXT-X-STREAM-INF:BANDWIDTH=128000"
        if let aCodec = Self.codec(in: ai.initData, isVideo: false) { info += ",CODECS=\"\(aCodec)\"" }
        let master = "#EXTM3U\n#EXT-X-VERSION:7\n" + info + "\na.m3u8\n"
        var session = Session(video: audio, audio: audio, headers: headers, files: [
            "master.m3u8": master,
            "a.m3u8": Self.playlist(for: ai, file: "a.m4s"),
        ])
        session.segments["a.m4s"] = ai.segments.map { ($0.offset, $0.size) }
        queue.sync {
            sessions[String(id)] = session
            order.append(String(id))
            while order.count > 4 { sessions[order.removeFirst()] = nil }
        }
        return URL(string: "http://127.0.0.1:\(port)/\(id)/master.m3u8")!
    }

    // MARK: - 直播 HLS（给分片补上签名参数）

    private struct LiveSource { let url: URL; let headers: [String: String] }
    private var liveSources: [String: LiveSource] = [:]
    private var liveOrder: [String] = []

    /// B 站直播的 HLS 播放列表里分片是**相对路径、不带签名参数**（`...-123.ts`），
    /// 而 CDN 要求分片请求带着播放列表地址上的整串查询参数，否则 404。AVPlayer 按相对路径解析时会把查询参数丢掉，于是整个直播流一直卡在"加载中"。
    /// 这里把直播播放列表放到本机转一道：每次请求都回源取最新列表，把所有分片 / 子列表改写成带参数的绝对地址。
    public func registerLive(url: URL, headers: [String: String]) async throws -> URL {
        let port = try await ensureStarted()
        let id = UUID().uuidString.prefix(8).lowercased()
        queue.sync {
            liveSources[String(id)] = LiveSource(url: url, headers: headers)
            liveOrder.append(String(id))
            if liveOrder.count > 6 { liveSources[liveOrder.removeFirst()] = nil }   // 淘汰最早登记的
        }
        return URL(string: "http://127.0.0.1:\(port)/live/\(id)/index.m3u8")!
    }

    private func serveLive(_ source: LiveSource, on connection: NWConnection) {
        var request = URLRequest(url: source.url)
        for (k, v) in source.headers { request.setValue(v, forHTTPHeaderField: k) }
        urlSession.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            guard let data, (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return self.respond(connection, 502, Data()) }
            self.respond(connection, 200, Data(Self.rewriteLive(text, base: source.url).utf8), type: "application/vnd.apple.mpegurl")
        }.resume()
    }

    public static func rewriteLive(_ text: String, base: URL) -> String {
        let query = base.query
        func absolute(_ ref: String) -> String {
            guard let resolved = URL(string: ref, relativeTo: base)?.absoluteURL else { return ref }
            guard let query, resolved.query == nil else { return resolved.absoluteString }
            return resolved.absoluteString + "?" + query
        }
        return text.components(separatedBy: "\n").map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return line }
            if t.hasPrefix("#") {
                // `#EXT-X-MAP:URI="init.mp4"` 之类带 URI 的标签
                guard let r = t.range(of: "URI=\""), let end = t[r.upperBound...].firstIndex(of: "\"") else { return line }
                let uri = String(t[r.upperBound..<end])
                return t.replacingCharacters(in: r.upperBound..<end, with: absolute(uri))
            }
            return absolute(t)
        }.joined(separator: "\n")
    }

    // MARK: - sidx 解析

    public struct StreamIndex {
        public var initData: Data
        public var initLength: Int
        public var segments: [(offset: Int, size: Int, duration: Double)]
        /// 第一个分片的开始时间（秒）。
        public var start = 0.0
    }

    /// 还有别的节点可换时，一个节点这么多秒没有任何数据就放弃它。
    private static let nodeTimeout = 8.0

    private func fetch(_ url: URL, headers: [String: String], range: ClosedRange<Int>, timeout: Double?) async throws -> Data {
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let (data, response) = try await urlSession.data(for: request)
        Self.meter(data.count)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else {
            throw Failure(message: "CDN 响应 \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return data
    }

    /// 依次向各个节点要分片索引，返回索引和重新排过的节点（能用的在最前面）。
    private func index(of urls: [URL], headers: [String: String]) async throws -> (StreamIndex, [URL]) {
        var lastError: Error = Failure(message: "没有可用的播放地址")
        for (i, url) in urls.enumerated() {
            do {
                let index = try await index(of: url, headers: headers, timeout: i < urls.count - 1 ? Self.nodeTimeout : nil)
                return (index, Self.promote(url, in: urls))
            } catch {
                try Task.checkCancellation()
                Self.log("节点读不到索引 \(url.host ?? "-")：\(error.localizedDescription)")
                lastError = error
            }
        }
        throw lastError
    }

    private static func promote(_ url: URL, in urls: [URL]) -> [URL] { [url] + urls.filter { $0 != url } }

    private func index(of url: URL, headers: [String: String], timeout: Double?) async throws -> StreamIndex {
        var pos = 0
        for _ in 0..<12 {
            let head = try await fetch(url, headers: headers, range: pos...(pos + 15), timeout: timeout)
            guard head.count >= 8 else { throw Failure(message: "媒体头不完整") }
            var size = Int(Self.u32(head, 0))
            let type = String(decoding: head[head.startIndex + 4 ..< head.startIndex + 8], as: UTF8.self)
            if size == 1, head.count >= 16 { size = Int(Self.u64(head, 8)) }
            guard size >= 8 else { throw Failure(message: "媒体格式异常") }
            if type == "sidx" {
                let body = try await fetch(url, headers: headers, range: pos...(pos + size - 1), timeout: timeout)
                let initData = pos > 0 ? try await fetch(url, headers: headers, range: 0...(pos - 1), timeout: timeout) : Data()
                return try Self.parseSidx(body, sidxEnd: pos + size, initData: initData)
            }
            if type == "moof" || type == "mdat" { break }
            pos += size
        }
        throw Failure(message: "没有找到分片索引（sidx）")
    }

    private static func parseSidx(_ d: Data, sidxEnd: Int, initData: Data) throws -> StreamIndex {
        let b = [UInt8](d)
        guard b.count >= 32 else { throw Failure(message: "sidx 过短") }
        let version = b[8]
        var p = 12 + 4                       // 跳过 size/type/version+flags/reference_ID
        let timescale = Double(u32(b, p)); p += 4
        var firstOffset = 0, start = 0.0
        if version == 0 { start = Double(u32(b, p)); p += 4; firstOffset = Int(u32(b, p)); p += 4 }
        else { start = Double(u64(b, p)); p += 8; firstOffset = Int(u64(b, p)); p += 8 }
        p += 2
        let count = Int(UInt16(b[p]) << 8 | UInt16(b[p + 1])); p += 2
        guard timescale > 0, b.count >= p + count * 12 else { throw Failure(message: "sidx 内容异常") }
        var offset = sidxEnd + firstOffset
        var segments: [(Int, Int, Double)] = []
        for _ in 0..<count {
            let size = Int(u32(b, p) & 0x7FFF_FFFF)
            let dur = Double(u32(b, p + 4)) / timescale
            segments.append((offset, size, dur))
            offset += size
            p += 12
        }
        return StreamIndex(initData: initData, initLength: initData.count, segments: segments, start: start / timescale)
    }

    private static func playlist(for index: StreamIndex, file: String) -> String {
        let target = Int((index.segments.map(\.duration).max() ?? 6).rounded(.up))
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(max(target, 1))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        s += "#EXT-X-MAP:URI=\"\(file)\",BYTERANGE=\"\(index.initLength)@0\"\n"
        for seg in index.segments {
            s += "#EXTINF:\(String(format: "%.5f", seg.duration)),\n#EXT-X-BYTERANGE:\(seg.size)@\(seg.offset)\n\(file)\n"
        }
        return s + "#EXT-X-ENDLIST\n"
    }

    private static func playlist(for muxer: FragmentMuxer) -> String {
        let target = Int((muxer.parts.map(\.duration).max() ?? 6).rounded(.up))
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(max(target, 1))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        s += "#EXT-X-MAP:URI=\"m.mp4\"\n"
        for (i, part) in muxer.parts.enumerated() { s += "#EXTINF:\(String(format: "%.5f", part.duration)),\nm\(i).m4s\n" }
        return s + "#EXT-X-ENDLIST\n"
    }

    /// 从初始化段读动态范围：`colr`（传输特性）与杜比视界配置 `dvcC` / `dvvC`。
    static func dynamicRange(in data: Data) -> (range: String?, codec: String?, supplemental: String?) {
        let b = [UInt8](data)
        func find(_ tag: String) -> Int? {
            let t = Array(tag.utf8)
            guard b.count > 12 else { return nil }
            return (0..<(b.count - 4)).first { b[$0] == t[0] && b[$0+1] == t[1] && b[$0+2] == t[2] && b[$0+3] == t[3] }
        }
        var range: String?, codec: String?, supplemental: String?
        if let i = find("colr"), b.count > i + 11 {
            switch Int(b[i+10]) << 8 | Int(b[i+11]) {
            case 16: range = "PQ"
            case 18: range = "HLG"
            default: break
            }
        }
        if let i = find("dvcC") ?? find("dvvC"), b.count > i + 8 {
            let profile = Int(b[i+6] >> 1), level = Int(b[i+6] & 1) << 5 | Int(b[i+7] >> 3), compatibility = Int(b[i+8] >> 4)
            let name = String(format: "dvh1.%02d.%02d", profile, level)
            if profile == 5 { codec = name; range = "PQ" }
            else if profile == 8, compatibility == 1 { supplemental = name + "/db1p"; range = "PQ" }
            else if profile == 8, compatibility == 4 { supplemental = name + "/db4h"; range = "HLG" }
        }
        return (range, codec, supplemental)
    }

    /// 不在 master 里声明就打不开的流：PQ，以及没写 `colr` 的 10 位画面（系统会改读码流里的参数，可能是 PQ）。
    /// 杜比视界 5 的颜色信息是「未指定」，不受这项检查。
    private static func needsDeclaration(_ data: Data, isHDR: Bool) -> Bool {
        let range = dynamicRange(in: data)
        return isHDR && range.codec == nil && range.range != "HLG"
    }

    /// 从初始化段里读出 CODECS 字符串（avcC / hvcC / 音频类型）。读不出就返回 nil（master 里省略 CODECS）。
    private static func codec(in data: Data, isVideo: Bool) -> String? {
        let b = [UInt8](data)
        func find(_ tag: String) -> Int? {
            let t = Array(tag.utf8)
            guard b.count > 8 else { return nil }
            for i in 0..<(b.count - 4) where b[i] == t[0] && b[i+1] == t[1] && b[i+2] == t[2] && b[i+3] == t[3] { return i }
            return nil
        }
        if isVideo {
            if let i = find("avcC"), b.count > i + 8 {
                return String(format: "avc1.%02X%02X%02X", b[i+5], b[i+6], b[i+7])
            }
            if let i = find("hvcC"), b.count > i + 16 {
                let profile = b[i+5] & 0x1F, space = ["", "A", "B", "C"][Int(b[i+5] >> 6)]
                let tier = (b[i+5] >> 5) & 1 == 1 ? "H" : "L"
                let compat = (UInt32(b[i+6]) << 24 | UInt32(b[i+7]) << 16 | UInt32(b[i+8]) << 8 | UInt32(b[i+9]))
                let rev = (0..<32).reduce(UInt32(0)) { $0 | (((compat >> UInt32($1)) & 1) << UInt32(31 - $1)) }
                let level = b[i+16]
                let tag = find("hev1") != nil ? "hev1" : "hvc1"
                return "\(tag).\(space)\(profile).\(String(rev, radix: 16)).\(tier)\(level).B0"
            }
            return nil
        }
        if find("mp4a") != nil { return "mp4a.40.2" }
        if find("ec-3") != nil { return "ec-3" }
        if find("fLaC") != nil { return "fLaC" }
        return nil
    }

    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        let s = d.startIndex + o
        return UInt32(d[s]) << 24 | UInt32(d[s+1]) << 16 | UInt32(d[s+2]) << 8 | UInt32(d[s+3])
    }
    private static func u64(_ d: Data, _ o: Int) -> UInt64 { UInt64(u32(d, o)) << 32 | UInt64(u32(d, o + 4)) }
    private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(b[o]) << 24 | UInt32(b[o+1]) << 16 | UInt32(b[o+2]) << 8 | UInt32(b[o+3]) }
    private static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(b, o)) << 32 | UInt64(u32(b, o + 4)) }

    // MARK: - 本机服务器

    /// 本机监听此刻是否可用（不会重建）。App 挂起一阵后回到前台时，用它判断已装载的播放项是否还连得上。
    public func isAlive() async -> Bool {
        guard port != 0, let existing = listener, case .ready = existing.state else { return false }
        return await isResponding(port: port)
    }

    private func ensureStarted() async throws -> UInt16 {
        // iOS 会在 App 挂起一段时间后回收监听套接字：`port` 还留着旧值，但端口已经没人监听，
        // AVPlayer 连上去就是"无法连接服务器"。所以必须核对监听器此刻仍然可用，否则重建。
        if port != 0, let existing = listener {
            // 状态可能还没来得及更新成 failed：再真连一次本机端口确认它确实在响应。
            if case .ready = existing.state, await isResponding(port: port) { return port }
            resetListener()
        }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        let listener = try NWListener(using: params, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = ResumeFlag()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard !resumed.done else { return }
                    resumed.done = true
                    self?.port = listener.port?.rawValue ?? 0
                    continuation.resume(returning: self?.port ?? 0)
                case .failed(let error):
                    // 启动后失败（例如挂起回收）：清掉端口，下次请求时重建。
                    if self?.listener === listener { self?.resetListener() }
                    guard !resumed.done else { return }
                    resumed.done = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    if self?.listener === listener { self?.resetListener() }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// 向本机端口发一个探测请求：只要收到任何 HTTP 响应（哪怕 404）就说明监听还活着。
    private func isResponding(port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/ping") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await urlSession.data(for: request)
            return response is HTTPURLResponse
        } catch { return false }
    }

    private func resetListener() {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        port = 0
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
                self.route(head, on: connection)
            } else if error != nil || isComplete {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buf)
            }
        }
    }

    private func route(_ head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return respond(connection, 400, Data()) }
        let comps = parts[1].split(separator: "/").map(String.init)
        if comps.count == 3, comps[0] == "live" {
            guard let source = liveSources[comps[1]] else { return respond(connection, 404, Data()) }
            return serveLive(source, on: connection)
        }
        guard comps.count == 2, let session = sessions[comps[0]] else { return respond(connection, 404, Data()) }
        lastRequest[comps[0]] = Date()
        let name = comps[1]
        if let text = session.files[name] {
            return respond(connection, 200, Data(text.utf8),
                           type: name.hasSuffix(".vtt") ? "text/vtt; charset=utf-8" : "application/vnd.apple.mpegurl")
        }
        if let muxer = session.muxer {
            if name == "m.mp4" { return respond(connection, 200, muxer.initData, type: "video/mp4") }
            if name.hasPrefix("m"), name.hasSuffix(".m4s"), let index = Int(name.dropFirst().dropLast(4)), muxer.parts.indices.contains(index) {
                return serveMuxed(index, muxer: muxer, session: session, id: comps[0], on: connection)
            }
        }
        guard name == "v.m4s" || name == "a.m4s" else { return respond(connection, 404, Data()) }
        var range: String?
        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            range = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        }
        let key = "\(comps[0])/\(name)/\(range ?? "")"
        let sink = Sink(connection)
        fetchCached(key: key, session: session, name: name, range: range, sink: sink)
        // 盯着播放器这条连接：它先断开（被取消）说明这个请求作废了。
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            guard isComplete || error != nil else { return }
            self?.queue.async { self?.abandon(key: key, sink: sink) }
        }
    }

    /// 合成的一段：画面分片和对应的音频分片各走平常的下载（缓存、预取、取消都一样），到齐后拼起来回复。
    private func serveMuxed(_ index: Int, muxer: FragmentMuxer, session: Session, id: String, on connection: NWConnection) {
        guard let video = session.segments["v.m4s"]?[index], let audio = session.segments["a.m4s"]?[muxer.parts[index].audio] else {
            return respond(connection, 404, Data())
        }
        let pieces = [("v.m4s", video)] + audio.map { ("a.m4s", $0) }
        var bodies = [Data?](repeating: nil, count: pieces.count)
        var finished = false
        var waiting: [(key: String, sink: Sink)] = []
        for (i, piece) in pieces.enumerated() {
            let range = "bytes=\(piece.1.offset)-\(piece.1.offset + piece.1.size - 1)"
            let sink = Sink(connection) { [weak self] status, body in
                guard let self, !finished else { return }
                guard status == 200 || status == 206 else { finished = true; return self.respond(connection, 502, Data()) }
                bodies[i] = body
                guard !bodies.contains(where: { $0 == nil }) else { return }
                finished = true
                if let data = muxer.segment(index, video: bodies[0]!, audio: bodies.dropFirst().map { $0! }) {
                    self.respond(connection, 200, data, type: "video/mp4")
                } else {
                    self.respond(connection, 500, Data())
                }
            }
            waiting.append(("\(id)/\(piece.0)/\(range)", sink))
        }
        for (i, item) in waiting.enumerated() {
            fetchCached(key: item.key, session: session, name: pieces[i].0, range: String(item.key.split(separator: "/").last ?? ""), sink: item.sink)
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, waiting] _, _, isComplete, error in
            guard isComplete || error != nil else { return }
            self?.queue.async { for item in waiting { self?.abandon(key: item.key, sink: item.sink) } }
        }
    }

    /// 一个播放器请求（一条本机连接）。分片边从 CDN 下、边转给它：
    /// 以前是整段下完才一次性回复，AVPlayer 在这期间收不到任何字节，会把"迟迟没动静"的请求取消重来
    /// （4K / 杜比的分片十几 MB，在 30Mbps 下要 5 秒左右，正好卡在它的耐心边缘）。
    private final class Sink: @unchecked Sendable {
        let id = UUID()
        let connection: NWConnection
        var headSent = false
        /// 有值时分片下完交给它，不直接回复（合成的分片要等几块到齐）。
        let collect: ((_ status: Int, _ body: Data) -> Void)?
        init(_ c: NWConnection, collect: ((Int, Data) -> Void)? = nil) { connection = c; self.collect = collect }
    }

    private struct CacheEntry {
        var result: (Int, Data, String?)?          // 下完之后的完整结果
        var sinks: [Sink] = []                     // 正在等这个分片的播放器请求；空 = 只是预取
        var touched = Date()
        var task: URLSessionDataTask?
        var head: (status: Int, contentRange: String?, length: Int)?
        var partial = Data()                       // 已下载的部分
        var sessionID = ""
        var name = ""
        var range: String?
        var hadPlayerRequest = false
        var nodes: [URL] = []                      // 还能试的节点，第一个是正在用的
    }

    /// 是否边下边转给播放器。默认**关**：实测边下边转后，AVPlayer 要连续下完好几个 4K / 杜比分片才报告就绪，
    /// 切清晰度和拖进度条反而更慢（见 2025-12 的日志）。留着开关方便对比：`defaults write life.vae.Swiftlili hlsStreaming -bool YES`。
    private let streamToPlayer = UserDefaults.standard.bool(forKey: "hlsStreaming")

    private var cache: [String: CacheEntry] = [:]
    private var taskKeys: [Int: String] = [:]     // URLSessionTask.taskIdentifier → cache key

    /// 流式下载的代理：把 URLSession 的回调转到桥的串行队列上。
    private final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var bridge: LocalHLSBridge?
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            completionHandler(.allow)
            let id = dataTask.taskIdentifier
            bridge?.queue.async { self.bridge?.onHead(id, response) }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let id = dataTask.taskIdentifier
            LocalHLSBridge.meter(data.count)
            bridge?.queue.async { self.bridge?.onData(id, data) }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let id = task.taskIdentifier
            bridge?.queue.async { self.bridge?.onComplete(id, error) }
        }
    }
    private let loader = Loader()
    private lazy var streamSession: URLSession = {
        loader.bridge = self
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config, delegate: loader, delegateQueue: nil)
    }()

    /// 播放器那一端的连接断了（seek / 换清晰度时 AVPlayer 会取消还没回来的请求）：
    /// 如果这个分片还没下完、也没有别的请求在等它，就把向 CDN 的下载一并取消，别再白占带宽。
    private func abandon(key: String, sink: Sink) {
        guard var entry = cache[key], entry.result == nil else { return }
        let before = entry.sinks.count
        entry.sinks.removeAll { $0 === sink }
        guard entry.sinks.count < before else { return }   // 这个请求不在该条目里（条目已换成别的请求）：不动
        cache[key] = entry
        if !entry.sinks.isEmpty { return }
        // 没人等了，但先别急着断开 CDN 下载：AVPlayer 对"超过约 5 秒还没回来"的请求会取消，过 1–7 秒再重发同一个范围。
        // 若这里就取消，重发得从头再下，网速一慢就永远赶不上。所以只要播放器还在这附近，就继续下着等它重发；
        // 已经跳到别处（seek）的才马上取消。
        let grace = isNearPlayer(entry) ? 20 : 0.4
        let taskID = entry.task?.taskIdentifier
        queue.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self, let e = self.cache[key], e.result == nil, e.sinks.isEmpty,
                  e.task?.taskIdentifier == taskID else { return }
            self.cancelEntry(key, e)
            Self.log("取消无人等待的分片 \(key.split(separator: "/").dropFirst().joined(separator: " "))")
        }
    }

    /// 播放器最近一次要的是第几个分片：`会话/文件` → 序号。
    private var playerIndex: [String: Int] = [:]

    private func segmentIndex(_ range: String?, session id: String, name: String) -> Int? {
        guard let range, let eq = range.firstIndex(of: "="),
              let start = Int(range[range.index(after: eq)...].split(separator: "-").first ?? "") else { return nil }
        return sessions[id]?.segments[name]?.firstIndex { $0.offset == start }
    }

    private func isNearPlayer(_ entry: CacheEntry) -> Bool {
        guard let last = playerIndex["\(entry.sessionID)/\(entry.name)"],
              let index = segmentIndex(entry.range, session: entry.sessionID, name: entry.name) else { return false }
        return (last - 1...last + 6).contains(index)
    }

    /// 播放器最后一次向某个会话要数据的时间。
    private var lastRequest: [String: Date] = [:]

    /// 画面一直在等数据时问：这条流是不是要重新装载了。
    /// 分片连着取不到约半分钟（断网），系统播放器就彻底放弃：网络恢复、拖进度都不再发请求，播放项也不报失败，只能换一个。
    /// 所以两个条件都要满足：播放器已经不来要数据了，并且 CDN 现在连得上（断网时换了也白换）。
    public func needsReload(_ master: URL) async -> Bool {
        guard master.pathComponents.count > 1 else { return false }
        let id = master.pathComponents[1]
        // 正常缓冲时总有请求挂着；被它取消后，最多过 7 秒就会重发。
        let abandoned: Session? = queue.sync {
            guard let session = sessions[id], let last = lastRequest[id], Date().timeIntervalSince(last) > 10,
                  !cache.values.contains(where: { $0.sessionID == id && !$0.sinks.isEmpty }) else { return nil }
            return session
        }
        guard let abandoned else { return false }
        for url in abandoned.video {
            var request = URLRequest(url: url)
            for (k, v) in abandoned.headers { request.setValue(v, forHTTPHeaderField: k) }
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            request.timeoutInterval = Self.nodeTimeout
            // 有回应就算连得上：地址过期回的 403 也要重新装载（会换新地址）。
            if (try? await urlSession.data(for: request)) != nil { return true }
        }
        return false
    }

    /// 记下播放器要到哪了；跳走以后，原来位置附近没人等的下载就不用留了。
    private func playerRequested(session id: String, name: String, range: String?) {
        guard let index = segmentIndex(range, session: id, name: name) else { return }
        let slot = "\(id)/\(name)"
        guard playerIndex[slot] != index else { return }
        playerIndex[slot] = index
        for (k, e) in cache where e.sessionID == id && e.name == name && e.result == nil && e.sinks.isEmpty && !isNearPlayer(e) {
            cancelEntry(k, e)
        }
    }

    private func cancelEntry(_ key: String, _ entry: CacheEntry) {
        if let task = entry.task { taskKeys[task.taskIdentifier] = nil; task.cancel() }
        startTimes[key] = nil
        cache[key] = nil
    }

    /// 装载新视频 / 切换清晰度时：旧会话还没下完的分片已经没用，立刻全部取消（包括还在宽限期的），
    /// 免得它们和新流的索引读取、第一个分片抢带宽（实测会让 prepare 多花 1~2 秒）。
    public func cancelAllPending() {
        queue.async {
            for (k, e) in self.cache where e.result == nil { self.cancelEntry(k, e) }
            self.playerIndex = [:]
        }
    }

    /// 取消所有还在下载、且没有播放器在等的预取请求。跳转（seek）时调用：旧位置之后的分片已经没用了，
    /// 不取消的话它们会和新位置要播的那段分片抢带宽，表现为拖进度条后卡住。
    public func cancelPendingPrefetch() {
        queue.async {
            for (k, e) in self.cache where e.result == nil && e.sinks.isEmpty { self.cancelEntry(k, e) }
        }
    }

    /// 在 `queue` 上调用。命中缓存直接整段回；正在下就接上（先补发已下载的部分）；否则发请求。
    private func fetchCached(key: String, session: Session, name: String, range: String?, sink: Sink? = nil) {
        if sink != nil { playerRequested(session: String(key.split(separator: "/").first ?? ""), name: name, range: range) }
        if var entry = cache[key] {
            entry.touched = Date()
            if let r = entry.result {
                cache[key] = entry
                if let sink { deliver(r, to: sink) }
                return
            }
            if let sink {
                entry.sinks.append(sink)
                entry.hadPlayerRequest = true
                if streamToPlayer, sink.collect == nil, let h = entry.head, h.length >= 0 {
                    sendHead(sink, h)
                    if !entry.partial.isEmpty { sink.connection.send(content: entry.partial, completion: .contentProcessed { _ in }) }
                }
            }
            cache[key] = entry
            return
        }
        var entry = CacheEntry()
        entry.sessionID = String(key.split(separator: "/").first ?? "")
        entry.name = name
        entry.range = range
        if let sink { entry.sinks = [sink]; entry.hadPlayerRequest = true }
        entry.nodes = name == "v.m4s" ? session.video : session.audio
        startTimes[key] = CFAbsoluteTimeGetCurrent()
        Self.log("取分片开始 \(name) \(range ?? "全部")")
        download(key: key, entry: entry, headers: session.headers)
    }

    /// 向 `entry.nodes` 的第一个节点要这个分片。
    private func download(key: String, entry: CacheEntry, headers: [String: String]) {
        guard let node = entry.nodes.first else { return }
        var entry = entry
        var request = URLRequest(url: node)
        if entry.nodes.count > 1 { request.timeoutInterval = Self.nodeTimeout }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let range = entry.range { request.setValue(range, forHTTPHeaderField: "Range") }
        let task = streamSession.dataTask(with: request)
        entry.task = task
        cache[key] = entry
        taskKeys[task.taskIdentifier] = key
        #if DEBUG
        if debugDelay > 0 { queue.asyncAfter(deadline: .now() + debugDelay) { task.resume() }; return }
        #endif
        task.resume()
    }
    #if DEBUG
    private var debugDelay = 0.0
    /// 每个分片晚这么多秒才开始下载，用来模拟断流。
    public func debugDelaySegments(_ seconds: Double) { queue.async { self.debugDelay = seconds } }
    #endif
    private var startTimes: [String: CFAbsoluteTime] = [:]

    private func sendHead(_ sink: Sink, _ h: (status: Int, contentRange: String?, length: Int)) {
        guard !sink.headSent, sink.collect == nil else { return }
        sink.headSent = true
        var head = "HTTP/1.1 \(h.status) \(h.status == 206 ? "Partial Content" : "OK")\r\n"
        head += "Content-Type: video/mp4\r\nContent-Length: \(h.length)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
        if let cr = h.contentRange { head += "Content-Range: \(cr)\r\n" }
        head += "\r\n"
        sink.connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    private func onHead(_ id: Int, _ response: URLResponse) {
        guard let key = taskKeys[id], var entry = cache[key], let http = response as? HTTPURLResponse else { return }
        let length = http.expectedContentLength >= 0 ? Int(http.expectedContentLength) : -1
        let h = (status: http.statusCode, contentRange: http.value(forHTTPHeaderField: "Content-Range"), length: length)
        entry.head = h
        if streamToPlayer && h.length >= 0 && (h.status == 200 || h.status == 206) { for sink in entry.sinks { sendHead(sink, h) } }
        cache[key] = entry
    }

    private func onData(_ id: Int, _ data: Data) {
        guard let key = taskKeys[id], let sinks = cache[key]?.sinks else { return }
        cache[key]?.partial.append(data)     // 就地追加：先取出再改会把已下载的部分整块复制一遍（O(n²)）
        for sink in sinks where sink.headSent { sink.connection.send(content: data, completion: .contentProcessed { _ in }) }
    }

    private func onComplete(_ id: Int, _ error: Error?) {
        guard let key = taskKeys[id], var entry = cache[key] else { return }
        taskKeys[id] = nil
        let isComplete = error == nil && (entry.head?.status == 200 || entry.head?.status == 206)
            && Self.isWhole(entry.partial.count, range: entry.range, head: entry.head)
        if !isComplete {
            Self.log("取分片失败 \(entry.name) \(entry.range ?? "全部") 节点 \(entry.nodes.first?.host ?? "-") 状态 \(entry.head?.status ?? 0) 收到 \(entry.partial.count)B \(error?.localizedDescription ?? "")")
            // 换下一个节点重下这一段。已经转发了一半给播放器的（`hlsStreaming`）没法换，只能断开让它重试。
            if entry.nodes.count > 1, !entry.sinks.contains(where: \.headSent), let session = sessions[entry.sessionID] {
                entry.nodes.removeFirst()
                entry.head = nil
                entry.partial = Data()
                return download(key: key, entry: entry, headers: session.headers)
            }
        }
        let dt = CFAbsoluteTimeGetCurrent() - (startTimes.removeValue(forKey: key) ?? CFAbsoluteTimeGetCurrent())
        guard isComplete, let h = entry.head else {
            // 失败：没发过响应头的回 502；已经发了一半的只能断开，让播放器重试。
            for sink in entry.sinks { if sink.headSent { sink.connection.cancel() } else { deliver((502, Data(), nil), to: sink) } }
            cache[key] = nil
            return
        }
        Self.log("取分片完成 \(entry.name) \(entry.range ?? "全部") \(entry.partial.count / 1024)KB 用时 \(String(format: "%.2f", dt))s ≈ \(String(format: "%.1f", Double(entry.partial.count) * 8 / 1_000_000 / max(dt, 0.001)))Mbps")
        // 靠换节点才下完的：之后的分片直接用这个节点。
        if let node = entry.nodes.first, var session = sessions[entry.sessionID] {
            if entry.name == "v.m4s", entry.nodes.count < session.video.count { session.video = Self.promote(node, in: session.video) }
            if entry.name == "a.m4s", entry.nodes.count < session.audio.count { session.audio = Self.promote(node, in: session.audio) }
            sessions[entry.sessionID] = session
        }
        let body = entry.partial
        entry.result = (h.status, body, h.contentRange)
        entry.partial = Data()
        for sink in entry.sinks {
            if sink.headSent {
                sink.connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                     completion: .contentProcessed { _ in sink.connection.cancel() })
            } else {
                deliver((h.status, body, h.contentRange), to: sink)
            }
        }
        let hadPlayer = entry.hadPlayerRequest
        entry.sinks = []
        cache[key] = entry
        trimCache()
        // 预取只在播放器允许时做（见 `prefetchEnabled`），并且只在"播放器要的分片"下完之后触发。
        if hadPlayer, prefetchEnabled, let session = sessions[entry.sessionID] {
            prefetch(after: entry.range, session: session, id: entry.sessionID, name: entry.name)
        }
    }

    /// 收到的字节数够不够。有的节点文件不全：照常回 206，传到一半就结束，不一定报错。
    static func isWhole(_ received: Int, range: String?, head: (status: Int, contentRange: String?, length: Int)?) -> Bool {
        guard let head else { return false }
        if head.length >= 0, received < head.length { return false }
        guard head.status == 206, let bounds = range?.split(separator: "=").last?.split(separator: "-"), bounds.count == 2,
              let start = Int(bounds[0]), var end = Int(bounds[1]) else { return true }
        if let total = head.contentRange?.split(separator: "/").last.flatMap({ Int($0) }) { end = min(end, total - 1) }
        return received >= end - start + 1
    }

    private func deliver(_ result: (status: Int, body: Data, contentRange: String?), to sink: Sink) {
        if let collect = sink.collect { return collect(result.status, result.body) }
        respond(sink.connection, result.status, result.body, type: result.body.isEmpty ? "text/plain" : "video/mp4",
                extra: result.contentRange.map { ["Content-Range: \($0)"] } ?? [])
    }

    private func trimCache() {
        guard cache.count > 24 else { return }
        let stale = cache.filter { $0.value.result != nil }.sorted { $0.value.touched < $1.value.touched }
        for (k, _) in stale.prefix(cache.count - 16) { cache[k] = nil }
    }

    private func prefetch(after range: String?, session: Session, id: String, name: String) {
        guard let table = session.segments[name], let i = segmentIndex(range, session: id, name: name) else { return }
        for j in (i + 1)..<min(i + 4, table.count) where j > i {
            let seg = table[j]
            let r = "bytes=\(seg.offset)-\(seg.offset + seg.size - 1)"
            fetchCached(key: "\(id)/\(name)/\(r)", session: session, name: name, range: r)
        }
    }

    private func respond(_ connection: NWConnection, _ status: Int, _ body: Data,
                         type: String = "text/plain", extra: [String] = []) {
        var head = "HTTP/1.1 \(status) \(status == 206 ? "Partial Content" : status == 200 ? "OK" : "Error")\r\n"
        head += "Content-Type: \(type)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
        for e in extra { head += e + "\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        connection.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class ResumeFlag: @unchecked Sendable { var done = false }
