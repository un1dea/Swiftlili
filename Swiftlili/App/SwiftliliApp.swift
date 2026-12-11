import SwiftUI

@main
struct SwiftliliApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .background(ImmersiveWindowConfigurator())
                .environmentObject(appState)
                .environmentObject(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(.biliPink)
                .frame(minWidth: 900, minHeight: 600)
                // 方向键的播放控制走自建 NSEvent 监听，不用 keyboardShortcut —— 后者
                // 看不到按键重复，按住 `→` 会被放大成几十次"前进 5 秒"。原因详见
                // `PlayerKeyMonitor` 的文件说明。
                .installsPlayerKeyMonitor()
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            SwiftliliCommands(appState: appState)
        }
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(.biliPink)
                .frame(width: 560, height: 460)
        }
    }
}

private struct ImmersiveWindowConfigurator: NSViewRepresentable {
    private static let savedFrameKey = "SwiftliliMainWindowFrame"

    @MainActor
    final class WindowAttachmentView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var configuredWindow: NSWindow?

        @objc func windowFrameDidChange(_ notification: Notification) {
            guard let window = notification.object as? NSWindow,
                  window === configuredWindow else { return }
            ImmersiveWindowConfigurator.saveFrame(of: window)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowAttachmentView {
        let view = WindowAttachmentView()
        view.onWindowAttached = { window in
            configure(window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: WindowAttachmentView, context: Context) {
        nsView.onWindowAttached = { window in
            configure(window, coordinator: context.coordinator)
        }
        if let window = nsView.window {
            configure(window, coordinator: context.coordinator)
        }
    }

    private func configure(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        window.titleVisibility = .hidden
        window.styleMask.insert(.titled)
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        // The custom sidebar uses a behind-window visual effect, matching
        // system apps such as Finder. The content pages still draw their own
        // opaque backgrounds, so only the sidebar reveals the windows below.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.toolbar?.isVisible = false
        window.toolbar?.showsBaselineSeparator = false
        if #available(macOS 11.0, *) {
            window.titlebarSeparatorStyle = .none
        }
        Self.revealWindowButtons(in: window)

        guard coordinator.configuredWindow !== window else { return }
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.configuredWindow = window

        // 220 sidebar + 1 divider + 48 page padding + 3×240 cards +
        // 2×20 gaps = 1,029 pt. Keep a little rounding headroom.
        if !Self.restoreFrame(of: window) {
            window.setContentSize(NSSize(width: 1040, height: 720))
            window.center()
        }

        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(
                coordinator,
                selector: #selector(Coordinator.windowFrameDidChange(_:)),
                name: name,
                object: window
            )
        }
    }

    /// Puts the close / minimise / zoom buttons back.
    ///
    /// Puts the close / minimise / zoom buttons back on Monterey.
    ///
    /// The window uses `.fullSizeContentView`, so the SwiftUI content view is a
    /// sibling of the titlebar container inside the theme frame and covers the
    /// whole window. The two only stay out of each other's way because AppKit
    /// keeps the titlebar container ordered above the content. On Monterey,
    /// hiding the unified toolbar re-orders them, and the buttons end up behind
    /// opaque content: not hidden, just covered - which is why unhiding them
    /// changed nothing, and why only a fullscreen round trip brought them back
    /// (the transition rebuilds the theme frame and restores the order).
    ///
    /// So: unhide, then lift the container back to the top. Idempotent, and on
    /// macOS 13+ everything is already in the right state.
    @MainActor
    private static func revealWindowButtons(in window: NSWindow) {
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

        func reveal() {
            for buttonType in buttonTypes {
                guard let button = window.standardWindowButton(buttonType) else { continue }
                button.isHidden = false
                button.alphaValue = 1
                button.superview?.isHidden = false
                button.superview?.superview?.isHidden = false
            }

            if let container = window.standardWindowButton(.closeButton)?.superview?.superview,
               let themeFrame = container.superview,
               themeFrame.subviews.last !== container {
                themeFrame.addSubview(container, positioned: .above, relativeTo: nil)
            }

            logWindowChrome(window, stage: "reveal")
        }

        reveal()
        // SwiftUI can install or replace the toolbar after this pass, which
        // re-orders the theme frame again. Re-assert once this run loop turn
        // has settled, and once more after the window has finished opening.
        DispatchQueue.main.async { reveal() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { reveal() }
    }

    /// Dumps the window chrome so a machine that still has no traffic lights can
    /// say *why*. Run with `SWIFTLILI_WINDOW_DEBUG=1`.
    @MainActor
    private static func logWindowChrome(_ window: NSWindow, stage: String) {
        guard ProcessInfo.processInfo.environment["SWIFTLILI_WINDOW_DEBUG"] != nil else { return }

        let toolbarState: String
        if let toolbar = window.toolbar {
            toolbarState = toolbar.isVisible ? "visible" : "hidden"
        } else {
            toolbarState = "nil"
        }
        print("""
        [Swiftlili][window] \(stage) styleMask=\(window.styleMask.rawValue) \
        toolbar=\(toolbarState) opaque=\(window.isOpaque) \
        titlebarTransparent=\(window.titlebarAppearsTransparent)
        """)

        guard let closeButton = window.standardWindowButton(.closeButton) else {
            print("[Swiftlili][window]   closeButton = nil (the buttons do not exist)")
            return
        }

        var view: NSView? = closeButton
        var depth = 0
        while let current = view {
            let inWindow = current.convert(current.bounds, to: nil)
            print(String(
                format: "[Swiftlili][window]   %@%@ hidden=%@ alpha=%.2f inWindow=(%.0f, %.0f) %.0f×%.0f",
                String(repeating: "  ", count: depth),
                String(describing: type(of: current)),
                current.isHidden ? "YES" : "no",
                current.alphaValue,
                inWindow.minX, inWindow.minY, inWindow.width, inWindow.height
            ))
            view = current.superview
            depth += 1
        }

        if let container = closeButton.superview?.superview,
           let themeFrame = container.superview {
            let order = themeFrame.subviews.map { String(describing: type(of: $0)) }
            let index = themeFrame.subviews.firstIndex(of: container).map(String.init) ?? "?"
            print("[Swiftlili][window]   themeFrame order = \(order)")
            print("[Swiftlili][window]   titlebar container at index \(index) of \(themeFrame.subviews.count) (last = topmost)")
        }
    }

    @MainActor
    private static func saveFrame(of window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: savedFrameKey)
    }

    @MainActor
    private static func restoreFrame(of window: NSWindow) -> Bool {
        guard let value = UserDefaults.standard.string(forKey: savedFrameKey) else { return false }
        let savedFrame = NSRectFromString(value)
        guard savedFrame.width > 0, savedFrame.height > 0 else { return false }

        let screen = bestScreen(for: savedFrame) ?? NSScreen.main
        guard let screen else { return false }
        window.setFrame(constrained(savedFrame, to: screen.visibleFrame), display: false)
        return true
    }

    private static func bestScreen(for frame: NSRect) -> NSScreen? {
        NSScreen.screens.max { lhs, rhs in
            intersectionArea(frame, lhs.visibleFrame) < intersectionArea(frame, rhs.visibleFrame)
        }
    }

    private static func intersectionArea(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private static func constrained(_ frame: NSRect, to visibleFrame: NSRect) -> NSRect {
        var result = frame
        result.size.width = min(max(result.width, 900), visibleFrame.width)
        result.size.height = min(max(result.height, 600), visibleFrame.height)
        result.origin.x = min(max(result.minX, visibleFrame.minX), visibleFrame.maxX - result.width)
        result.origin.y = min(max(result.minY, visibleFrame.minY), visibleFrame.maxY - result.height)
        return result
    }
}
