import Foundation

public actor DanmakuService {
    public static let shared = DanmakuService()
    public static let segmentDuration: TimeInterval = 6 * 60

    private struct SegmentKey: Hashable {
        let cid: Int64
        let index: Int
    }

    private var segmentCache: [SegmentKey: [DanmakuMessage]] = [:]

    public func load(cid: Int64, segment: Int = 1) async throws -> [DanmakuMessage] {
        let key = SegmentKey(cid: cid, index: segment)
        if let cached = segmentCache[key] { return cached }

        var components = URLComponents(string: "https://api.bilibili.com/x/v2/dm/web/seg.so")!
        components.queryItems = [.init(name: "type", value: "1"), .init(name: "oid", value: String(cid)), .init(name: "segment_index", value: String(segment))]
        var request = URLRequest(url: components.url!)
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.invalidResponse }
        let messages = ProtobufDanmakuParser.parse(data)
        segmentCache[key] = messages
        return messages
    }

    public func invalidate(cid: Int64, at playbackTime: TimeInterval) {
        let segment = max(1, Int(max(0, playbackTime) / Self.segmentDuration) + 1)
        segmentCache.removeValue(forKey: SegmentKey(cid: cid, index: segment))
    }
}

private enum ProtobufDanmakuParser {
    static func parse(_ data: Data) -> [DanmakuMessage] {
        var reader = WireReader(data); var messages: [DanmakuMessage] = []
        while let tag = reader.varint() {
            let field = tag >> 3, wire = tag & 7
            if field == 1, wire == 2, let bytes = reader.bytes() { if let message = parseElement(bytes) { messages.append(message) } }
            else { reader.skip(wire: wire) }
        }
        return messages.sorted { $0.time < $1.time }
    }

    private static func parseElement(_ data: Data) -> DanmakuMessage? {
        var reader = WireReader(data)
        var id: UInt64 = 0
        var progress: UInt64 = 0
        var color: UInt64 = 0xFFFFFF
        var fontSize: UInt64 = 25
        var text = ""
        // 这三个字段以前被直接 skip 掉，导致客户端没有任何可过滤维度。
        var mode: UInt64 = 1      // 字段 3：类型（1/2/3 滚动，4 底部，5 顶部，6 逆向）
        var pool: UInt64 = 0      // 字段 11：所属池（0 普通，1 字幕，2 特殊）
        var midHash = ""          // 字段 6：发送者 mid 的 CRC32
        var weight: UInt64 = 0    // 字段 9：权重（文档区间 [1,10]）
        var attr: UInt64 = 0      // 字段 13：属性位（bit0 保护 / bit2 高赞）
        while let tag = reader.varint() {
            let field = tag >> 3, wire = tag & 7
            switch (field, wire) {
            case (1, 0): id = reader.varint() ?? 0
            case (2, 0): progress = reader.varint() ?? 0
            case (3, 0): mode = reader.varint() ?? mode
            case (4, 0): fontSize = reader.varint() ?? fontSize
            case (5, 0): color = reader.varint() ?? color
            case (6, 2): if let bytes = reader.bytes() { midHash = String(data: bytes, encoding: .utf8) ?? "" }
            case (11, 0): pool = reader.varint() ?? pool
            case (7, 2): if let bytes = reader.bytes() { text = String(data: bytes, encoding: .utf8) ?? "" }
            case (9, 0): weight = reader.varint() ?? weight
            case (13, 0): attr = reader.varint() ?? attr
            default: reader.skip(wire: wire)
            }
        }
        guard !text.isEmpty else { return nil }
        return DanmakuMessage(
            id: id,
            time: Double(progress) / 1000,
            text: text,
            color: UInt32(truncatingIfNeeded: color),
            mode: Int(mode),
            pool: Int(pool),
            weight: Int(weight),
            attr: Int(attr),
            fontSize: Int(truncatingIfNeeded: fontSize),
            midHash: midHash
        )
    }
}

private struct WireReader {
    // Data.SubSequence keeps the indices of its parent. Copying into an array
    // gives every nested protobuf message a safe, zero-based buffer.
    let bytesBuffer: [UInt8]
    var index = 0

    init(_ data: Data) { bytesBuffer = Array(data) }

    mutating func varint() -> UInt64? {
        var result: UInt64 = 0, shift: UInt64 = 0
        while index < bytesBuffer.count && shift < 64 {
            let byte = bytesBuffer[index]
            index += 1
            if shift == 63 && byte & 0x7E != 0 { return nil }
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    mutating func bytes() -> Data? {
        guard let length = varint(), length <= UInt64(bytesBuffer.count - index) else { return nil }
        let end = index + Int(length)
        defer { index = end }
        return Data(bytesBuffer[index..<end])
    }

    mutating func skip(wire: UInt64) {
        switch wire {
        case 0:
            _ = varint()
        case 1:
            index = min(bytesBuffer.count, index + 8)
        case 2:
            guard let length = varint(), length <= UInt64(bytesBuffer.count - index) else {
                index = bytesBuffer.count
                return
            }
            index += Int(length)
        case 5:
            index = min(bytesBuffer.count, index + 4)
        default:
            index = bytesBuffer.count
        }
    }
}
