import SwiftUI

/// SwiftUI 只负责菜单栏命令。主窗口与设置窗口都由 `MainWindowController` 持有：
/// 主窗口要用 `NSSplitViewController` + `NSToolbar`（`NavigationSplitView` 在侧栏动画时
/// 会让工具栏闪出「»」），设置窗口则避开 `Settings` 场景从 AppKit 里打不开的问题。
@main
struct SwiftliliApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var appState = AppState.shared

    var body: some Scene {
        // App 至少要有一个场景；这里只是占位，真正的设置窗口见 `showSettings()`。
        Settings { EmptyView() }
            .commands { SwiftliliCommands(appState: appState) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            MainWindowController.shared = MainWindowController(appState: .shared, settings: .shared)
            MainWindowController.shared.show()
            Task { await AppState.shared.restoreSession() }
            DebugSnapshot.installIfRequested()   // TEMP-DEBUG
            #if DEBUG
            DebugCommands.install()
            #endif
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { MainWindowController.shared?.show() }
        return false
    }
}

// TEMP-DEBUG: 验证完删除
@MainActor
enum DebugSnapshot {
    static func installIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["SWIFTLILI_SNAPSHOT"] else { return }
        let dark = ProcessInfo.processInfo.environment["SWIFTLILI_DARK"] != nil
        if dark { NSApp.appearance = NSAppearance(named: .darkAqua) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard let w = MainWindowController.shared?.window, let v = w.contentView?.superview else { return }
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            let sv = MainWindowController.shared.splitViewController
            print("toolbar:", w.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [])
            print("sidebar collapsed:", sv.splitViewItems[0].isCollapsed)
            exit(0)
        }
    }
}
