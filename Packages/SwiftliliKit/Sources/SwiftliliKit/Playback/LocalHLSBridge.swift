import Foundation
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
        var video: URL
        var audio: URL
        var headers: [String: String]
        var files: [String: String]   // 路径 → 播放列表文本
        var segments: [String: [(offset: Int, size: Int)]] = [:]   // 媒体文件 → 分片表（用于预取）
    }

    private let queue = DispatchQueue(label: "life.vae.Swiftlili.hls")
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
    public func prepare(video: URL, audio: URL, headers: [String: String],
                 resolution: (Int, Int)? = nil, bandwidth: Int = 2_000_000) async throws -> URL {
        let port = try await ensureStarted()
        async let v = index(of: video, headers: headers)
        async let a = index(of: audio, headers: headers)
        let (vi, ai) = try await (v, a)
        let id = UUID().uuidString.prefix(8).lowercased()
        let vCodec = Self.codec(in: vi.initData, isVideo: true)
        let aCodec = Self.codec(in: ai.initData, isVideo: false)
        var master = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        master += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"a.m3u8\"\n"
        var info = "#EXT-X-STREAM-INF:BANDWIDTH=\(max(bandwidth, 100_000)),AUDIO=\"aud\""
        if let vCodec, let aCodec { info += ",CODECS=\"\(vCodec),\(aCodec)\"" }
        if let resolution { info += ",RESOLUTION=\(resolution.0)x\(resolution.1)" }
        master += info + "\nv.m3u8\n"
        var session = Session(video: video, audio: audio, headers: headers, files: [
            "master.m3u8": master,
            "v.m3u8": Self.playlist(for: vi, file: "v.m4s"),
            "a.m3u8": Self.playlist(for: ai, file: "a.m4s"),
        ])
        session.segments["v.m4s"] = vi.segments.map { ($0.offset, $0.size) }
        session.segments["a.m4s"] = ai.segments.map { ($0.offset, $0.size) }
        queue.sync {
            sessions[String(id)] = session
            order.append(String(id))
            while order.count > 4 { sessions[order.removeFirst()] = nil }
        }
        return URL(string: "http://127.0.0.1:\(port)/\(id)/master.m3u8")!
    }

    /// 只播音频（听视频模式）：master 里只有音频流，不拉视频分片，省流量，后台播放也更稳。
    public func prepareAudioOnly(audio: URL, headers: [String: String]) async throws -> URL {
        let port = try await ensureStarted()
        let ai = try await index(of: audio, headers: headers)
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

    /// B 站直播的 HLS 播放列表里分片是**相对路径、不带签名参数**（`...-123.ts`），
    /// 而 CDN 要求分片请求带着播放列表地址上的整串查询参数，否则 404。AVPlayer 按相对路径解析时会把查询参数丢掉，于是整个直播流一直卡在"加载中"。
    /// 这里把直播播放列表放到本机转一道：每次请求都回源取最新列表，把所有分片 / 子列表改写成带参数的绝对地址。
    public func registerLive(url: URL, headers: [String: String]) async throws -> URL {
        let port = try await ensureStarted()
        let id = UUID().uuidString.prefix(8).lowercased()
        queue.sync {
            liveSources[String(id)] = LiveSource(url: url, headers: headers)
            if liveSources.count > 6, let first = liveSources.keys.first { liveSources[first] = nil }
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
    }

    private func fetch(_ url: URL, headers: [String: String], range: ClosedRange<Int>) async throws -> Data {
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else {
            throw Failure(message: "CDN 响应 \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return data
    }

    private func index(of url: URL, headers: [String: String]) async throws -> StreamIndex {
        var pos = 0
        for _ in 0..<12 {
            let head = try await fetch(url, headers: headers, range: pos...(pos + 15))
            guard head.count >= 8 else { throw Failure(message: "媒体头不完整") }
            var size = Int(Self.u32(head, 0))
            let type = String(decoding: head[head.startIndex + 4 ..< head.startIndex + 8], as: UTF8.self)
            if size == 1, head.count >= 16 { size = Int(Self.u64(head, 8)) }
            guard size >= 8 else { throw Failure(message: "媒体格式异常") }
            if type == "sidx" {
                let body = try await fetch(url, headers: headers, range: pos...(pos + size - 1))
                let initData = pos > 0 ? try await fetch(url, headers: headers, range: 0...(pos - 1)) : Data()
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
        var firstOffset = 0
        if version == 0 { p += 4; firstOffset = Int(u32(b, p)); p += 4 }
        else { p += 8; firstOffset = Int(u64(b, p)); p += 8 }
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
        return StreamIndex(initData: initData, initLength: initData.count, segments: segments)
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
        let name = comps[1]
        if let text = session.files[name] {
            return respond(connection, 200, Data(text.utf8), type: "application/vnd.apple.mpegurl")
        }
        guard name == "v.m4s" || name == "a.m4s" else { return respond(connection, 404, Data()) }
        var range: String?
        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            range = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        }
        let key = "\(comps[0])/\(name)/\(range ?? "")"
        // 倍速（3x）时消耗速度是 3 倍，AVPlayer 一次只取一个分片，延迟会拖垮缓冲 → 服务端向后预取几个分片放进内存。
        prefetch(after: range, session: session, id: comps[0], name: name)
        fetchCached(key: key, session: session, name: name, range: range) { [weak self] status, data, contentRange in
            guard let self else { return }
            guard let data else { return self.respond(connection, 502, Data()) }
            self.respond(connection, status, data, type: "video/mp4",
                         extra: contentRange.map { ["Content-Range: \($0)"] } ?? [])
        }
    }

    private struct CacheEntry {
        var result: (Int, Data, String?)?
        var waiters: [(Int, Data?, String?) -> Void] = []
        var touched = Date()
    }
    private var cache: [String: CacheEntry] = [:]

    /// 在 `queue` 上调用。命中缓存直接回；正在取就排队；否则发请求。
    private func fetchCached(key: String, session: Session, name: String, range: String?,
                             completion: @escaping (Int, Data?, String?) -> Void) {
        if var entry = cache[key] {
            entry.touched = Date()
            if let r = entry.result { cache[key] = entry; return completion(r.0, r.1, r.2) }
            entry.waiters.append(completion)
            cache[key] = entry
            return
        }
        cache[key] = CacheEntry(result: nil, waiters: [completion])
        var request = URLRequest(url: name == "v.m4s" ? session.video : session.audio)
        for (k, v) in session.headers { request.setValue(v, forHTTPHeaderField: k) }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        urlSession.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                let http = response as? HTTPURLResponse
                let waiters = self.cache[key]?.waiters ?? []
                if let http, let data {
                    let cr = http.value(forHTTPHeaderField: "Content-Range")
                    self.cache[key] = CacheEntry(result: (http.statusCode, data, cr), waiters: [])
                    waiters.forEach { $0(http.statusCode, data, cr) }
                } else {
                    self.cache[key] = nil
                    waiters.forEach { $0(502, nil, nil) }
                }
                self.trimCache()
            }
        }.resume()
    }

    private func trimCache() {
        guard cache.count > 24 else { return }
        let stale = cache.filter { $0.value.result != nil }.sorted { $0.value.touched < $1.value.touched }
        for (k, _) in stale.prefix(cache.count - 16) { cache[k] = nil }
    }

    private func prefetch(after range: String?, session: Session, id: String, name: String) {
        guard let range, let table = session.segments[name],
              let eq = range.firstIndex(of: "="),
              let start = Int(range[range.index(after: eq)...].split(separator: "-").first ?? "") else { return }
        guard let i = table.firstIndex(where: { $0.offset == start }) else { return }
        for j in (i + 1)..<min(i + 4, table.count) where j > i {
            let seg = table[j]
            let r = "bytes=\(seg.offset)-\(seg.offset + seg.size - 1)"
            fetchCached(key: "\(id)/\(name)/\(r)", session: session, name: name, range: r) { _, _, _ in }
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
