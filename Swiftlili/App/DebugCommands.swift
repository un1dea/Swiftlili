#if DEBUG
import AppKit
import SwiftUI
import SwiftliliKit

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
    /// 启动参数 `-debugChannel 名字`：只听自己的通道，卡顿记录也分开写，不影响同时开着的其它调试实例。
    private static let channel = UserDefaults.standard.string(forKey: "debugChannel").map { "." + $0 } ?? ""
    static let name = Notification.Name("life.vae.Swiftlili.debug" + channel)
    private static let stallPath = "/tmp/stall_live\(channel).txt"
    private static var token: NSObjectProtocol?

    /// 常驻的主线程卡顿监视：间隔超过 40ms 就记一行到 /tmp/stall_live.txt（带主滚动视图的位置），用来分析真人操作时的掉帧。
    private static func startStallMonitor() {
        // 启动参数 `-debugStallMS 毫秒` 可以改门槛，看小掉帧用 20。
        let custom = UserDefaults.standard.double(forKey: "debugStallMS")
        let threshold = custom > 0 ? custom / 1000 : 0.040
        var last = CACurrentMediaTime(); let start = last; var lastY = 0.0
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            let now = CACurrentMediaTime(); let gap = now - last; last = now
            let y = mainScrollView(in: MainWindowController.shared?.window.contentView)?.contentView.bounds.origin.y ?? 0
            let dy = y - lastY; lastY = y
            if gap > threshold || abs(dy) > 1200 {
                let line = String(format: "t=%.2f gap=%.0fms dy=%.0f y=%.0f\n", now - start, gap * 1000, dy, y)
                if let h = FileHandle(forWritingAtPath: stallPath) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
                else { try? line.write(toFile: stallPath, atomically: true, encoding: .utf8) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    static func install() {
        startStallMonitor()
        // 启动参数 `-debugOpenVideo BV…`（分 P 再加 `-debugOpenCID cid`）：只作用于本进程，不走分布式通知（那会同时打到别的实例）。
        if let bv = UserDefaults.standard.string(forKey: "debugOpenVideo"), !bv.isEmpty {
            let cid = Int64(UserDefaults.standard.integer(forKey: "debugOpenCID"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppState.shared.openVideo(bv, cid: cid > 0 ? cid : nil, rememberHistory: false) }
        }
        token = DistributedNotificationCenter.default().addObserver(
            forName: name, object: nil, queue: .main) { note in
            let cmd = note.userInfo?["cmd"] as? String ?? ""
            let arg = note.userInfo?["arg"] as? String ?? ""
            MainActor.assumeIsolated { run(cmd, arg) }
        }
    }

    private static func run(_ cmd: String, _ arg: String) {
        guard let controller = MainWindowController.shared else { return }
        // 有表单弹出时，点击 / 按键都作用在表单上，坐标也按表单算。
        var sheet = controller.window.attachedSheet
        while let above = sheet?.attachedSheet { sheet = above }
        let popover = (sheet ?? controller.window).childWindows?.last { String(describing: type(of: $0)).contains("Popover") }
        let window = popover ?? sheet ?? controller.window
        let state = AppState.shared
        switch cmd {
        case "popular":     // arg: 榜单栏目（all weekly precious rank music game），排行榜可带分区序号 "rank,1"，音乐榜 "music,3"
            let parts = arg.split(separator: ",").map(String.init)
            let hub = PopularHubViewModel.shared
            if let section = parts.first.flatMap(PopularHubViewModel.Section.init) { hub.section = section }
            if parts.count > 1, let n = Int(parts[1]) {
                if hub.section == .rank, PopularHubViewModel.RankCategory.all.indices.contains(n) { hub.category = PopularHubViewModel.RankCategory.all[n].value }
                if hub.section == .music, let kind = MusicChartKind(rawValue: n) { hub.musicKind = kind }
            }
        case "goto":        // arg: AppDestination.rawValue（home popular dynamic live watchLater favorites history following search）
            if let d = AppDestination(rawValue: arg) { state.selection = d }
        case "articlecomments": // 打开当前专栏页的评论弹层
            NotificationCenter.default.post(name: Notification.Name("SwiftliliDebugArticleComments"), object: nil)
        case "note":        // arg: 笔记 cvid。视频页评论栏在时打开笔记弹层
            NotificationCenter.default.post(name: Notification.Name("SwiftliliDebugNote"), object: arg)
        case "article":     // arg: opus:<动态 id> | cv:<专栏号>
            let parts = arg.split(separator: ":").map(String.init)
            if parts.count == 2 {
                if parts[0] == "cv", let id = Int64(parts[1]) { state.openArticle(.cv(id)) }
                else if parts[0] == "opus" { state.openArticle(.opus(parts[1])) }
            }
        case "messages":    // arg: reply | at | like（消息页分类）
            if let kind = MessageKind(rawValue: arg) { MessageCenterModel.shared.kind = kind }
            state.selection = .messages
        case "alert":       // arg: 空 = 把所有窗口里的按钮和文字写到 /tmp/swiftlili-alert.txt；否则按下标题是它的按钮
            var views = NSApp.windows.compactMap(\.contentView), texts: [String] = []
            while let view = views.popLast() {
                if let button = view as? NSButton { if !arg.isEmpty, button.title == arg { button.performClick(nil); return }; texts.append("[\(button.title)]") }
                else if let field = view as? NSTextField { texts.append(field.stringValue) }
                views += view.subviews
            }
            try? texts.joined(separator: "\n").write(toFile: "/tmp/swiftlili-alert.txt", atomically: true, encoding: .utf8)
        case "blocklist":   // 打开账号屏蔽列表管理（作为主窗口的弹窗）
            let host = NSHostingController(rootView: DanmakuBlockSheet())
            controller.window.contentViewController?.presentAsSheet(host)
        case "alldynamics": // 关注页选中「全部动态」
            if let mid = state.user?.id { FollowingsViewModel.model(for: mid).select(FollowingsViewModel.allID) }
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
        case "wheelat":     // arg: "x,y,每次像素,次数"。滚动该位置所在的列表
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 4, let root = window.contentView?.superview,
                  let hit = root.hitTest(NSPoint(x: p[0], y: window.frame.height - p[1])),
                  let scroll = (hit as? NSScrollView) ?? hit.enclosingScrollView else { break }
            for _ in 0..<Int(p[3]) {
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(p[2]), wheel2: 0, wheel3: 0),
                   let event = NSEvent(cgEvent: cg) { scroll.scrollWheel(with: event) }
            }
        case "chatflood":   // arg: 条数。往直播消息列表灌假消息（只在本机显示）
            LiveChatCenter.shared.chat.debugFlood(Int(arg) ?? 20)
        case "iwheel":      // arg: "每次像素,次数"。滚动**右侧栏**里的列表（最靠右的滚动视图）
            let p = arg.split(separator: ",").compactMap { Int32($0) }
            if p.count == 2, let scroll = rightmostScrollView(in: window.contentView) {
                for _ in 0..<Int(p[1]) {
                    if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: p[0], wheel2: 0, wheel3: 0),
                       let event = NSEvent(cgEvent: cg) { scroll.scrollWheel(with: event) }
                }
            }
        case "renderrow":   // 用合成评论渲染一行评论到 /tmp/swiftlili-row.png（验证文字 + 表情的排版）
            let json = """
            {"rpid":1,"ctime":0,"like":1,"action":0,"root":0,"parent":0,"rcount":0,"replies":[],
             "member":{"mid":"1","uname":"硬核视距","avatar":""},
             "content":{"message":"厉害，楼上楼下[doge]，再来一句比较长的文字看看换行之后表情在行尾会不会被裁[doge][doge]",
               "emote":{"[doge]":{"url":"https://i0.hdslb.com/bfs/emote/3087d273a78ccaff4bb1e9972e2ba2a7583c9f11.png","meta":{"size":1}}}}}
            """
            if let comment = try? JSONDecoder().decode(Comment.self, from: Data(json.utf8)) {
                let input = CommentRowInput(root: comment, replies: [], moreTitle: nil, isLoadingMore: false,
                                            working: [], userMID: nil, isLoadingNote: false)
                let layout = CommentRowLayout.make(input, width: 380)
                var dbg = "attachments=\(layout.attachments.count)\n"
                for t in layout.texts { if let b = t.box {
                    dbg += "box len=\(b.storage.length) glyphs=\(b.manager.numberOfGlyphs) str=\(b.storage.string.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))\n"
                    b.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: b.storage.length)) { v, r, _ in
                        if let a = v as? NSTextAttachment { dbg += "  att at \(r) bounds=\(a.bounds) cls=\(type(of: a)) glyphRect=\(b.manager.boundingRect(forGlyphRange: b.manager.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: b.container))\n" }
                    }
                } }
                try? dbg.write(toFile: "/tmp/swiftlili-dbg.txt", atomically: true, encoding: .utf8)
                let row = CommentRowView(frame: NSRect(x: 0, y: 0, width: 380, height: layout.height))
                let host = NSWindow(contentRect: row.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                host.contentView = row
                row.configure(layout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    row.needsDisplay = true
                    row.displayIfNeeded()
                    let n = layout.texts.compactMap { $0.box?.emoteImages.count }.reduce(0, +)
                    try? "emoteImages=\(n) version=\(layout.version)".write(toFile: "/tmp/swiftlili-dbg2.txt", atomically: true, encoding: .utf8)
                    if let cg = row.layer?.contents, CFGetTypeID(cg as CFTypeRef) == CGImage.typeID {
                        let image = cg as! CGImage
                        let canvas = NSImage(size: NSSize(width: image.width, height: image.height))
                        canvas.lockFocus()
                        NSColor(white: 0.12, alpha: 1).setFill()
                        NSRect(x: 0, y: 0, width: image.width, height: image.height).fill()
                        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)).draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
                        canvas.unlockFocus()
                        let rep = NSBitmapImageRep(data: canvas.tiffRepresentation!)!
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/swiftlili-row.png"))
                    }
                    _ = host
                }
            }
        case "lightbox":    // 打开图片浏览层（用几张公开图片）；arg 可写起始序号
            let urls = ["https://i0.hdslb.com/bfs/archive/23da0e03bac7adeeeb7f30e1d5857c7665bfe713.jpg", "https://i2.hdslb.com/bfs/archive/9a06744ebe0a8444ec019b81570e65eceada4c7d.jpg", "https://i2.hdslb.com/bfs/archive/e20b5b70190d5045d754eb5e15f18c242e76dc2e.jpg"].compactMap(URL.init(string:))
            state.lightbox = LightboxState(urls: urls, index: Int(arg) ?? 0)
        case "lightboxzoom": // 等于双击图片
            NotificationCenter.default.post(name: Notification.Name("SwiftliliDebugLightboxZoom"), object: nil)
        case "lightboxpan": // arg: "每次dx,每次dy,次数"。模拟触控板双指拖动，每 8 毫秒一次，最后松手
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 3 else { break }
            Task { @MainActor in
                for i in 0...Int(p[2]) {
                    let ended = i == Int(p[2])
                    NotificationCenter.default.post(name: .lightboxScroll, object: nil, userInfo: [
                        "dx": CGFloat(ended ? 0 : p[0]), "dy": CGFloat(ended ? 0 : p[1]), "ended": ended, "wheel": false])
                    try? await Task.sleep(nanoseconds: 8_000_000)
                }
            }
        case "lightboxclose":
            state.lightbox = nil
        case "danmakustyle": // arg: scrolling | simple
            PlaybackController.shared.flowingDanmaku = (arg != "simple")
        case "special":     // 在当前播放时间注入一条高级弹幕（arg 为 JSON，缺省用示例）
            let c = PlaybackController.shared
            let json = arg.isEmpty ? "[0.3,0.4,\"1-1\",60,\"高级弹幕测试 SPECIAL\",3,0,0.3,0.4,500,0,1,\"SimSun\",1]" : arg
            let m = DanmakuMessage(id: UInt64(Date().timeIntervalSince1970 * 1000), time: max(0, c.timeSeconds), text: json,
                                   color: 0xFFFF00, mode: 7, pool: 0, weight: 10, attr: 0)
            c.danmakuMessages = (c.danmakuMessages + [m]).sorted { $0.time < $1.time }
        case "seekto":      // arg: 秒
            if let t = Double(arg) { PlaybackController.shared.seek(to: t) }
        case "rate":        // arg: 倍速
            if let r = Float(arg) { PlaybackController.shared.setRate(r) }
        case "fullscreen":  // 进入 / 退出视频全屏
            PlaybackController.shared.toggleFullScreen()
        case "flytest":     // arg: 秒数（系统约 0.5）。走一遍进 / 出全屏的过渡动画，但不请求系统全屏；再发一次就退出
            PlaybackController.shared.debugTransition(duration: Double(arg) ?? 0.5)
        case "pinch":       // arg: "x,y,每步缩放量,步数"。模拟触控板双指缩放（正数张开）；配合 `-debugPinchDryRun YES` 不真的进出全屏
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 4, p[3] >= 1 else { break }
            for step in 0...Int(p[3]) {
                let phase: NSEvent.Phase = step == 0 ? .began : (step == Int(p[3]) ? .ended : .changed)
                guard let event = debugMagnifyEvent(at: CGPoint(x: p[0], y: p[1]), in: window, amount: step == 0 ? 0 : p[2], phase: phase) else { break }
                NSApp.sendEvent(event)
            }
        case "quality":     // arg: 清晰度编号，等于在清晰度菜单里选它
            PlaybackController.shared.qualityChangeHandler?(Int(arg) ?? 80)
        case "toggleplay":
            PlaybackController.shared.togglePlayback()
        case "playstate":   // 把播放状态写到 ~/.swiftlili-devtools/state.txt
            let c = PlaybackController.shared
            try? "playing=\(c.isPlaying) time=\(c.timeSeconds) duration=\(c.durationSeconds) ended=\(c.hasReachedEnd) speed=\(c.speed) msgs=\(c.danmakuMessages.count) chat=\(LiveChatCenter.shared.chat.items.count) \(PlaybackController.core.debugVideoInfo())".write(toFile: NSHomeDirectory() + "/.swiftlili-devtools/state.txt", atomically: true, encoding: .utf8)
        case "search":      // arg: 关键词（提交搜索）
            if arg.hasPrefix("live:") { state.searchKind = .live; state.searchText = String(arg.dropFirst(5)) }
            else if arg.hasPrefix("user:") { state.searchKind = .user; state.searchText = String(arg.dropFirst(5)) }
            else if arg.hasPrefix("film:") { state.searchKind = .film; state.searchText = String(arg.dropFirst(5)) }
            else if arg.hasPrefix("bangumi:") { state.searchKind = .bangumi; state.searchText = String(arg.dropFirst(8)) }
            else { state.searchText = arg }
            state.submitSearch()
        case "bangumi":     // arg: season_id（详情页）| tab名 discover/index/rank/timeline | ep:<season_id>（播放第一集）
            if let id = Int64(arg) { state.openBangumi(id) }
            else if arg.hasPrefix("ep:"), let id = Int64(arg.dropFirst(3)) {
                Task { @MainActor in
                    if let r = try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: id)).result, let ep = r.episodes.first {
                        state.openVideo(ep.bvid, cid: ep.cid, seasonID: id)
                    }
                }
            } else if let t = BangumiViewModel.Tab(rawValue: arg) { state.selection = .bangumi; BangumiViewModel.shared.tab = t }
        case "user":        // arg: mid
            if let mid = Int64(arg) { state.openUser(mid) }
        case "followkind":  // arg: bangumi | drama（追番页的分类）
            BangumiFollowListModel.shared.kind = arg == "drama" ? .drama : .bangumi
        case "favpick":     // arg: bvid。打开「收藏到」弹窗
            FavoriteSheets.pick(bvid: arg)
        case "favfolder":   // arg: 收藏夹名称。收藏页切到这个收藏夹
            let library = LibraryViewModel.store(for: .favorites)
            if let folder = library.folders.first(where: { $0.title == arg }) { library.selectedFolderID = folder.id }
        case "favedit", "favdelete":   // 编辑 / 删除收藏页当前这个收藏夹
            let library = LibraryViewModel.store(for: .favorites)
            guard let folder = library.folders.first(where: { $0.id == library.selectedFolderID }), !folder.isDefault else { break }
            if cmd == "favedit" { FavoriteSheets.edit(folder) } else { FavoriteSheets.confirmDelete(folder) { library.errorMessage = $0 } }
        case "typetext":    // arg: 文字。写进当前获得焦点的输入框
            (window.firstResponder as? NSTextView)?.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "composedynamic": // 打开「发动态」弹窗（只打开，不发布）
            controller.showDynamicComposer()
        case "favnew":      // 打开「新建收藏夹」
            FavoriteSheets.edit(nil)
        case "video":       // arg: bvid
            state.openVideo(arg)
        case "tab":         // arg: videos | dynamics（UP 主主页）
            NotificationCenter.default.post(name: Notification.Name("SwiftliliDebugTab"), object: arg)
        case "mute":        // 测试时不出声
            let c = PlaybackController.shared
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
        case "activate":    // 把测试窗口切到最前（玻璃按钮在后台是灰的），会抢焦点
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        case "report":      // 把分栏状态写到 /tmp/swiftlili-layout.txt
            controller.debugReport()
        case "login":       // 打开登录 sheet
            state.isShowingLogin = true
        case "settings":    // arg: 可带页面序号 0–4
            controller.showSettings()
            if let index = Int(arg) {
                for w in NSApp.windows { (w.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = index }
            }
        case "click":       // arg: "x,y"（窗口左上角起的点）。把真正的鼠标按下 / 抬起交给窗口派发，不动用户的指针
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 2 else { break }
            let at = NSPoint(x: p[0], y: window.frame.height - p[1])
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        case "tap":         // arg: "x,y"。直接把点击交给该位置命中的视图；窗口在后台时也有效（"click" 需要窗口在前台）
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 2, let root = window.contentView?.superview else { break }
            let at = NSPoint(x: p[0], y: window.frame.height - p[1])
            guard let target = root.hitTest(at) else { break }
            // 系统按钮按下后自己跟踪鼠标，等不到队列里的抬起：直接触发。
            if let button = target as? NSButton, type(of: button) == NSButton.self || button.className.contains("TextLinkButton") { button.performClick(nil); break }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    type == .leftMouseDown ? target.mouseDown(with: event) : target.mouseUp(with: event)
                }
            }
        case "drag":        // arg: "x1,y1,x2,y2[,抬起前停几秒]"。直接把按下、拖动（分 20 步）、抬起交给起点命中的视图，不动用户的指针
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count >= 4, let root = window.contentView?.superview,
                  let target = root.hitTest(NSPoint(x: p[0], y: window.frame.height - p[1])) else { break }
            for step in 0...21 {
                let t = min(Double(step) / 20, 1)
                let at = NSPoint(x: p[0] + (p[2] - p[0]) * t, y: window.frame.height - p[1] - (p[3] - p[1]) * t)
                let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 21 ? .leftMouseUp : .leftMouseDragged
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) / 60 + (step == 21 && p.count > 4 ? p[4] : 0)) {
                    guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                    switch type {
                    case .leftMouseDown: target.mouseDown(with: event)
                    case .leftMouseUp: target.mouseUp(with: event)
                    default: target.mouseDragged(with: event)
                    }
                }
            }
            try? "\(type(of: target))".write(toFile: "/tmp/drag.txt", atomically: true, encoding: .utf8)
        case "hover":       // arg: "x,y"。把鼠标移动交给该位置所有跟踪鼠标的视图（系统同样不管遮挡），不动真实指针
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count == 2, let root = window.contentView else { break }
            let at = NSPoint(x: p[0], y: window.frame.height - p[1])
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { break }
            NSView.debugPointer = at
            // 收到的视图写到 /tmp/hover.txt。
            var hits: [String] = []
            func visit(_ view: NSView) {
                guard !view.isHidden else { return }
                // 网格的跟踪区要窗口在前台才装上，后台测试时直接认类型。
                if view.bounds.intersection(view.visibleRect).contains(view.convert(at, from: nil)),
                   view is VideoGridCollectionView || view is RowCellView || view is HoverTracker.TrackingView || view.trackingAreas.contains(where: { $0.owner === view && $0.options.contains(.mouseMoved) }) { view.mouseMoved(with: event); hits.append("\(type(of: view))") }
                view.subviews.forEach(visit)
            }
            visit(root)
            try? "covered=\(PointerCover.contains(at, in: window)) \(hits)".write(toFile: "/tmp/hover.txt", atomically: true, encoding: .utf8)
        case "contextmenu": // arg: "x,y[,秒数]"。该位置右键会出现的菜单，标题写到 /tmp/contextmenu.txt；给了秒数就真的弹出这么久，用来截图
            let p = arg.split(separator: ",").compactMap { Double($0) }
            guard p.count >= 2, let root = window.contentView else { break }
            let at = NSPoint(x: p[0], y: window.frame.height - p[1])
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { break }
            var view = root.superview?.hitTest(at), menu: NSMenu?
            while let current = view, menu == nil { menu = current.menu(for: event); view = current.superview }
            if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
            // 没有图标的项前面加「!」。
            func titles(_ menu: NSMenu) -> [String] {
                menu.items.flatMap { [$0.isSeparatorItem ? "—" : ($0.image == nil ? "!" : "") + $0.title] + ($0.submenu.map(titles) ?? []) }
            }
            try? "\(menu.map(titles) ?? [])".write(toFile: "/tmp/contextmenu.txt", atomically: true, encoding: .utf8)
            if p.count > 2, let menu {
                menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: p[2], inModes: [.common, .eventTracking])
                menu.popUp(positioning: nil, at: window.convertPoint(toScreen: at), in: nil)
            }
        case "menupick":    // arg: "x,y|菜单项|子菜单项"。执行该位置右键菜单里的这一项（不弹出菜单）
            let parts = arg.split(separator: "|").map(String.init)
            let p = (parts.first ?? "").split(separator: ",").compactMap { Double($0) }
            guard p.count == 2, parts.count > 1, let root = window.contentView else { break }
            let at = NSPoint(x: p[0], y: window.frame.height - p[1])
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { break }
            var view = root.superview?.hitTest(at), menu: NSMenu?
            while let current = view, menu == nil { menu = current.menu(for: event); view = current.superview }
            for (index, title) in parts.dropFirst().enumerated() {
                guard let current = menu, let item = current.items.first(where: { $0.title == title }) else { break }
                if index == parts.count - 2 { current.performActionForItem(at: current.index(of: item)) } else { menu = item.submenu }
            }
        case "cmdkey":      // arg: 字母。发一次 ⌘+字母；随后把输入框内容和选中范围写到 /tmp/field.txt
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: arg, charactersIgnoringModifiers: arg,
                                            isARepeat: false, keyCode: 0) {
                NSApp.postEvent(event, atStart: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let editor = window.firstResponder as? NSTextView
                try? "text=[\(editor?.string ?? "nil")] selected=\(editor?.selectedRange() ?? NSRange()) model=[\(state.searchText)]"
                    .write(toFile: "/tmp/field.txt", atomically: true, encoding: .utf8)
            }
        case "key":         // arg: 键码（D=2、F=3）。按一下不带修饰键的键；随后把第一响应者和播放状态写到 /tmp/key.txt
            guard let code = UInt16(arg) else { break }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let text = window.firstResponder as? NSTextView
                let c = PlaybackController.shared
                try? "responder=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") editable=\(text?.isEditable ?? false) selected=\(text?.selectedRange().length ?? 0) danmaku=\(c.danmakuEnabled) fullscreen=\(c.isVideoFullscreen) speed=\(c.speed)"
                    .write(toFile: "/tmp/key.txt", atomically: true, encoding: .utf8)
            }
        case "marktext":    // arg: 拼音。模拟输入法选字阶段（未确定的文字）；空 = 取消。先让输入框获得焦点
            if let editor = window.firstResponder as? NSTextView {
                editor.setMarkedText(arg, selectedRange: NSRange(location: (arg as NSString).length, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        case "compose":     // 唤起弹幕输入框
            PlaybackController.shared.wantsDanmakuComposer = true
        case "refresh":
            state.requestRefresh()
        case "pip":
            let c = PlaybackController.shared
            c.togglePictureInPicture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                try? "available=\(c.isPiPAvailable) active=\(c.isPiPActive) core=\(PlaybackController.core.isPiPActive)".write(toFile: "/tmp/pip.txt", atomically: true, encoding: .utf8)
            }
        case "autoscroll":  // arg: 秒数。以约 1500px/s 连续滚动主列表，同时记录主线程卡顿到 /tmp/stall.txt
            guard let scroll = mainScrollView(in: window.contentView) else { break }
            let parts = arg.split(separator: ",").compactMap { Double($0) }
            let seconds = parts.first ?? 10; let px = Int32(parts.count > 1 ? parts[1] : 25)
            var lastY = 0.0; var last = CACurrentMediaTime(); var lines: [String] = []; let start = last
            let mon = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
                let now = CACurrentMediaTime(); let gap = now - last; last = now
                let yy = scroll.contentView.bounds.origin.y
                if abs(yy - lastY) > Double(px) * 12 { lines.append(String(format: "JUMP t=%.2f dy=%.0f y=%.0f", now - start, yy - lastY, yy)) }
                lastY = yy
                if gap > 0.024 { lines.append(String(format: "t=%.2f gap=%.0fms y=%.0f", now - start, gap * 1000, scroll.contentView.bounds.origin.y)) }
            }
            let drive = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -px, wheel2: 0, wheel3: 0),
                   let event = NSEvent(cgEvent: cg) { scroll.scrollWheel(with: event) }
            }
            RunLoop.main.add(mon, forMode: .common); RunLoop.main.add(drive, forMode: .common)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                mon.invalidate(); drive.invalidate()
                try? (lines.joined(separator: "\n") + "\nend y=\(scroll.contentView.bounds.origin.y)").write(toFile: "/tmp/stall.txt", atomically: true, encoding: .utf8)
            }
        case "histfilter":  // arg: all | archive | live
            LibraryViewModel.historyStore.historyFilter = LibraryViewModel.HistoryFilter(rawValue: arg) ?? .all
        case "close":       // 工具栏的叉号
            MainWindowController.shared?.closeContent()
        case "playerstate": // 写到 /tmp/playerstate.txt
            let c = PlaybackController.shared
            try? "bvid=\(c.bvid ?? "nil") playing=\(c.isPlaying) loading=\(c.isLoadingVideo) t=\(PlaybackController.core.preciseTime) page=\(state.selection) quality=\(c.selectedQuality) options=\(c.qualityOptions.map(\.0)) upNext=\(c.upNext != nil) danmaku=\(c.danmakuEnabled)".write(toFile: "/tmp/playerstate.txt", atomically: true, encoding: .utf8)
        case "subtitle":    // arg: 字幕菜单里的序号，空 = 关闭；菜单内容写到 /tmp/subtitle.txt
            let controller = PlaybackController.shared
            controller.selectSubtitle(Int(arg))
            try? (controller.subtitleOptions.map { "\($0.id) \($0.name)" }.joined(separator: "\n") + "\n选中 \(controller.selectedSubtitle.map(String.init) ?? "关闭")")
                .write(toFile: "/tmp/subtitle.txt", atomically: true, encoding: .utf8)
        case "segmentdelay": // arg: 秒数，每个分片晚这么久才开始下载，0 恢复
            LocalHLSBridge.shared.debugDelaySegments(Double(arg) ?? 0)
        case "externalrate": // arg: 0 | 1，模拟画中画窗口的暂停 / 播放
            PlaybackController.core.debugExternalRate(Float(arg) ?? 0)
        case "back":
            state.goBack()
        case "scrollreport":
            if let sc = mainScrollView(in: window.contentView) { try? "y=\(sc.contentView.bounds.origin.y) top=\(sc.contentInsets.top)".write(toFile: "/tmp/scrollreport.txt", atomically: true, encoding: .utf8) }
        default: break
        }
    }

    private static func rightmostScrollView(in view: NSView?) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, s.documentView != nil, s.bounds.width > 100,
               // 右侧栏没选中的标签页被移到窗口外，不算。
               let content = s.window?.contentView, content.bounds.intersects(s.convert(s.bounds, to: content)) {
                let x = s.convert(s.bounds, to: nil).midX
                if best == nil || x > best!.convert(best!.bounds, to: nil).midX { best = s }
            }
            v.subviews.forEach(walk)
        }
        if let view { walk(view) }
        return best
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
/// 造一个触控板双指缩放事件。系统没有公开的办法，字段编号是 CGEvent 的私有字段，只在调试版里用。
/// `point` 从窗口左上角算起。
private func debugMagnifyEvent(at point: CGPoint, in window: NSWindow, amount: Double, phase: NSEvent.Phase) -> NSEvent? {
    typealias SetLocation = @convention(c) (CGEvent, CGPoint) -> Void
    guard let event = CGEvent(source: nil), let gesture = CGEventType(rawValue: 29),
          let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
    event.type = gesture
    func field(_ raw: UInt32) -> CGEventField { CGEventField(rawValue: raw)! }
    event.setIntegerValueField(field(110), value: 8)    // 手势种类：缩放
    event.setDoubleValueField(field(113), value: amount)
    // 这里的阶段编号和 NSEvent 不同：1 开始、2 变化、4 结束。
    event.setIntegerValueField(field(132), value: phase == .began ? 1 : (phase == .ended ? 4 : 2))
    for raw: UInt32 in [51, 91, 92] { event.setIntegerValueField(field(raw), value: Int64(window.windowNumber)) }
    unsafeBitCast(symbol, to: SetLocation.self)(event, point)
    return NSEvent(cgEvent: event)
}
#endif
