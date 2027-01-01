import AppKit
import SwiftUI
import SwiftliliKit

/// 视频画面上的"按住加速"手势层。
///
/// ## 为什么不用 SwiftUI 手势
///
/// 这个功能前后踩了两次坑，两次都是**手势识别不可靠**，不是逻辑写错：
///
/// 1. 最早用 `onLongPressGesture`：实测按住 1.6 秒期间它的 `pressing` 回调会
///    交替打出杂散的 `true/false`，而且**"松开"回调不一定到达**。
/// 2. 改成 `DragGesture(minimumDistance: 0)`（见 git 历史）当时看似解决了，
///    但用户实测仍然"一直快进、跳跃" —— 也就是 `onEnded` 照样会丢，
///    倍速卡在加速档下不来。只要释放事件丢一次，用户看到的就是"视频一直在快进"，
///    而且他自己无法恢复（除非去倍速菜单手动改）。
///
/// 结论：**加速档必须有确定的退出路径**，不能依赖某一个手势回调一定到达。
/// 这里改用 AppKit 的 `mouseDown` / `mouseUp` / `mouseDragged` / `mouseExited`：
///
/// - `mouseUp` 由 AppKit 直接投递到视图，不走手势识别器，没有"识别失败"这回事；
/// - `mouseExited` 覆盖"按住后把鼠标拖出画面再松手"；
/// - `mouseDragged` 覆盖"按住后拖到控件区再松手"（此时 mouseUp 会被控件吃掉）；
/// - `reset()` 由外部在场景变化（换集、进入/退出全屏、页面消失）时调用，
///   作为与事件无关的兜底。
///
/// 单击 / 双击也在这一层判定，因为 SwiftUI 的 TapGesture 与同时挂着的
/// DragGesture 本来就会互相抢事件（用户反馈的"单击变快进"就是这一类）。
/// 判定口径照抄 AppKit：第二次点击与第一次间隔不超过系统双击间隔即算双击。
struct PlayerHoldGestureOverlay: NSViewRepresentable {
    var isEnabled: Bool = true
    var onTap: () -> Void = {}
    var onDoubleTap: () -> Void = {}
    /// 触控板双指张开（true）/ 捏合（false）越过门槛。返回是否真的切换了；没切换时这一次手势继续有效。
    var onPinch: (Bool) -> Bool = { _ in false }
    /// 开始按住（尚未加速）。
    var onHoldBegan: () -> Void = {}
    /// 按住超过阈值，进入加速档。
    var onHoldRecognized: () -> Void = {}
    /// 加速档必须退出（松手 / 拖出画面 / 被外部复位）。
    var onHoldEnded: () -> Void = {}
    /// 这一层是否要处理某个点（视图本地坐标）。
    ///
    /// **不能只有"玩家区域"这一层概念**：控件栏、进度条、清晰度/倍速菜单、
    /// 弹幕输入框浮在画面上，如果这一层把整块画面都吃掉，那些控件就全点不到了。
    /// 这个覆盖层最终放在 ZStack 最上层，所以必须自己把"控件区域"让出去。
    var isPointInteractive: (CGPoint) -> Bool = { _ in true }

    func makeNSView(context: Context) -> PlayerHoldGestureView {
        let view = PlayerHoldGestureView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: PlayerHoldGestureView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: PlayerHoldGestureView) {
        view.isEnabled = isEnabled
        view.onTap = onTap
        view.onDoubleTap = onDoubleTap
        view.onPinch = onPinch
        view.onHoldBegan = onHoldBegan
        view.onHoldRecognized = onHoldRecognized
        view.onHoldEnded = onHoldEnded
        view.isPointInteractive = isPointInteractive
    }

    static func dismantleNSView(_ nsView: PlayerHoldGestureView, coordinator: Void) {
        nsView.reset()
        nsView.removePinchMonitor()
    }
}

final class PlayerHoldGestureView: NSView {
    /// 按住多久才算"长按加速"。与 B 站网页端的手感对齐，也给单击留出余量。
    static let holdDelay: TimeInterval = 0.35
    /// 判定"这一下是双击还是单击"的窗口。
    ///
    /// 用**固定 0.28 秒**而不是系统的 `NSEvent.doubleClickInterval`（通常约 0.5s）：
    /// 单击要等这个窗口过去才能确定不是双击，所以窗口越长，单击（暂停）越"迟钝"。
    /// 0.28s 是手感与识别率的折中；极慢的双击会被当成两次单击 —— 而两次单击
    /// 是同一个开关（暂停⇄播放）来回切，结果无害。
    static let doubleClickInterval: TimeInterval = 0.28

    var isEnabled = true
    var onTap: () -> Void = {}
    var onDoubleTap: () -> Void = {}
    var onPinch: (Bool) -> Bool = { _ in false }
    var onHoldBegan: () -> Void = {}
    var onHoldRecognized: () -> Void = {}
    var onHoldEnded: () -> Void = {}
    var isPointInteractive: (CGPoint) -> Bool = { _ in true }

    private var holdTimer: Timer?
    private var lastTapAt: Date?
    /// 已经收到第一下点击、正在等"双击窗口"过去的那次单击。
    ///
    /// 必须**延迟执行**：早先的写法是第一次点击立刻 `onTap()`（暂停），
    /// 第二次点击再 `onDoubleTap()`（切屏），于是双击必然同时触发两件事
    /// —— 用户实测"在切屏的同时进行了暂停"。
    private var pendingSingleTap: DispatchWorkItem?
    private var isPressed = false
    private var didBoost = false
    /// 本次按下是否进过加速档（即使加速档中途被打断也保持为真）。
    /// 松手时据此决定要不要当单击：进过加速档的按下，松手绝不能触发暂停。
    private var holdConsumedPress = false

    /// 这个覆盖层只处理鼠标，不需要自己画任何东西，也绝不能挡住键盘焦点。
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 落在"不属于本层"的点（控件栏等）返回 nil，让事件继续往下走。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled, bounds.contains(point), isPointInteractive(point) else { return nil }
        return super.hitTest(point)
    }

    // MARK: - 事件

    override func mouseDown(with event: NSEvent) {
        PlaybackTrace.log("mouseDown button=\(event.buttonNumber) type=\(event.type.rawValue) modifierFlags=\(event.modifierFlags.rawValue)")
        guard isEnabled, isPrimaryClick(event) else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
        didBoost = false
        holdConsumedPress = false
        scheduleHoldTimer()
        onHoldBegan()
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, isPrimaryClick(event) else {
            super.mouseUp(with: event)
            return
        }
        // 没收到过按下的松开不算单击：点弹幕时按下被事件监听吃掉，macOS 12 仍会把松开派到这里。
        guard isPressed else { return }
        let wasBoosting = didBoost || holdConsumedPress
        endHold()
        holdConsumedPress = false
        if !wasBoosting { registerTap() }
    }

    /// 只对"主键单击"生效。
    ///
    /// **右键绝不能被算成加速**：右键在这层本该完全不参与（系统上下文菜单、
    /// 其他手势都靠它）。这里挡三道，任何一道缺失都可能把右键吞成主键：
    /// - `buttonNumber == 0`：主键是 0，右键是 1，中键是 2；
    /// - 排除 Control + 左键：macOS 里 Control-click 是"辅助点击"，语义等于右键；
    /// - `type` 必须是左键事件（`rightMouseDown` 走的是另一个方法，双保险）。
    ///
    /// 注：如果某个鼠标驱动把右键**本身就是发给系统的主键事件**，那 AppKit
    /// 侧看到的信息与真左键完全一致，代码上无从分辨 —— 那种情况只能从系统
    /// 设置或鼠标驱动去修，这条日志就是用来把这种情况与"代码抢了右键"区分开的。
    private func isPrimaryClick(_ event: NSEvent) -> Bool {
        event.buttonNumber == 0
            && (event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .leftMouseDragged)
            && !event.modifierFlags.contains(.control)
    }

    /// 右键/中键在本层明确不处理，原样交回系统。
    override func rightMouseDown(with event: NSEvent) {
        PlaybackTrace.log("rightMouseDown button=\(event.buttonNumber) —— 右键，本层忽略")
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        super.rightMouseUp(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        PlaybackTrace.log("otherMouseDown button=\(event.buttonNumber) —— 中键/其他键，本层忽略")
        super.otherMouseDown(with: event)
    }

    /// 按住之后拖动鼠标：AppKit 会把后续事件变成 `mouseDragged`，
    /// `mouseUp` 依然会送到本视图（即使光标已经离开画面），所以这里也要能收工。
    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isPrimaryClick(event) else {
            super.mouseDragged(with: event)
            return
        }
        guard isPressed else { return }
        // 拖出自身范围就立刻退出加速档：这时候用户显然不是"按住快进"了。
        let point = convert(event.locationInWindow, from: nil)
        if !bounds.contains(point) {
            endHold()
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard isEnabled, isPressed else {
            super.mouseExited(with: event)
            return
        }
        // 按住后把鼠标移出画面：退出加速档，但**保持 isPressed**，
        // 这样松手时那一次 `mouseUp` 不会又被当成一次单击（否则会在快进结束时
        // 顺手暂停视频，用户会觉得"越弄越乱"）。
        if didBoost {
            didBoost = false
            holdTimer?.invalidate()
            holdTimer = nil
            onHoldEnded()
            PlaybackTrace.log("hold -> 光标离开画面，退出加速档")
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 换窗口（进/出视频全屏、视频页重建）时不允许残留加速档。
        reset()
        if window == nil { removePinchMonitor() } else { installPinchMonitor() }
    }

    // MARK: - 双指缩放

    /// 累计缩放量到这个值就触发（张开为正、捏合为负，各算各的）。
    private static let pinchThreshold: CGFloat = 0.2
    private var pinchMonitor: Any?
    /// 手指放上来之后累计的张开量和捏合量；为 nil 表示没有进行中的手势，或这次已经触发过。
    private var pinch: (open: CGFloat, close: CGFloat)?

    /// 用事件监听而不是 `magnify(with:)`：控件栏那一条不归本层命中，但在那上面缩放也应该有效。
    private func installPinchMonitor() {
        guard pinchMonitor == nil else { return }
        pinchMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            self?.trackPinch(event)
            return event
        }
    }

    func removePinchMonitor() {
        if let pinchMonitor { NSEvent.removeMonitor(pinchMonitor) }
        pinchMonitor = nil
        pinch = nil
    }

    private func trackPinch(_ event: NSEvent) {
        if event.phase.contains(.began) {
            let point = convert(event.locationInWindow, from: nil)
            let onPicture = isEnabled && event.window === window && window?.attachedSheet == nil
                && visibleRect.intersection(bounds).contains(point) && AppState.shared.lightbox == nil
            pinch = onPicture ? (0, 0) : nil
        }
        // 只认从画面上开始的手势；一次手势最多切换一次，切完要松手再来。
        guard var amount = pinch else { return }
        // 中途反向就从反向处重新累计。
        amount.open = max(0, amount.open + event.magnification)
        amount.close = max(0, amount.close - event.magnification)
        pinch = amount
        if (amount.open >= Self.pinchThreshold && onPinch(true)) || (amount.close >= Self.pinchThreshold && onPinch(false)) {
            pinch = nil
        } else if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
            pinch = nil
        }
    }

    // MARK: - 加速档

    private func scheduleHoldTimer() {
        holdTimer?.invalidate()
        let timer = Timer(timeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            guard let self, self.isPressed, !self.didBoost else { return }
            self.didBoost = true
            self.holdConsumedPress = true
            PlaybackTrace.log("hold -> 进入加速档")
            self.onHoldRecognized()
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    /// 收工：**只要可能进过加速档就必须走这里**，这是"倍速卡住"的唯一防线。
    private func endHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        isPressed = false
        if didBoost {
            didBoost = false
            PlaybackTrace.log("hold -> 松开/结束，恢复原倍速")
            onHoldEnded()
        }
    }

    /// 外部兜底复位（场景变化时调用）。
    func reset() {
        // 待执行的单击也要撤掉：否则离开画面后它还会"补一发"暂停，
        // 用户会觉得返回/切页时播放状态自己变了。
        pendingSingleTap?.cancel()
        pendingSingleTap = nil
        lastTapAt = nil
        if didBoost { PlaybackTrace.log("hold -> 视图被复位（换窗口或拆除）") }
        endHold()
    }

    // MARK: - 单击 / 双击

    private func registerTap() {
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) <= Self.doubleClickInterval {
            // 第二下：这是双击。**取消**还没执行的那次单击，只做切屏。
            lastTapAt = nil
            pendingSingleTap?.cancel()
            pendingSingleTap = nil
            PlaybackTrace.log("tap -> 双击（已取消待执行的单击）")
            onDoubleTap()
            return
        }
        // 第一下：先不执行单击，等窗口过去确认没有第二下再执行。
        lastTapAt = now
        pendingSingleTap?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSingleTap = nil
            self.lastTapAt = nil
            PlaybackTrace.log("tap -> 单击（窗口内无第二下）")
            self.onTap()
        }
        pendingSingleTap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleClickInterval, execute: work)
    }
}
