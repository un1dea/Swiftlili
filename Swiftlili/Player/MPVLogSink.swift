import Foundation

/// 把 libmpv 自身的事件日志落到文件。
///
/// 为什么不用 `PlaybackTrace` / 统一日志：排查"媒体加载失败"时，
/// mpv 的**详细日志是唯一的直接证据**，而统一日志管道对本 App 的
/// `MPV_EVENT_LOG_MESSAGE` 输出实测会丢（`log show` 里一条都看不到）。
/// 落盘是唯一可靠通道。
///
/// 默认关闭；设 `SWIFTLILI_MPV_LOG=1` 或 `defaults write life.vae.Swiftlili MPVLog -bool YES` 打开。
enum MPVLogSink {
    static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["SWIFTLILI_MPV_LOG"] != nil { return true }
        return UserDefaults.standard.bool(forKey: "MPVLog")
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var didPrepare = false

    static func write(_ line: String) {
        guard isEnabled else { return }
        lock.lock()
        defer { lock.unlock() }
        if !didPrepare {
            didPrepare = true
            let path = "/tmp/swiftlili-mpv.log"
            FileManager.default.createFile(atPath: path, contents: nil)
            handle = FileHandle(forWritingAtPath: path)
        }
        guard let handle else { return }
        _ = try? handle.seekToEnd()
        if let data = (line + "\n").data(using: .utf8) { try? handle.write(contentsOf: data) }
    }
}
