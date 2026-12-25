#if DEBUG
import AppKit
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
    static let name = Notification.Name("life.vae.Swiftlili.debug")
    private static var token: NSObjectProtocol?

    /// 常驻的主线程卡顿监视：间隔超过 40ms 就记一行到 /tmp/stall_live.txt（带主滚动视图的位置），用来分析真人操作时的掉帧。
    private static func startStallMonitor() {
        var last = CACurrentMediaTime(); let start = last; var lastY = 0.0
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            let now = CACurrentMediaTime(); let gap = now - last; last = now
            let y = mainScrollView(in: MainWindowController.shared?.window.contentView)?.contentView.bounds.origin.y ?? 0
            let dy = y - lastY; lastY = y
            if gap > 0.040 || abs(dy) > 1200 {
                let line = String(format: "t=%.2f gap=%.0fms dy=%.0f y=%.0f\n", now - start, gap * 1000, dy, y)
                if let h = FileHandle(forWritingAtPath: "/tmp/stall_live.txt") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
                else { try? line.write(toFile: "/tmp/stall_live.txt", atomically: true, encoding: .utf8) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    static func install() {
        startStallMonitor()
        // 启动参数 `-debugOpenVideo BV…`：只作用于本进程，不走分布式通知（那会同时打到别的实例）。
        if let bv = UserDefaults.standard.string(forKey: "debugOpenVideo"), !bv.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppState.shared.openVideo(bv, rememberHistory: false) }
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
                                            working: [], composerFor: nil, userMID: nil, isLoadingNote: false)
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
                row.configure(layout, composer: nil)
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
        case "toggleplay":
            PlaybackController.shared.togglePlayback()
        case "playstate":   // 把播放状态写到 ~/.swiftlili-devtools/state.txt
            let c = PlaybackController.shared
            try? "playing=\(c.isPlaying) time=\(c.timeSeconds) duration=\(c.durationSeconds) ended=\(c.hasReachedEnd) speed=\(c.speed) msgs=\(c.danmakuMessages.count) chat=\(LiveChatCenter.shared.chat.items.count) \(PlaybackController.core.debugVideoInfo())".write(toFile: NSHomeDirectory() + "/.swiftlili-devtools/state.txt", atomically: true, encoding: .utf8)
        case "search":      // arg: 关键词（提交搜索）
            if arg.hasPrefix("live:") { state.searchKind = .live; state.searchText = String(arg.dropFirst(5)) }
            else if arg.hasPrefix("user:") { state.searchKind = .user; state.searchText = String(arg.dropFirst(5)) }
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
        case "report":      // 把分栏状态写到 /tmp/swiftlili-layout.txt
            controller.debugReport()
        case "login":       // 打开登录 sheet
            state.isShowingLogin = true
        case "settings":
            controller.showSettings()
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
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    type == .leftMouseDown ? target.mouseDown(with: event) : target.mouseUp(with: event)
                }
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
            try? "bvid=\(c.bvid ?? "nil") playing=\(c.isPlaying) loading=\(c.isLoadingVideo) page=\(state.selection)".write(toFile: "/tmp/playerstate.txt", atomically: true, encoding: .utf8)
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
#endif
