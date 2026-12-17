import Foundation
import AVFoundation
import VideoToolbox
import SwiftliliKit

public enum CodecSelector {
    /// 设置里的「最佳画质」：不指定档位，取账号和视频给得出的最高一档。
    public static let bestQuality = 0

    public static func video(from streams: [DASHStream], quality: Int) -> DASHStream? {
        // 取最高档时跳过只有 AV1 的档位：不少设备解不了，会直接播放失败。
        // 自动取最高档时也跳过设备放不好的动态范围（手动选择不受限制）。
        let decodable = streams.filter { codecRank($0) < 2 && canPresent(quality: $0.id) }
        let availableQuality = quality == bestQuality
            ? (decodable.isEmpty ? streams : decodable).map(\.id).max()
            : streams.map(\.id).filter { $0 <= quality }.max()
        guard let availableQuality else { return nil }
        let candidates = streams.filter { $0.id == availableQuality }
        return candidates.sorted {
            let left = codecRank($0), right = codecRank($1)
            return left == right ? $0.bandwidth > $1.bandwidth : left < right
        }.first
    }

    /// 档位的动态范围本机能不能正常呈现：杜比视界（126）要能硬解且能以 HDR 显示；
    /// HDR（125）/ HDR Vivid（129）只要能以 HDR 显示。
    private static func canPresent(quality: Int) -> Bool {
        switch quality {
        case 126: return AVPlayer.eligibleForHDRPlayback && VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC)
        case 125, 129: return AVPlayer.eligibleForHDRPlayback
        default: return true
        }
    }

    public static func audio(from streams: [DASHStream]) -> DASHStream? {
        streams.max(by: { $0.bandwidth < $1.bandwidth })
    }

    private static func codecRank(_ stream: DASHStream) -> Int {
        if stream.codecid == 7 || stream.codecs.lowercased().hasPrefix("avc") { return 0 }
        if stream.codecid == 12 || stream.codecs.lowercased().hasPrefix("hev") { return 1 }
        return 2
    }
}
