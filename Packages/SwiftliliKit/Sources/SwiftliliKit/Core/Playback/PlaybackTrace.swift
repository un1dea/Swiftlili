import Foundation

/// 播放队列、播放结束与"按住加速"的可选诊断日志。
///
/// ## 为什么需要它
///
/// 两件事只能靠"把过程记录下来"才能客观核对，肉眼看不出来：
/// - **连续播放**：要知道"一集真的播完后跳了没有"，只能等一整集播完；
/// - **按住加速**：倍速是改到播放器内部的，松手之后到底还回没还回去，
///   在画面上一时半会儿看不出来（而它正是出过问题的地方：倍速卡在加速档）。
///
/// ## 开关（任一即可）
///
/// - 终端启动：`SWIFTLILI_PLAYBACK_TRACE=1`
/// - 双击启动：`defaults write life.vae.Swiftlili PlaybackTrace -bool YES`
///
/// ## 日志落在哪
///
/// **同时写两处**，因为单写一处都有坑：
/// - `~/Library/Logs/Swiftlili/playback-trace.log`：直接可读，不依赖系统日志；
/// - `NSLog`（系统统一日志）：`log show --last 5m --predicate 'eventMessage CONTAINS "[swiftlili-trace]"'`。
///
/// 只写 NSLog 是不够的：本机实测控制台日志会被系统按需丢弃，要等一会儿才刷出来，
/// 而排查"刚才那一下到底发了什么"需要立刻看到。
///
/// **默认关闭时每个调用点只花一次布尔判断**，没有字符串拼接、没有 IO。
public enum PlaybackTrace {
    public static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["SWIFTLILI_PLAYBACK_TRACE"] != nil { return true }
        return UserDefaults.standard.bool(forKey: "PlaybackTrace")
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var fileURL: URL?
    nonisolated(unsafe) private static var didPrepare = false

    public static func log(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        let text = message()
        NSLog("[swiftlili-trace] %@", text)
        appendToFile(text)
    }

    private static func appendToFile(_ text: String) {
        lock.lock()
        defer { lock.unlock() }

        if !didPrepare {
            didPrepare = true
            let directory = FileManager.default
                .urls(for: .libraryDirectory, in: .userDomainMask)
                .first?
                .appendingPathComponent("Logs/Swiftlili", isDirectory: true)
            if let directory {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent("playback-trace.log")
                // 每 1MB 截断一次：这是排障日志，不需要长期留存，
                // 但也不能无限长（用户可能会一直开着这个开关）。
                if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
                   size > 1_048_576 {
                    try? Data().write(to: url)
                }
                fileURL = url
            }
        }

        guard let fileURL,
              let data = (timestamp() + "  " + text + "\n").data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static func timestamp() -> String { formatter.string(from: Date()) }
}
