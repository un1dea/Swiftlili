import Foundation

public enum AppEnvironment {
    public static let displayName = "Swiftlili"

    #if os(macOS)
    public static let localDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".swiftlili/.local", isDirectory: true)
    #else
    // iOS / iPadOS 的沙盒里没有 home 目录：放进 Application Support。
    public static let localDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Swiftlili", isDirectory: true)
    #endif

    public static let sessionDirectory = localDirectory
        .appendingPathComponent("session", isDirectory: true)

    /// Kept only so installations using the previous development path can
    /// migrate their session into the per-user directory once.
    /// 文件位于 `<项目根>/Packages/SwiftliliKit/Sources/SwiftliliKit/`，向上五层回到项目根。
    private static let legacyProjectRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    public static let legacySessionDirectory = legacyProjectRoot
        .appendingPathComponent(".local/session", isDirectory: true)
}
