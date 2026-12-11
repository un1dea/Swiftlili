#if DEBUG
import AppKit

/// 仅 Debug 构建：自动化测试用的命令通道。
///
/// 为什么有它：测试时不该抢开发者的窗口焦点和鼠标。用 `open -g` 启动（不激活）+ `screencapture -l`
/// 截取后台窗口之后，剩下的"切页面 / 折叠侧栏 / 改窗口大小 / 滚动"都通过分布式通知发给应用，
/// 由应用自己执行，不需要任何 HID 事件，也不要求应用在最前。Release 构建里没有这段代码。
///
/// 用法（任意进程）：
///   DistributedNotificationCenter.default().post(name: "life.vae.Swiftlili.debug", object: nil,
///       userInfo: ["cmd": "goto", "arg": "history"])
@MainActor
enum DebugCommands {
    static let name = Notification.Name("life.vae.Swiftlili.debug")
    private static var token: NSObjectProtocol?

    static func install() {
        token = DistributedNotificationCenter.default().addObserver(
            forName: name, object: nil, queue: .main) { note in
            let cmd = note.userInfo?["cmd"] as? String ?? ""
            let arg = note.userInfo?["arg"] as? String ?? ""
            MainActor.assumeIsolated { run(cmd, arg) }
        }
    }

    private static func run(_ cmd: String, _ arg: String) {
        guard let controller = MainWindowController.shared else { return }
        let window = controller.window
        let state = AppState.shared
        switch cmd {
        case "goto":        // arg: AppDestination.rawValue（home popular dynamic live watchLater favorites history following search）
            if let d = AppDestination(rawValue: arg) { state.selection = d }
        case "sidebar":     // arg: toggle | show | hide
            let item = controller.splitViewController.splitViewItems[0]
            switch arg {
            case "show": item.animator().isCollapsed = false
            case "hide": item.animator().isCollapsed = true
            default: controller.toggleSidebar()
            }
        case "resize":      // arg: "宽x高"（内容尺寸）
            let p = arg.split(separator: "x").compactMap { Double($0) }
            if p.count == 2 { window.setContentSize(NSSize(width: p[0], height: p[1])) }
        case "scroll":      // arg: 距顶部的像素偏移（绝对值）
            if let y = Double(arg), let scroll = mainScrollView(in: window.contentView) {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y - scroll.contentInsets.top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        case "wheel":       // arg: "每次像素,次数"（把真正的滚轮事件交给主滚动视图的 scrollWheel 处理，走 AppKit 的真实滚动路径）
            let p = arg.split(separator: ",").compactMap { Int32($0) }
            if p.count == 2, let scroll = mainScrollView(in: window.contentView) {
                for _ in 0..<Int(p[1]) {
                    if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                        wheel1: p[0], wheel2: 0, wheel3: 0),
                       let event = NSEvent(cgEvent: cg) {
                        scroll.scrollWheel(with: event)
                    }
                }
            }
        case "search":      // arg: 关键词（提交搜索）
            state.searchText = arg
            state.submitSearch()
        case "user":        // arg: mid
            if let mid = Int64(arg) { state.openUser(mid) }
        case "video":       // arg: bvid
            state.openVideo(arg)
        case "tab":         // arg: videos | dynamics（UP 主主页）
            NotificationCenter.default.post(name: Notification.Name("SwiftliliDebugTab"), object: arg)
        case "mute":        // 测试时不出声
            let c = MPVPlaybackController.shared
            if !c.isMuted { c.toggleMute() }
        case "inspector":   // arg: toggle
            controller.toggleInspector()
        case "pane":        // arg: comments | related | episodes
            switch arg {
            case "comments": state.videoSidePaneTab = .comments
            case "related": state.videoSidePaneTab = .related
            case "episodes": state.videoSidePaneTab = .episodes
            default: break
            }
        case "live":        // arg: 房间号
            if let id = Int64(arg) { state.openLiveRoom(id) }
        case "inspectorwidth":   // arg: 像素。模拟用户拖分隔线
            controller.debugSetInspectorWidth(CGFloat(Double(arg) ?? 360))
        case "report":      // 把分栏状态写到 /tmp/swiftlili-layout.txt
            controller.debugReport()
        case "settings":
            controller.showSettings()
        case "refresh":
            state.requestRefresh()
        default: break
        }
    }

    /// 窗口里面积最大的 NSScrollView（内容区的主滚动视图）。
    private static func mainScrollView(in view: NSView?) -> NSScrollView? {
        var best: (NSScrollView, CGFloat)?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, s.documentView != nil {
                let area = s.bounds.width * s.bounds.height
                if best == nil || area > best!.1 { best = (s, area) }
            }
            v.subviews.forEach(walk)
        }
        if let view { walk(view) }
        return best?.0
    }
}
#endif
