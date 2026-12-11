import AppKit
import SwiftUI

/// 视频全屏：一个**专用的全屏窗口**（IINA / QuickTime / Safari 视频全屏的做法）。
///
/// 进入全屏时新建一个只装播放舞台的窗口，让**这个窗口**进入系统原生全屏（独立的 Space）。
/// 主窗口完全不动：侧栏、右侧栏、页面滚动位置、右侧栏宽度都原样保留，不需要"收起再恢复"。
/// 退出（Esc / F / 退出全屏按钮 / 绿色按钮）就关掉这个窗口，画面由 `MPVPlaybackController` 的
/// "宿主认领"机制接回视频页。播放全程不中断。
@MainActor
final class VideoFullscreenWindow: NSObject, NSWindowDelegate {
    static let shared = VideoFullscreenWindow()

    private var window: FullscreenPlayerWindow?
    private var isExiting = false

    func enter() {
        guard window == nil else { return }
        let controller = MPVPlaybackController.shared
        let host = NSHostingController(rootView: FullscreenPlayerRoot(controller: controller)
            .environmentObject(AppState.shared).environmentObject(SettingsStore.shared))
        if #available(macOS 13.0, *) { host.sizingOptions = [] }
        if #available(macOS 14.0, *) { host.sceneBridgingOptions = [] }

        // 初始大小 = 主窗口，进入原生全屏的过渡动画就从主窗口的位置展开，不突兀。
        let frame = MainWindowController.shared?.window.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        let w = FullscreenPlayerWindow(contentRect: frame,
                                       styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                       backing: .buffered, defer: false)
        w.contentViewController = host
        w.setFrame(frame, display: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.tabbingMode = .disallowed
        w.collectionBehavior = [.fullScreenPrimary]
        w.delegate = self
        w.onExit = { [weak self] in self?.exit() }
        window = w
        isExiting = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 下一个 runloop 再进全屏：窗口先完成首次布局，画面已经挂载上去。
        DispatchQueue.main.async { [weak w] in
            w?.toggleFullScreen(nil)
            // 全屏窗口刚建好时 SwiftUI 会把第一个输入框（弹幕发送框）设成焦点，键盘（空格 / F / 方向键）就进了输入框。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { w?.makeFirstResponder(nil) }
        }
    }

    func exit() {
        guard let window, !isExiting else { return }
        isExiting = true
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)          // 过渡结束后在 windowDidExitFullScreen 里关闭
        } else {
            finish()
        }
    }

    // MARK: NSWindowDelegate

    func windowDidExitFullScreen(_ notification: Notification) { finish() }

    func windowWillClose(_ notification: Notification) {
        // 用户直接关了窗口（⌘W）。
        if window != nil { finish() }
    }

    private func finish() {
        guard let w = window else { return }
        window = nil
        isExiting = false
        w.delegate = nil
        w.orderOut(nil)
        w.close()
        MPVPlaybackController.shared.isVideoFullscreen = false
        MainWindowController.shared?.show()
    }
}

final class FullscreenPlayerWindow: NSWindow {
    var onExit: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    /// Esc 退出全屏。
    override func cancelOperation(_ sender: Any?) { onExit?() }
}

/// 全屏窗口里的内容：就是播放舞台（画面 + 弹幕 + 控制条），黑底铺满。
struct FullscreenPlayerRoot: View {
    @ObservedObject var controller: MPVPlaybackController

    var body: some View {
        MPVPlayerStage(controller: controller, isMini: false)
            .equatable()
            .background(Color.black)
            .ignoresSafeArea()
            // 键盘监听是应用级的、已由主窗口安装；这里不能再装一次 —— 全屏窗口关闭时它的 `uninstall` 会把主窗口的快捷键一起停掉。
    }
}
