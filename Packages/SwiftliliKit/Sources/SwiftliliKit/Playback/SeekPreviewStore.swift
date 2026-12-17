import Combine
import Foundation
import ImageIO

/// 进度条缩略图：第一次悬浮时才请求，拼图按需下载，只缓存当前这一个视频的。
@MainActor
public final class SeekPreviewStore: ObservableObject {
    public static let shared = SeekPreviewStore()

    @Published private var sheets: [Int: CGImage] = [:]
    @Published private var shot: VideoShot?
    private var key = ""
    private var loading: Set<Int> = []

    /// 换视频 / 换分 P 时清掉旧的并重新请求；同一个视频重复调用什么也不做。
    public func prepare(bvid: String?, cid: Int64?) {
        guard let bvid, let cid, "\(bvid)-\(cid)" != key else { return }
        let requested = "\(bvid)-\(cid)"
        key = requested
        shot = nil; sheets = [:]; loading = []
        Task {
            guard let response = try? await APIClient.shared.send(VideoShotEndpoint(bvid: bvid, cid: cid)) else {
                if key == requested { key = "" }   // 网络失败：下次悬浮再试
                return
            }
            if key == requested, response.code == 0 { shot = response.data }
        }
    }

    /// `time` 处的画面；还没下载好或这个视频没有缩略图时返回 nil。
    public func image(at time: Double) -> CGImage? {
        guard let shot, let frame = shot.frame(at: time) else { return nil }
        let perSheet = shot.columns * shot.rows
        let number = frame / perSheet
        guard let sheet = sheets[number] else {
            load(number, of: shot)
            return nil
        }
        let width = CGFloat(sheet.width) / CGFloat(shot.columns)
        let height = width * CGFloat(shot.cellHeight) / CGFloat(max(shot.cellWidth, 1))
        let cell = frame % perSheet
        return sheet.cropping(to: CGRect(x: CGFloat(cell % shot.columns) * width, y: CGFloat(cell / shot.columns) * height,
                                         width: width, height: height))
    }

    private func load(_ number: Int, of shot: VideoShot) {
        guard shot.images.indices.contains(number), !loading.contains(number) else { return }
        loading.insert(number)
        let requested = key
        let raw = shot.images[number]
        guard let url = URL(string: raw.hasPrefix("//") ? "https:\(raw)" : raw.replacingOccurrences(of: "http://", with: "https://")) else { return }
        // 在视图刷新过程中被调用：下载和发布都放到下一个任务里。
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                if key == requested { loading.remove(number) }
                return
            }
            if key == requested { sheets[number] = image }
        }
    }
}
