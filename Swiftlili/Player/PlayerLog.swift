import Foundation

/// 把播放器的调试日志落到文件。
///
/// 统一日志管道对本 App 的输出实测会丢，落盘是最可靠的通道。
///
/// 默认关闭；设 `SWIFTLILI_PLAYER_LOG=1` 或 `defaults write life.vae.Swiftlili PlayerLog -bool YES` 打开。
enum PlayerLog {
    static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["SWIFTLILI_PLAYER_LOG"] != nil { return true }
        #if DEBUG
        return true   // Debug 构建默认开：日志在 /tmp/swiftlili-player.log
        #else
        return UserDefaults.standard.bool(forKey: "PlayerLog")
        #endif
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
            let path = "/tmp/swiftlili-player.log"
            FileManager.default.createFile(atPath: path, contents: nil)
            handle = FileHandle(forWritingAtPath: path)
        }
        guard let handle else { return }
        _ = try? handle.seekToEnd()
        if let data = (line + "\n").data(using: .utf8) { try? handle.write(contentsOf: data) }
    }
}
