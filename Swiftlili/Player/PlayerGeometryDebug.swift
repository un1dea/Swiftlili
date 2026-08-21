import AppKit
import Foundation

/// Opt-in tracing for the floating VLC surface's geometry.
///
/// The video picture is produced by an AppKit `NSView` that floats above the
/// SwiftUI page, so a wrong picture size can originate in two different places.
/// This traces both so they can be told apart in a single run:
///
/// * `layout`  - the rect SwiftUI reserved for the player, and whether the
///               overlay accepted it. This is the rect the page also painted
///               black, so `aspect` here must be 1.7778.
/// * `surface` - the AppKit host's bounds, the `VLCVideoView` inside it, and the
///               `vlcopengllayer` VLC renders into. If the host matches the
///               `layout` rect but the vout layer is smaller, the letterboxing
///               is VLCKit's (`VLCVideoLayoutManager`) rather than the app's.
///
/// Two ways to switch it on, whichever suits how the build is being run:
///
/// * launched from a terminal or from Xcode - set the environment variable
///   `SWIFTLILI_PLAYER_GEOMETRY_DEBUG=1`;
/// * launched by double-clicking the app - run
///   `defaults write life.vae.Swiftlili PlayerGeometryDebug -bool YES` once.
///
/// Lines go to stdout *and* are appended to
/// `~/Library/Logs/Swiftlili/player-geometry.log`, so the trace can be read off
/// a machine that has no Xcode on it. Every call costs one boolean test when
/// the switch is off.
enum PlayerGeometryDebug {
    static let isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["SWIFTLILI_PLAYER_GEOMETRY_DEBUG"] != nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "PlayerGeometryDebug")
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastLines: [String: String] = [:]
    nonisolated(unsafe) private static var logFileURL: URL?
    nonisolated(unsafe) private static var didPrepareLogFile = false

    /// - Parameters:
    ///   - local: the rect the floating surface is actually placed on.
    ///   - placeholderGlobal: the reserved black box, in window coordinates.
    ///   - viewportGlobal: the detail page's `ScrollView`, in window coordinates.
    ///   - rootGlobal: the overlay's own frame, in window coordinates.
    ///
    /// `inScroll` (placeholder top minus viewport top) is the number that
    /// separates the two possible causes of the page sliding down: it must stay
    /// at `Metrics.pagePadding`. If it grows, the *content* moved inside a
    /// stationary ScrollView (a scroll offset or a phantom top inset). If it
    /// stays put while `viewportY` grows, the ScrollView itself moved and the
    /// cause is in the window shell instead.
    static func logLayout(
        local: CGRect,
        placeholderGlobal: CGRect,
        viewportGlobal: CGRect?,
        rootGlobal: CGRect,
        isMini: Bool,
        accepted: Bool
    ) {
        guard isEnabled else { return }
        emit(
            "layout",
            String(
                format: "layout   %@ local=(%.2f, %.2f) %.2f×%.2f aspect=%.4f | placeholderY=%.2f | viewport y=%@ h=%@ | root y=%.2f h=%.2f | inScroll=%@ | accepted=%@",
                isMini ? "mini  " : "detail",
                local.minX, local.minY, local.width, local.height,
                local.height > 0 ? local.width / local.height : 0,
                placeholderGlobal.minY,
                viewportGlobal.map { String(format: "%.2f", $0.minY) } ?? "nil",
                viewportGlobal.map { String(format: "%.2f", $0.height) } ?? "nil",
                rootGlobal.minY, rootGlobal.height,
                viewportGlobal.map {
                    String(format: "%.2f", placeholderGlobal.minY - $0.minY)
                } ?? "nil",
                accepted ? "yes" : "NO"
            )
        )
    }

    /// The detail page's backing `NSScrollView`, read straight from AppKit.
    ///
    /// When `inScroll` in the layout line grows while `viewport` stays put, the
    /// content moved inside a stationary scroll view, and exactly one of these
    /// numbers explains it:
    ///
    /// * `insets.top` grew  - AppKit added a content inset of its own.
    /// * `clip origin.y` went negative - the scroll view is resting above its
    ///   own content origin.
    /// * neither moved - SwiftUI laid the content out low inside the document
    ///   view, and `doc h` says how tall it thought the content was.
    /// - Parameter contentTop: a zero-height probe pinned to the very first view
    ///   inside the scrolling content (the `topAnchor`).
    ///
    /// `contentTop inDoc` is the discriminator that is left once AppKit is ruled
    /// out. It is the probe's own origin inside the document view, and it must
    /// stay at 0:
    ///
    /// * it grows to match the page's downward shift - the whole content block
    ///   was placed low inside the document view, above the `topAnchor`;
    /// * it stays at 0 while the reserved box still moves down - the space is
    ///   being inserted *between* the `topAnchor` and the box, so it comes from
    ///   the VStack / padding rather than from the scroll view.
    static func logScroll(_ scrollView: NSScrollView, contentTop: NSView, label: String) {
        guard isEnabled else { return }
        let clip = scrollView.contentView
        let document = scrollView.documentView
        let inDocument = document.map { contentTop.convert(NSPoint.zero, to: $0) }
        let inClip = contentTop.convert(NSPoint.zero, to: clip)
        emit(
            "scroll-\(label)",
            String(
                format: "scroll   [\(label)] insets.top=%.2f auto=%@ | clip origin.y=%.2f h=%.2f flipped=%@ | doc y=%.2f h=%.2f flipped=%@ | probe inDoc=%@ inClip=%.2f | visible.y=%.2f",
                scrollView.contentInsets.top,
                scrollView.automaticallyAdjustsContentInsets ? "yes" : "no",
                clip.bounds.origin.y, clip.bounds.height,
                clip.isFlipped ? "yes" : "no",
                document?.frame.minY ?? -1, document?.frame.height ?? -1,
                document.map { $0.isFlipped ? "yes" : "no" } ?? "-",
                inDocument.map { String(format: "%.2f", $0.y) } ?? "nil",
                inClip.y,
                scrollView.documentVisibleRect.minY
            )
        )
    }

    static func logSurface(host: NSView, surface: NSView) {
        guard isEnabled else { return }
        let voutLayer = surface.layer?.sublayers?.first { $0.name == "vlcopengllayer" }
        emit(
            "surface",
            String(
                format: "surface  host=%.2f×%.2f  videoView=(%.2f, %.2f) %.2f×%.2f  vout=%@  voutScale=%@  backing=%.1f",
                host.bounds.width, host.bounds.height,
                surface.frame.minX, surface.frame.minY,
                surface.frame.width, surface.frame.height,
                voutLayer.map {
                    String(
                        format: "(%.2f, %.2f) %.2f×%.2f",
                        $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height
                    )
                } ?? "none",
                voutLayer.map { String(format: "%.1f", $0.contentsScale) } ?? "-",
                host.window?.backingScaleFactor ?? 0
            )
        )
    }

    private static func emit(_ key: String, _ line: String) {
        lock.lock()
        defer { lock.unlock() }
        // Only report changes: layout runs on every pass and would otherwise
        // bury the two or three transitions that matter.
        guard lastLines[key] != line else { return }
        lastLines[key] = line

        let stamped = "\(timestamp())  \(line)"
        print("[Swiftlili][player-geometry] \(stamped)")
        appendToLogFile(stamped)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static func timestamp() -> String {
        timeFormatter.string(from: Date())
    }

    private static func appendToLogFile(_ line: String) {
        if !didPrepareLogFile {
            didPrepareLogFile = true
            let directory = FileManager.default
                .urls(for: .libraryDirectory, in: .userDomainMask)
                .first?
                .appendingPathComponent("Logs/Swiftlili", isDirectory: true)
            guard let directory else { return }
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let url = directory.appendingPathComponent("player-geometry.log")
            // Start each run with an empty file so a trace is never read as a
            // mixture of two sessions.
            try? Data().write(to: url)
            logFileURL = url
        }
        guard let logFileURL,
              let data = (line + "\n").data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: logFileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
