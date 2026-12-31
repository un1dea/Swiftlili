import SwiftUI
import SwiftliliKit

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
    private var quitMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 兜底：菜单里的 ⌘Q 在某些系统（macOS 12）上没响应时，直接处理这个组合键。
        quitMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "q" {
                NSApp.terminate(nil)
                return nil
            }
            if let action = Self.editingAction(for: event), event.window?.firstResponder?.tryToPerform(action, with: nil) == true { return nil }
            return event
        }
        MainActor.assumeIsolated {
            MainWindowController.shared = MainWindowController(appState: .shared, settings: .shared)
            MainWindowController.shared.show()
            Task { await AppState.shared.restoreSession() }
            Task { await AppUpdater.shared.checkOnce() }
            #if DEBUG
            DebugCommands.install()
            #endif
        }
    }

    /// 同一个原因：编辑菜单的 ⌘A / ⌘C / ⌘V… 在 macOS 12 上也不响应，正在输入时直接发给输入框。
    private static func editingAction(for event: NSEvent) -> Selector? {
        guard let text = event.window?.firstResponder as? NSTextView, text.isEditable || text.isSelectable else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command, .shift] { return key == "z" ? Selector(("redo:")) : nil }
        guard flags == .command else { return nil }
        switch key {
        case "a": return #selector(NSText.selectAll(_:))
        case "c": return #selector(NSText.copy(_:))
        case "x": return #selector(NSText.cut(_:))
        case "v": return #selector(NSText.paste(_:))
        case "z": return Selector(("undo:"))
        default: return nil
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { MainWindowController.shared?.show() }
        return false
    }
}

