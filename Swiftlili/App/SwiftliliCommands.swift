import SwiftUI

struct SwiftliliCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject private var playbackSession = PlaybackController.shared

    var body: some Commands {
        // 侧栏开关放进系统的“显示”菜单，位置与快捷键同照片 / 备忘录一致。
        CommandGroup(replacing: .sidebar) {
            Button("切换侧栏") { MainWindowController.shared?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandGroup(after: .sidebar) {
            Button(appState.isInspectorOpen ? "隐藏右侧栏" : "显示右侧栏") { MainWindowController.shared?.toggleInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(appState.selection != .video && appState.selection != .liveRoom)
        }
        // 显式提供「退出」：macOS 12 上只有 `Settings` 场景时，系统不一定替我们生成带 ⌘Q 的退出项。
        CommandGroup(replacing: .appTermination) {
            Button("退出 Swiftlili") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { MainWindowController.shared?.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("导航") {
            Button("首页") { go(.home) }.keyboardShortcut("1", modifiers: .command)
            Button("榜单") { go(.popular) }.keyboardShortcut("2", modifiers: .command)
            Button("直播") { go(.live) }.keyboardShortcut("3", modifiers: .command)
            Button("关注") { go(.following) }.keyboardShortcut("4", modifiers: .command)
            Divider()
            Button("个人中心") { go(.profile) }.keyboardShortcut("9", modifiers: .command)
            Button("稍后再看") { go(.watchLater) }.keyboardShortcut("5", modifiers: .command)
            Button("收藏") { go(.favorites) }.keyboardShortcut("6", modifiers: .command)
            Button("历史记录") { go(.history) }.keyboardShortcut("7", modifiers: .command)
            Divider()
            Button("后退") { appState.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(appState.navigationHistory.isEmpty)
            Button("发动态…") { MainWindowController.shared?.showDynamicComposer() }.keyboardShortcut("n", modifiers: .command)
            Button("刷新") { appState.requestRefresh() }.keyboardShortcut("r", modifiers: .command)
            Button("搜索") { appState.focusSearch() }.keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("回到顶部") { BackToTopButton.scrollMainListToTop(in: MainWindowController.shared?.window) }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(appState.isTextInputFocused)
        }
        CommandMenu("播放") {
            Button("播放 / 暂停") { playbackSession.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Divider()
            // 方向键不在这里绑快捷键，改由 `PlayerKeyMonitor` 用 NSEvent 监听处理。
            //
            // 原因：`keyboardShortcut` **看不到按键重复**。按住 `→` 时 macOS 的按键
            // 重复（系统默认约 0.37 秒后开始、每秒约 30 次）会被当成 30 次独立的
            // "前进 5 秒"，用户看到的就是"一直快进、跳跃"。菜单项本身保留，只是
            // 不再占着方向键；快捷键提示由 `PlayerKeyMonitor.installMenuShortcutDisplay()`
            // 在菜单打开时临时补上。
            Button("后退 5 秒") { playbackSession.seek(by: -5) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("前进 5 秒") { playbackSession.seek(by: 5) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("后退 10 秒") { playbackSession.seek(by: -10) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("前进 10 秒") { playbackSession.seek(by: 10) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Divider()
            // 音量方向键同样交给监听处理（重复=连续增减是期望行为，但也要能
            // 分辨"按住"与"重复"，所以口径统一）。
            Button("增加音量") { playbackSession.changeVolume(by: 5) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("降低音量") { playbackSession.changeVolume(by: -5) }
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Divider()
            Button(playbackSession.danmakuEnabled ? "关闭弹幕" : "开启弹幕") { playbackSession.danmakuEnabled.toggle() }
                .keyboardShortcut("d", modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("减速") { playbackSession.stepRate(by: -1) }
                .keyboardShortcut("[", modifiers: [])
                .disabled(playbackSession.bvid == nil || playbackSession.isLive || appState.isTextInputFocused)
            Button("加速") { playbackSession.stepRate(by: 1) }
                .keyboardShortcut("]", modifiers: [])
                .disabled(playbackSession.bvid == nil || playbackSession.isLive || appState.isTextInputFocused)
            Divider()
            Button("静音") { playbackSession.toggleMute() }
                .keyboardShortcut("m", modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("全屏") { playbackSession.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
        }
    }

    private func go(_ destination: AppDestination) {
        if destination == .following { appState.selectedUserMID = nil }
        appState.selection = destination
        MainWindowController.shared?.show()
    }
}
