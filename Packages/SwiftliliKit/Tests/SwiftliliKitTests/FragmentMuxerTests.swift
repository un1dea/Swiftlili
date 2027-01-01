import Foundation
import Testing
@testable import SwiftliliKit

/// 音视频合成一条时，音频要按帧切到画面分片的边界上：不丢、不重复、时间戳连续。
struct FragmentMuxerTests {
    private func u32(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(v >> $0 & 0xFF) } }
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] { u32(body.count + 8) + Array(type.utf8) + body }

    private func initData(track: Int, timescale: Int) -> Data {
        let mvhd = box("mvhd", u32(0) + u32(0) + u32(0) + u32(1000) + [UInt8](repeating: 0, count: 80) + u32(2))
        let tkhd = box("tkhd", u32(7) + u32(0) + u32(0) + u32(track) + [UInt8](repeating: 0, count: 68))
        let mdhd = box("mdhd", u32(0) + u32(0) + u32(0) + u32(timescale) + u32(0) + u32(0))
        let trex = box("trex", u32(0) + u32(track) + u32(1) + u32(0) + u32(0) + u32(0))
        return Data(box("ftyp", u32(0)) + box("moov", mvhd + box("trak", tkhd + box("mdia", mdhd)) + box("mvex", trex)))
    }

    /// 每帧 1 个时间单位、大小 1–3 字节，内容就是帧号。
    private func audioSegment(_ frames: Range<Int>) -> Data {
        let sizes = frames.map { $0 % 3 + 1 }
        func moof(_ offset: Int) -> [UInt8] {
            let tfhd = box("tfhd", u32(0x02_0008) + u32(1) + u32(1))
            let tfdt = box("tfdt", u32(0) + u32(frames.lowerBound))
            return box("moof", box("traf", tfhd + tfdt + box("trun", u32(0x201) + u32(frames.count) + u32(offset) + sizes.flatMap(u32))))
        }
        return Data(moof(moof(0).count + 8) + box("mdat", zip(frames, sizes).flatMap { [UInt8](repeating: UInt8($0), count: $1) }))
    }

    @Test func splitsAudioAtVideoBoundaries() throws {
        // 画面 3 段：0–3、3–5、5–9 秒；音频每秒 10 帧，3 段：0–4、4–8、8–10 秒。
        let video = LocalHLSBridge.StreamIndex(initData: initData(track: 1, timescale: 1000), initLength: 0,
                                               segments: [(0, 1, 3), (1, 1, 2), (2, 1, 4)])
        let audio = LocalHLSBridge.StreamIndex(initData: initData(track: 1, timescale: 10), initLength: 0,
                                               segments: [(0, 1, 4), (1, 1, 4), (2, 1, 2)])
        let segments = [0..<40, 40..<80, 80..<100].map(audioSegment)
        let muxer = try #require(FragmentMuxer(video: video, audio: audio))
        #expect(muxer.parts.map(\.audio) == [0..<1, 0..<2, 1..<3])

        let expected = [0..<30, 30..<50, 50..<100]
        for (i, frames) in expected.enumerated() {
            let marker = Data("画面".utf8)
            let data = try #require(muxer.segment(i, video: marker, audio: muxer.parts[i].audio.map { segments[$0] }))
            let sound = Data(frames.flatMap { [UInt8](repeating: UInt8($0), count: $0 % 3 + 1) })
            #expect(data.suffix(marker.count) == marker)
            #expect(data.dropLast(marker.count).suffix(sound.count) == sound)
            // 两边轨道编号相同，音频改成 2；起始时间是第一帧的时间。
            #expect(data.range(of: Data(Array("tfhd".utf8) + u32(0x02_0020) + u32(2))) != nil)
            #expect(data.range(of: Data(Array("tfdt".utf8) + u32(0x0100_0000) + u32(0) + u32(frames.lowerBound))) != nil)
        }
    }

    @Test func rejectsUnexpectedStructure() {
        let bad = LocalHLSBridge.StreamIndex(initData: Data("不是 MP4".utf8), initLength: 0, segments: [(0, 1, 1)])
        #expect(FragmentMuxer(video: bad, audio: bad) == nil)
    }
}
