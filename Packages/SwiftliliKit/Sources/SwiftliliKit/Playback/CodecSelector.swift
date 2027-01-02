import Foundation
import AVFoundation
import VideoToolbox
import SwiftliliKit
#if os(macOS)
import AppKit
#endif

public enum CodecSelector {
    /// 设置里的「最佳画质」：不指定档位，取账号和视频给得出的最高一档。
    public static let bestQuality = 0

    /// 播放时选了某个清晰度，设置里的默认清晰度要跟着改成哪一档：4K 及以下就是这一档，
    /// 更高的（HDR、杜比视界、8K）不是每个视频都有，一律记成「最佳画质」。设置里没有的档位归到最近的一项。
    public static func defaultQuality(afterPicking qn: Int) -> Int {
        switch qn {
        case 121...: return bestQuality
        case 112: return 116
        case 100: return 80
        case 6: return 16
        default: return qn
        }
    }

    @MainActor
    public static func video(from streams: [DASHStream], quality: Int) -> DASHStream? {
        // 本机呈现不了的动态范围一律不选（清晰度菜单里也不列）。
        let presentable = streams.filter { canPresent(quality: $0.id) }
        let streams = presentable.isEmpty ? streams : presentable
        // 取最高档时跳过只有 AV1 的档位：不少设备解不了，会直接播放失败。
        let decodable = streams.filter { codecRank($0) < 2 }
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
    /// HDR（125）/ HDR Vivid（129）只要能以 HDR 显示。清晰度菜单用它过滤档位。
    @MainActor
    public static func canPresent(quality: Int) -> Bool {
        switch quality {
        case 126: return showsHDR && VTIsHardwareDecodeSupported(kCMVideoCodecType_DolbyVisionHEVC)
        case 125, 129: return showsHDR
        default: return true
        }
    }

    /// 能否以 HDR 显示。Mac mini 接外接 HDR 屏有「系统开关为否、HDR 档位整个消失」的反馈，所以 macOS 上再认一下屏幕
    /// 自己报的能力：外接屏的颜色描述文件不是广色域时，系统开关就为否，哪怕屏幕有 HDR 亮度。
    /// 这种情况下 `LocalHLSBridge` 不声明 HDR（声明了系统会拒绝整条流），PQ 流改成音视频合成一条来播。
    @MainActor
    private static var showsHDR: Bool {
        if AVPlayer.eligibleForHDRPlayback { return true }
        #if os(macOS)
        return NSScreen.screens.contains { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
        #else
        return false
        #endif
    }

    public static func audio(from streams: [DASHStream]) -> DASHStream? {
        streams.max(by: { $0.bandwidth < $1.bandwidth })
    }

    /// 本机是否有 HEVC **硬解**。有就优先 HEVC（同画质码率更低、更省流量和电）；没有就沿用 AVC，软解 HEVC 会掉帧发热。
    /// 只在进程里查一次。
    public static let prefersHEVC: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    /// 越小越优先：硬解 HEVC 的设备是 HEVC → AVC，其余是 AVC → HEVC；AV1 永远最后。
    private static func codecRank(_ stream: DASHStream) -> Int {
        let isAVC = stream.codecid == 7 || stream.codecs.lowercased().hasPrefix("avc")
        let isHEVC = stream.codecid == 12 || stream.codecs.lowercased().hasPrefix("hev")
        if isAVC { return prefersHEVC ? 1 : 0 }
        if isHEVC { return prefersHEVC ? 0 : 1 }
        return 2
    }
}
