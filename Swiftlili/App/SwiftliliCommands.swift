import SwiftUI

struct SwiftliliCommands: Commands {
    @ObservedObject var appState: AppState
    @ObservedObject private var playbackSession = VLCPlaybackController.shared

    var body: some Commands {
        CommandMenu("导航") {
            Button("首页") { appState.selection = .home }
                .keyboardShortcut("1", modifiers: .command)
            Button("热门") { appState.selection = .popular }
                .keyboardShortcut("2", modifiers: .command)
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
            Button("后退 5 秒") { playbackSession.seek(by: -5) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("前进 5 秒") { playbackSession.seek(by: 5) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("后退 10 秒") { playbackSession.seek(by: -10) }
                .keyboardShortcut(.leftArrow, modifiers: [.shift])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("前进 10 秒") { playbackSession.seek(by: 10) }
                .keyboardShortcut(.rightArrow, modifiers: [.shift])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Divider()
            Button("增加音量") { playbackSession.changeVolume(by: 5) }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(playbackSession.bvid == nil || appState.isTextInputFocused)
            Button("降低音量") { playbackSession.changeVolume(by: -5) }
                .keyboardShortcut(.downArrow, modifiers: [])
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
