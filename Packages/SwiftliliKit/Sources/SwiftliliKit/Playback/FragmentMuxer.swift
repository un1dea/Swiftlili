import Foundation

/// 把 DASH 的视频、音频两条 fMP4 合成一条，给不能用 master 的流用（见 `LocalHLSBridge.prepare`）。
/// 画面分片原样使用、不重新编码；音频按帧切到和画面分片一样的起止时间：B 站两边的分片边界能差几秒，
/// 直接拼在一起的话，拖进度后会有一段没有声音。
struct FragmentMuxer: Sendable {
    struct Part: Sendable {
        /// 起止时间（秒）。第一段和最后一段向外放开，开头、结尾多出来的声音才不会丢。
        let start: Double, end: Double
        let duration: Double
        /// 盖住这段时间的音频分片序号。
        let audio: Range<Int>
    }

    /// 合并后的初始化段：画面的 `ftyp`，加上同时带两条轨道的 `moov`。
    let initData: Data
    /// 和画面分片一一对应。
    let parts: [Part]
    private let audioTrack: UInt32
    private let audioTimescale: Double
    private let defaultDuration: Int
    private let defaultSize: Int

    /// 结构不符合预期时返回 nil。
    init?(video: LocalHLSBridge.StreamIndex, audio: LocalHLSBridge.StreamIndex) {
        let v = [UInt8](video.initData), a = [UInt8](audio.initData)
        guard let ftyp = Box.find(["ftyp"], in: v), let header = Box.find(["moov", "mvhd"], in: v),
              let vTrak = Box.find(["moov", "trak"], in: v), let aTrak = Box.find(["moov", "trak"], in: a),
              let vTrex = Box.find(["moov", "mvex", "trex"], in: v), let aTrex = Box.find(["moov", "mvex", "trex"], in: a),
              let aHeader = Box.find(["moov", "mvhd"], in: a), let mdhd = Box.find(["moov", "trak", "mdia", "mdhd"], in: a),
              vTrex.count >= 32, aTrex.count >= 32,
              let movieScale = Self.timescale(v, header), let audioMovieScale = Self.timescale(a, aHeader),
              let timescale = Self.timescale(a, mdhd), timescale > 0 else { return nil }

        // 轨道编号在 `trex` 里；两边撞了就给音频换一个。
        let vID = Box.u32(v, vTrex.lowerBound + 12), aID = Box.u32(a, aTrex.lowerBound + 12)
        let track = aID == vID ? vID + 1 : aID
        var trak: [UInt8] = []
        for box in Box.list(a, Box.body(aTrak)) {
            // 编辑列表的时长用 `mvhd` 的时间刻度，两边刻度不同就不能照搬。
            if box.type == "edts", movieScale != audioMovieScale { continue }
            var bytes = Array(a[box.range])
            if box.type == "tkhd", bytes.count >= 32 { Box.write(track, to: &bytes, at: bytes[8] == 1 ? 28 : 20) }
            trak += bytes
        }
        var trex = Array(a[aTrex])
        Box.write(track, to: &trex, at: 12)
        var movie = Array(v[header])
        Box.write(max(vID, track) + 1, to: &movie, at: movie.count - 4)

        initData = Data(v[ftyp] + Box.make("moov", movie + v[vTrak] + Box.make("trak", trak) + Box.make("mvex", v[vTrex] + trex)))
        audioTrack = track
        audioTimescale = Double(timescale)
        defaultDuration = Int(Box.u32(a, aTrex.lowerBound + 20))
        defaultSize = Int(Box.u32(a, aTrex.lowerBound + 24))

        var audioStarts: [Double] = [], clock = audio.start
        for segment in audio.segments { audioStarts.append(clock); clock += segment.duration }
        clock = video.start
        var list: [Part] = []
        for (i, segment) in video.segments.enumerated() {
            let start = i == 0 ? 0 : clock
            clock += segment.duration
            let end = i == video.segments.count - 1 ? Double.infinity : clock
            // 分片表的时间有舍入误差，两头各多看一点；真正取哪些帧由 `audioFragment` 决定。
            let first = max((audioStarts.firstIndex { $0 > start - 0.1 } ?? audioStarts.count) - 1, 0)
            let last = audioStarts.firstIndex { $0 >= end + 0.1 } ?? audioStarts.count
            list.append(Part(start: start, end: end, duration: segment.duration, audio: first..<max(first, last)))
        }
        parts = list
    }

    /// 合成一段：先是这段时间的声音，后面接原样的画面分片。`audio` 是 `parts[index].audio` 对应的各个音频分片。
    func segment(_ index: Int, video: Data, audio: [Data]) -> Data? {
        guard let sound = audioFragment(audio, sequence: index + 1, from: parts[index].start, to: parts[index].end) else { return nil }
        return sound + video
    }

    /// 从几个音频分片里取出开始时间落在 [start, end) 的帧，重新打成一个分片。没有帧时是空的；格式看不懂返回 nil。
    private func audioFragment(_ segments: [Data], sequence: Int, from start: Double, to end: Double) -> Data? {
        var firstTime: UInt64?
        var table: [UInt8] = [], count: UInt32 = 0
        var samples = Data()
        for segment in segments {
            let b = [UInt8](segment)
            for moof in Box.list(b, 0..<b.count) where moof.type == "moof" {
                let boxes = Box.list(b, Box.body(moof.range)).filter { $0.type == "traf" }
                guard boxes.count == 1, let traf = boxes.first else { return nil }
                let inner = Box.list(b, Box.body(traf.range))
                guard let tfhd = inner.first(where: { $0.type == "tfhd" })?.range,
                      let tfdt = inner.first(where: { $0.type == "tfdt" })?.range, tfdt.count >= 16, tfhd.count >= 16 else { return nil }
                var time = b[tfdt.lowerBound + 8] == 1 && tfdt.count >= 20
                    ? UInt64(Box.u32(b, tfdt.lowerBound + 12)) << 32 | UInt64(Box.u32(b, tfdt.lowerBound + 16))
                    : UInt64(Box.u32(b, tfdt.lowerBound + 12))

                let flags = Box.u32(b, tfhd.lowerBound + 8) & 0xFF_FFFF
                guard flags & 0x1 == 0 else { return nil }      // 数据位置按整个文件算的，B 站没有这种
                var p = tfhd.lowerBound + 16
                func next(_ bit: UInt32, or fallback: Int) -> Int {
                    guard flags & bit != 0, p + 4 <= tfhd.upperBound else { return fallback }
                    defer { p += 4 }
                    return Int(Box.u32(b, p))
                }
                _ = next(0x2, or: 0)
                let baseDuration = next(0x8, or: defaultDuration), baseSize = next(0x10, or: defaultSize)

                var data = moof.range.upperBound + 8            // 没写偏移时，数据紧跟在 `mdat` 的头后面
                for trun in inner where trun.type == "trun" {
                    let r = trun.range
                    guard r.count >= 16 else { return nil }
                    let flags = Box.u32(b, r.lowerBound + 8) & 0xFF_FFFF, total = Int(Box.u32(b, r.lowerBound + 12))
                    var q = r.lowerBound + 16
                    if flags & 0x1 != 0 { data = moof.range.lowerBound + Int(Int32(bitPattern: Box.u32(b, q))); q += 4 }
                    if flags & 0x4 != 0 { q += 4 }
                    let stride = [0x100, 0x200, 0x400, 0x800].reduce(0) { $0 + (flags & UInt32($1) != 0 ? 4 : 0) }
                    guard data >= 0, q + total * stride <= r.upperBound else { return nil }
                    for _ in 0..<total {
                        var f = q
                        var duration = baseDuration, size = baseSize
                        if flags & 0x100 != 0 { duration = Int(Box.u32(b, f)); f += 4 }
                        if flags & 0x200 != 0 { size = Int(Box.u32(b, f)) }
                        q += stride
                        guard data + size <= b.count else { return nil }
                        let seconds = Double(time) / audioTimescale
                        if seconds >= start, seconds < end {
                            if firstTime == nil { firstTime = time }
                            table += Box.bytes(UInt32(duration)) + Box.bytes(UInt32(size))
                            count += 1
                            samples.append(contentsOf: b[data..<(data + size)])
                        }
                        time += UInt64(duration)
                        data += size
                    }
                }
            }
        }
        guard let firstTime else { return Data() }
        // tfhd：default-base-is-moof + 每帧都是同步帧；trun：数据偏移 + 每帧的时长和大小。
        let tfhd = Box.make("tfhd", Box.bytes(0x02_0020) + Box.bytes(audioTrack) + Box.bytes(0x0200_0000))
        let tfdt = Box.make("tfdt", Box.bytes(0x0100_0000) + Box.bytes(UInt32(firstTime >> 32)) + Box.bytes(UInt32(truncatingIfNeeded: firstTime)))
        func moof(dataOffset: UInt32) -> [UInt8] {
            let trun = Box.make("trun", Box.bytes(0x301) + Box.bytes(count) + Box.bytes(dataOffset) + table)
            return Box.make("moof", Box.make("mfhd", Box.bytes(0) + Box.bytes(UInt32(sequence))) + Box.make("traf", tfhd + tfdt + trun))
        }
        let head = moof(dataOffset: UInt32(moof(dataOffset: 0).count + 8))
        return Data(head) + Data(Box.bytes(UInt32(samples.count + 8)) + Array("mdat".utf8)) + samples
    }

    /// `mvhd` / `mdhd` 的时间刻度。
    private static func timescale(_ b: [UInt8], _ box: Range<Int>) -> UInt32? {
        guard box.count >= 32 else { return nil }
        return Box.u32(b, box.lowerBound + (b[box.lowerBound + 8] == 1 ? 28 : 20))
    }
}

/// MP4 盒子的读写。范围都包含 8 字节的盒子头。
private enum Box {
    static func list(_ b: [UInt8], _ range: Range<Int>) -> [(type: String, range: Range<Int>)] {
        var out: [(String, Range<Int>)] = [], p = range.lowerBound
        while p + 8 <= range.upperBound {
            var size = Int(u32(b, p))
            if size == 0 { size = range.upperBound - p }        // 0 = 一直到末尾
            guard size >= 8, p + size <= range.upperBound else { break }
            out.append((String(decoding: b[(p + 4)..<(p + 8)], as: UTF8.self), p..<(p + size)))
            p += size
        }
        return out
    }
    static func find(_ path: [String], in b: [UInt8]) -> Range<Int>? {
        var scope = 0..<b.count, found: Range<Int>?
        for type in path {
            guard let box = list(b, scope).first(where: { $0.type == type }) else { return nil }
            found = box.range
            scope = body(box.range)
        }
        return found
    }
    static func body(_ box: Range<Int>) -> Range<Int> { (box.lowerBound + 8)..<box.upperBound }
    static func make(_ type: String, _ body: [UInt8]) -> [UInt8] { bytes(UInt32(body.count + 8)) + Array(type.utf8) + body }
    static func bytes(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) }
    static func write(_ v: UInt32, to b: inout [UInt8], at o: Int) { b.replaceSubrange(o..<(o + 4), with: bytes(v)) }
}
