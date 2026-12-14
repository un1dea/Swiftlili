import AppKit
import Foundation
import SwiftliliKit

/// 全屏"黑匣子"：把进入 / 退出视频全屏过程中的每一步**同步**写到磁盘。
///
/// 为什么需要：有的视频一进全屏整台电脑就卡死、只能长按电源键重启，进程里的任何内存日志、采样、
/// 崩溃报告都没机会留下。唯一能在重启后看到的，是**卡死之前已经落盘的那几行**。
/// 每条记录都 `write` + `fsync`，所以文件里的最后一行就是卡死前做到的最后一步。
///
/// 文件：`~/Library/Logs/Swiftlili/flight.log`（每次全屏会话开始时追加一段，超过 512KB 会截断重来）。
/// 只在"全屏会话"里记录：从触发全屏开始，到退出全屏后 20 秒结束。平时零开销（一个布尔判断）。
///
/// 另有一个**心跳线程**：每 0.4 秒记录"主线程多久没响应了"。若主线程卡住，会看到 lag 越来越大；
/// 若整台机器卡死（心跳线程也停了），最后一行的时间戳就是卡死的时刻。
enum FlightRecorder {
    nonisolated(unsafe) private static var fd: Int32 = -1
    nonisolated(unsafe) private static var recording = false
    nonisolated(unsafe) private static var pendingSince: CFAbsoluteTime = 0
    nonisolated(unsafe) private static var didSample = false
    nonisolated(unsafe) private static var heartbeat: Thread?
    nonisolated(unsafe) private static var stopAt: CFAbsoluteTime = 0
    nonisolated(unsafe) private static var observers: [NSObjectProtocol] = []
    private static let lock = NSLock()

    static var isRecording: Bool { recording }

    /// 开始一个全屏会话。`context` 写在段首（视频、画质、窗口、屏幕等）。
    static func begin(_ context: @autoclosure () -> String) {
        lock.lock()
        let url = fileURL()
        if fd < 0 {
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 524_288 {
                try? FileManager.default.removeItem(at: url)
            }
            fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        }
        recording = fd >= 0
        didSample = false
        stopAt = .greatestFiniteMagnitude
        lock.unlock()
        guard recording else { return }
        write("\n===== 全屏会话开始 \(Date()) =====")
        write(context())
        startHeartbeat()
        DispatchQueue.main.async { observeWindows() }
    }

    /// 退出全屏后再多记 20 秒（退出过程同样可能出问题），然后停止。
    static func scheduleEnd() {
        stopAt = CFAbsoluteTimeGetCurrent() + 20
    }

    static func log(_ message: @autoclosure () -> String) {
        guard recording else { return }
        write(message())
    }

    // MARK: 内部

    private static func write(_ text: String) {
        let line = String(format: "%.3f %@\n", CFAbsoluteTimeGetCurrent().truncatingRemainder(dividingBy: 100_000), text)
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return }
        line.withCString { _ = Darwin.write(fd, $0, strlen($0)) }
        fsync(fd)
    }

    private static func captureHangSample() {
        let path = fileURL().deletingLastPathComponent().appendingPathComponent("hang-sample.txt").path
        write("主线程卡住，正在抓取采样 → \(path)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "2", "-file", path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            // 立刻刷盘：随后用户可能强制重启。
            let q = Process(); q.executableURL = URL(fileURLWithPath: "/bin/sync"); try? q.run(); q.waitUntilExit()
            write("采样完成并已刷盘")
        } catch { write("采样启动失败: \(error)") }
    }

    private static func fileURL() -> URL {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Swiftlili", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("flight.log")
    }

    private static func startHeartbeat() {
        guard heartbeat == nil else { return }
        let t = Thread {
            while true {
                Thread.sleep(forTimeInterval: 0.4)
                guard recording else { continue }
                // 上一次投给主线程的"打卡"还没被处理 = 主线程在忙 / 卡住，延迟 = 从投递到现在多久。
                let now = CFAbsoluteTimeGetCurrent()
                let pending = pendingSince
                write(pending > 0 ? String(format: "♥ 主线程未响应 %.2fs", now - pending) : "♥ ok")
                // 主线程停住超过 1.5 秒：自动对本进程抓一次采样（含主线程的完整调用栈），写到日志目录。
                // 整机冻结后这是唯一能留下"主线程到底卡在哪一行"的证据。每个全屏会话只抓一次。
                if pending > 0, now - pending > 1.5, !didSample {
                    didSample = true
                    captureHangSample()
                }
                if pending == 0 {
                    pendingSince = now
                    DispatchQueue.main.async { pendingSince = 0 }
                }
                if CFAbsoluteTimeGetCurrent() > stopAt {
                    write("===== 会话结束 =====")
                    recording = false
                }
            }
        }
        t.name = "FlightRecorder.heartbeat"
        t.qualityOfService = .utility
        t.start()
        heartbeat = t
    }

    /// 记录所有窗口的全屏相关通知。
    private static func observeWindows() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
            NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
            NSWindow.didChangeOcclusionStateNotification, NSApplication.didChangeScreenParametersNotification
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard recording else { return }
                if let w = note.object as? NSWindow {
                    log("通知 \(name.rawValue.replacingOccurrences(of: "NSWindow", with: "")) 窗口=\"\(w.title.prefix(20))\" frame=\(Int(w.frame.width))x\(Int(w.frame.height)) scale=\(w.backingScaleFactor) fullscreen=\(w.styleMask.contains(.fullScreen))")
                } else { log("通知 \(name.rawValue)") }
            })
        }
    }
}
