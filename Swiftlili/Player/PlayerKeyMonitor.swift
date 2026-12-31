import AppKit
import SwiftUI
import SwiftliliKit

/// 播放器的键盘控制（方向键 + 音量）。
///
/// ## 为什么不用 `keyboardShortcut`
///
/// 方向键以前是通过 `Commands` 里的 `.keyboardShortcut(.rightArrow, ...)` 绑的。
/// 那条路有个**看不到按键重复**的死穴：SwiftUI 的菜单快捷键不暴露 `isARepeat`，
/// 所以按住 `→` 时 macOS 的按键重复（系统默认约 0.37 秒后开始，每秒约 30 次）
/// 会被当成 30 次独立的"前进 5 秒" —— 用户看到的就是**一直快进、跳跃**。
///
/// 换成 `NSEvent` 本地监听之后能拿到 `isARepeat`，**一次物理按下只算一次**。
///
/// ## 方向键的语义：按住 = 倍速，快按 = 跳转
///
/// 与"按住画面加速"完全同一套口径（连阈值都共用），两者手感一致：
///
/// - **按住 ≥ `holdDelay`**：只把倍速提到加速档（当前 3x），**不跳转**；松手只还倍速。
/// - **按住 < `holdDelay`**（快按快松）：算一次"前进/后退 5 秒"。
///
/// ### 为什么按住期间绝不发 seek
///
/// 两轮对照实验（2026-10-03，同一网络流）：
///
/// | 操作 | 结果 |
/// | --- | --- |
/// | 只加速（按住画面 6 秒） | `rate 1→3→1`，`buffering` **0 条**，播放位置稳步推进 |
/// | 先 seek 再加速（旧的方向键实现） | `rate 1→3`，**连续 30+ 条 `buffering`，画面冻结 10 秒**，松手也不恢复 |
///
/// 结论：**"seek 完立刻变速"会让 VLC 在这个流上供不上**。
///
/// ### 中途试过"松手再补一次跳转"，已撤销
///
/// 那一版按住只加速、松手时把这一下的 5 秒补上（先还倍速、再 seek，顺序是安全的，
/// 也不再卡死）。但用户实测的反馈是：**松手会莫名其妙往前跳一下** ——
/// "按住加速"与"跳转"本来就是两个意图，强行绑定一个补偿动作只会让人意外。
/// 现在按住就是纯加速，位置一点都不动。
///
/// ## 为什么不需要"是否是文本框"这类判断
///
/// 视频页自己的**搜索框**就是 `NSTextView`（SwiftUI 的 TextField 背后是它）。
/// 第一响应者是**可编辑**的文本视图时整体让路，按键还给打字和光标移动 —— 这比去问
/// `AppState` 要状态可靠，因为这里读的就是真正吃到键盘的那个对象。
/// 只读的可选中文字（标题、简介）选中后第一响应者也是 `NSTextView`，不能让路。
@MainActor
final class PlayerKeyMonitor: ObservableObject {
    static let shared = PlayerKeyMonitor()

    /// 方向键一次跳转的秒数（**只对快按生效**）。
    static let stepSeconds = 5.0
    /// 按住多久算"按住加速"而不是"一次跳转"。
    ///
    /// 与 `PlayerHoldGestureView.holdDelay` 取同一个值：鼠标长按与键盘按住
    /// 是同一个功能，阈值不一致会让两边的临界手感不一样。
    static let holdDelay: TimeInterval = 0.35
    /// 按住时的临时倍速，与"按住画面加速"共用同一个上限（3x）。
    static let boostRate = PlaybackController.boostRate
    /// 加速最长能持续多久。
    ///
    /// 兜底上界：万一 `keyUp` 丢了又没被下面的看门狗发现，倍速不会无限挂着。
    /// 60 秒足够按住快进一段，又不至于让视频在无人看管时一直跑。
    static let maximumBoostDuration: TimeInterval = 60

    /// 倍速是否处于"按住方向键"的加速中（界面据此显示"快进中"徽标）。
    @Published private(set) var isArrowBoosting = false

    /// 主窗口是否还挂着这个监听。设置窗口弹出时主窗口的标记会消失，
    /// 那种状态下方向键不该再去动视频。
    private var isInstalled = false
    private var monitor: Any?
    private var watchdog: Timer?

    private enum ArrowKey: UInt16, Hashable {
        case left = 123
        case right = 124
    }

    /// 本层**真正接管**的键：← →（按住加速 / 快按跳转）、↑ ↓（音量）、
    /// 空格（播放/暂停）、M（静音）、F（全屏）、D（弹幕开关）、[ ]（减速 / 加速）。
    ///
    /// 只有这些键的事件才会被消费掉；其余一律放行给菜单快捷键。
    /// 早先这里没有白名单、末尾无条件 `return nil`，把**所有无修饰键**都吞了 ——
    /// 于是菜单里的空格（播放/暂停）、`M`（静音）、`F`（全屏）全部失效。
    /// 用户只报"空格不能暂停"，实际一起坏掉的还有 M 与 F。
    ///
    /// 补充实测（2026-10-03）：把这里改成只放行之后，空格/M/F 已经能到达菜单，
    /// 但**菜单项并没有响应** —— AX 查到的菜单项全是"启用"，
    /// 而 `SwiftUI.CommandMenu` 上 `.keyboardShortcut(x, modifiers: [])`
    /// （**无修饰键**）在本 App 里不匹配。带修饰键的（⌘1、⌘K）与此无关。
    /// 所以这三条最终都改由本层处理，菜单项保留只为显示快捷键提示。
    private static let handledKeyCodes: Set<UInt16> = [
        ArrowKey.left.rawValue, ArrowKey.right.rawValue,
        126,   // ↑ 音量 +
        125,   // ↓ 音量 −
        49,    // 空格：播放 / 暂停
        46,    // M：静音
        3,     // F：全屏
        2,     // D：弹幕开关
        33,    // [：减速
        30     // ]：加速
    ]

    private var heldArrowKeys: Set<ArrowKey> = []
    private var speedBeforeBoost: Float = 1
    private var boostStartedAt: Date?
    /// 加速起效的延时任务：按下后要等满 `holdDelay` 才真的改倍速，
    /// 免得"快按快松"时倍速被闪一下。
    private var boostDelayTask: Task<Void, Never>?
    /// 连续多少次看门狗采样都读到"方向键未按下"。见 `startWatchdog` 的说明。
    private var missedKeyUpChecks = 0

    func install() {
        isInstalled = true
        start()
        installMenuShortcutDisplay()
    }

    func uninstall() {
        isInstalled = false
        finishArrowHold(PlaybackController.shared, arrow: nil)
    }

    func start() {
        guard monitor == nil else { return }
        // 局部事件监听的 block 本来就在主线程被调用；直接同步处理，
        // 不引入 Task 跳转（否则"消费掉这个事件"的返回值就没法同步给出了）。
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    // MARK: - 事件处理

    private func handle(_ event: NSEvent) -> NSEvent? {
        // 有任何一个修饰键就不管：⇧← 之类留给系统与用户自行定义的快捷键。
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            return event
        }

        let session = PlaybackController.shared
        guard isInstalled, session.bvid != nil else { return event }
        // 图片浏览层打开时，方向键属于浏览层（切换图片），不能让视频跟着快进。
        if AppState.shared.lightbox != nil { return event }
        // 正在文本框里打字（搜索框、弹幕输入框、屏蔽词编辑器）：按键属于输入框。
        if let text = window?.firstResponder as? NSTextView, text.isEditable { return event }
        // 回车 / 小键盘回车：唤起控制栏并聚焦弹幕输入框。只在视频页或全屏、且输入框可用时接管。
        if event.keyCode == 36 || event.keyCode == 76 {
            guard event.type == .keyDown, !event.isARepeat, canComposeDanmaku(event, session: session) else { return event }
            session.wantsDanmakuComposer = true
            return nil
        }
        // **只接管方向键。其余按键必须原样放行**，否则菜单里的快捷键收不到。
        guard Self.handledKeyCodes.contains(event.keyCode) else {
            PlaybackTrace.log("keyMonitor 放行 keyCode=\(event.keyCode)")
            return event
        }

        switch event.type {
        case .keyDown:
            handleKeyDown(event.keyCode, isRepeat: event.isARepeat, session: session)
        case .keyUp:
            handleKeyUp(event.keyCode, session: session)
        default:
            return event
        }
        // 走到这里说明这是本层负责的键，消费掉：菜单里那条同名项不再参与，
        // 避免"按键重复 + 菜单动作"双份触发。
        return nil
    }

    private func canComposeDanmaku(_ event: NSEvent, session: PlaybackController) -> Bool {
        var onPlayerPage = session.isVideoFullscreen
        if case .video = AppState.shared.selection { onPlayerPage = true }
        // 弹窗、面板、表单里的回车是它们自己的默认按钮。
        return onPlayerPage && event.window === window && window?.attachedSheet == nil && window?.sheetParent == nil && !(window is NSPanel)
            && session.danmakuEnabled && session.canSendDanmaku && AppState.shared.user != nil
    }

    private func handleKeyDown(_ keyCode: UInt16, isRepeat: Bool, session: PlaybackController) {
        // 按键重复：只记录、不做任何动作。
        //
        // 这里就是那个 bug 的修复点 —— 以前 `keyboardShortcut` 看不到这个标志，
        // 于是系统每秒约 30 次的重复被当成 30 次"前进 5 秒"。重复本身不算错，
        // 错的是让**每一次重复都产生一次动作**。
        if isRepeat {
            PlaybackTrace.log("key keyCode=\(keyCode) isRepeat=true -> 忽略（按住不累加动作）")
            return
        }

        if let arrow = ArrowKey(rawValue: keyCode) {
            // 直播没有进度可跳，也没有倍速：左右方向键什么都不做。
            if session.isLive { return }
            beginArrowHold(arrow, session: session)
            return
        }

        switch keyCode {
        case 126: session.changeVolume(by: 5)
        case 125: session.changeVolume(by: -5)
        case 49:
            // **空格放在这里，而不是只靠菜单的 `keyboardShortcut(.space)`。**
            //
            // 实测：菜单里那条 `.keyboardShortcut(.space, modifiers: [])` 在
            // AppKit 的 key-equivalent 匹配里收不到空格（监听层已确认把事件原样
            // 放行了，播放状态仍不变）。这与本文件顶部记录的是同一类问题 ——
            // "菜单快捷键这条路对某些键不可靠"，所以改由 NSEvent 处理。
            //
            // 按住的重复已被上面的 `isRepeat` 拦掉，长按空格不会反复切播/暂停。
            PlaybackTrace.log("key -> 空格：播放 / 暂停")
            session.togglePlayback()
        case 46:
            // 同上：菜单里那条 `.keyboardShortcut("m", modifiers: [])` 实测不匹配。
            PlaybackTrace.log("key -> M：静音")
            session.toggleMute()
        case 3:
            PlaybackTrace.log("key -> F：全屏")
            session.toggleFullScreen()
        case 2:
            PlaybackTrace.log("key -> D：弹幕开关")
            session.danmakuEnabled.toggle()
        case 33:
            if !session.isLive { session.stepRate(by: -1) }
        case 30:
            if !session.isLive { session.stepRate(by: 1) }
        default: break
        }
    }

    private func handleKeyUp(_ keyCode: UInt16, session: PlaybackController) {
        guard let arrow = ArrowKey(rawValue: keyCode) else { return }
        heldArrowKeys.remove(arrow)
        guard heldArrowKeys.isEmpty else { return }
        finishArrowHold(session, arrow: arrow)
    }

    // MARK: - 按住加速

    private func beginArrowHold(_ arrow: ArrowKey, session: PlaybackController) {
        if heldArrowKeys.isEmpty {
            speedBeforeBoost = session.speed
            boostStartedAt = Date()
            // 等满阈值再加速：这样"快按快松"不会被闪一下倍速，
            // 而那一次点击会在 `finishArrowHold` 里被当成跳转。
            boostDelayTask?.cancel()
            boostDelayTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(Self.holdDelay * 1_000_000_000))
                guard !Task.isCancelled, !self.heldArrowKeys.isEmpty else { return }
                self.applyBoost(session)
            }
        }
        heldArrowKeys.insert(arrow)
    }

    private func applyBoost(_ session: PlaybackController) {
        guard !isArrowBoosting else { return }
        isArrowBoosting = true
        session.setRate(Self.boostRate)
        startWatchdog()
        PlaybackTrace.log("arrowHold -> 倍速 \(speedBeforeBoost) -> \(Self.boostRate)（只加速，不跳转）")
    }

    /// 收工。
    ///
    /// - 真的进过加速档（按住够久）→ **只还倍速，位置一动不动**。
    /// - 没进过（快按快松）→ 算一次跳转。
    ///
    /// 这两条是互斥的，不会出现"又加速又跳"那种让人意外的组合。
    private func finishArrowHold(_ session: PlaybackController, arrow: ArrowKey?) {
        boostDelayTask?.cancel()
        boostDelayTask = nil
        heldArrowKeys.removeAll()
        missedKeyUpChecks = 0
        stopWatchdog()

        if isArrowBoosting {
            isArrowBoosting = false
            session.setRate(speedBeforeBoost)
            boostStartedAt = nil
            PlaybackTrace.log("arrowHold -> 松开，仅恢复倍速到 \(speedBeforeBoost)（不跳转）")
            return
        }

        // 没加速过 = 这是一次"快按快松"，按用户意图跳转。
        boostStartedAt = nil
        guard let arrow else { return }
        let delta = arrow == .right ? Self.stepSeconds : -Self.stepSeconds
        PlaybackTrace.log("key -> 快按，跳转 \(String(format: "%.0f", delta))s")
        session.seek(by: delta)
    }

    // MARK: - 兜底

    /// `NSEvent` 的本地监听是应用级事件**观察者**，不是键状态的权威来源：
    /// 窗口失焦、切到别的 App、系统弹窗都会让 `keyUp` 丢掉。丢一次倍速就永久
    /// 卡在加速档（这个功能历史上踩过，见经验库 L-004），所以这里查物理按键状态兜底。
    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isArrowBoosting else { return }
                let expired = self.boostStartedAt.map {
                    Date().timeIntervalSince($0) > Self.maximumBoostDuration
                } ?? false

                // **`CGEventSource.keyState` 在刚按下后的一小段时间里会给出 false**：
                // 实测 0.25 秒时就查，会立刻误判成"键已弹起"并把加速收掉（用户看到
                // 的是"按了没反应"）。所以给物理键状态一个宽限期，并**连续两次**
                // 都读到"未按下"才认定松手 —— 物理按键状态是异步反映的，一次采样
                // 不足以定论。
                let graceElapsed = self.boostStartedAt.map {
                    Date().timeIntervalSince($0) > 1.2
                } ?? false
                let physicallyDown = self.isAnyArrowPhysicallyDown()
                if physicallyDown { self.missedKeyUpChecks = 0 }
                let looksReleased = graceElapsed && !physicallyDown && {
                    self.missedKeyUpChecks += 1
                    return self.missedKeyUpChecks >= 2
                }()

                guard looksReleased || expired else { return }
                PlaybackTrace.log("arrowHold -> 兜底收工（released=\(looksReleased) expired=\(expired)）")
                self.finishArrowHold(PlaybackController.shared, arrow: nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func isAnyArrowPhysicallyDown() -> Bool {
        for key in [ArrowKey.left, .right] {
            if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key.rawValue)) { return true }
        }
        return false
    }

    // MARK: - 菜单里的快捷键展示

    /// 菜单里那几条"后退/前进"不再用键盘快捷键驱动（原因见文件顶部说明），
    /// 但**快捷键的提示还得显示**，否则用户无从知道方向键能用。
    ///
    /// 做法：把 `keyEquivalent` 留空（不参与按键匹配），只在菜单**打开的那一小段
    /// 时间**里把它填上供显示，`menuDidClose` 立刻清空。这样既没有"按住方向键
    /// 触发菜单动作"的路径，菜单里又照旧写着 `←` / `→`。
    func installMenuShortcutDisplay() {
        menuDelegate.onOpen = { [weak self] menu in
            guard let self else { return }
            self.menuShortcutItems = MenuShortcutItems(menu: menu)
            self.menuShortcutItems?.show()
        }
        menuDelegate.onClose = { [weak self] in
            self?.menuShortcutItems?.hide()
            self?.menuShortcutItems = nil
        }
        if menuDelegateHolder == nil {
            let holder = MenuDelegateHolder(delegate: menuDelegate)
            menuDelegateHolder = holder
            DispatchQueue.main.async {
                NSApp.mainMenu?.delegate = holder
            }
        }
    }

    private final class MenuDelegateHolder: NSObject, NSMenuDelegate {
        let delegate: PlayerMenuDelegate
        init(delegate: PlayerMenuDelegate) { self.delegate = delegate }
        func menuWillOpen(_ menu: NSMenu) { delegate.onOpen?(menu) }
        func menuDidClose(_ menu: NSMenu) { delegate.onClose?() }
    }

    final class PlayerMenuDelegate: NSObject {
        var onOpen: ((NSMenu) -> Void)?
        var onClose: (() -> Void)?
    }

    /// 菜单里四条"后退/前进"项的句柄，用于临时挂/摘快捷键提示。
    private struct MenuShortcutItems {
        let items: [(NSMenuItem, String)]

        init?(menu: NSMenu) {
            guard let playback = menu.item(withTitle: "播放")?.submenu else { return nil }
            let wanted: [(String, String)] = [
                ("后退 5 秒", String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
                ("前进 5 秒", String(UnicodeScalar(NSRightArrowFunctionKey)!)),
                ("后退 10 秒", String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
                ("前进 10 秒", String(UnicodeScalar(NSRightArrowFunctionKey)!))
            ]
            var found: [(NSMenuItem, String)] = []
            for (title, symbol) in wanted {
                if let item = playback.items.first(where: { $0.title == title }) {
                    found.append((item, symbol))
                }
            }
            guard !found.isEmpty else { return nil }
            items = found
        }

        func show() {
            for (item, symbol) in items {
                item.keyEquivalent = symbol
                item.keyEquivalentModifierMask = item.title.contains("10 秒") ? [.shift] : []
            }
        }

        func hide() {
            for (item, _) in items {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }

    private let menuDelegate = PlayerMenuDelegate()
    private var menuDelegateHolder: MenuDelegateHolder?
    private var menuShortcutItems: MenuShortcutItems?

    private var window: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
    }
}

/// 把键盘监听装到窗口上，并在场景变化时收工。
private struct PlayerKeyMonitorInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        PlayerKeyMonitor.shared.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Void) {
        PlayerKeyMonitor.shared.uninstall()
    }
}

extension View {
    /// 装一次键盘监听。放在根视图上即可（监听本身与页面无关）。
    func installsPlayerKeyMonitor() -> some View {
        background(PlayerKeyMonitorInstaller().frame(width: 0, height: 0))
    }
}
