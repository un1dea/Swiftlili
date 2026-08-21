import Foundation

enum AppEnvironment {
    static let displayName = "Swiftlili"

    static let localDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".swiftlili/.local", isDirectory: true)

    static let sessionDirectory = localDirectory
        .appendingPathComponent("session", isDirectory: true)

    /// Kept only so installations using the previous development path can
    /// migrate their session into the per-user directory once.
    private static let legacyProjectRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let legacySessionDirectory = legacyProjectRoot
        .appendingPathComponent(".local/session", isDirectory: true)
}
