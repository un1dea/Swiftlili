import SwiftUI

struct SwiftliliCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject private var playbackSession = MPVPlaybackController.shared

    var body: some Commands {
        CommandMenu("导航") {
            Button("首页") { appState.selection = .home }
                .keyboardShortcut("1", modifiers: .command)
            Button("热门") { appState.selection = .popular }
                .keyboardShortcut("2", modifiers: .command)
            Button("直播") { appState.selection = .live }
                .keyboardShortcut("3", modifiers: .command)
            Divider()
            Button("聚焦搜索") { appState.focusSearch() }
                .keyboardShortcut("k", modifiers: .command)
            Button(appState.isSidebarCollapsed ? "展开侧栏" : "折叠侧栏") {
                appState.toggleSidebar()
            }
                .keyboardShortcut("s", modifiers: [.command, .option])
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
            Button("静音") { playbackSession.toggleMute() }
                .keyboardShortcut("m", modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("全屏") { playbackSession.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
        }
    }
}
