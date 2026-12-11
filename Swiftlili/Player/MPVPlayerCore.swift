import Foundation
import MpvClient
import MpvRender

/// libmpv 的 Swift 封装：只做"播放器"这一件事。
///
/// ## 为什么不是 VLCKit
///
/// VLC 3.x 在 3 倍速下有两个实测问题：切换倍速后**有几秒没有声音**，以及高倍速下
/// 时间伸缩器会把流拖死在 `buffering`。mpv 把"保音调变速"当一等能力（`scaletempo2`），
/// 实测同一条 bilibili DASH 流上 3x 播放、来回切倍速，音频管线零报错、A-V 始终收敛。
///
/// ## 集成方式的硬约束（来自 Vendor/libmpv 的构建参数）
///
/// - `-Dmacos-cocoa-cb=disabled` ⇒ **mpv 不能自己渲染到窗口**，
///   所以**不能**用 `wid` 嵌窗口那条路（会得到黑屏），必须由 App 提供渲染目标。
/// - 视频渲染用 **软件渲染后端**（`MPV_RENDER_API_TYPE_SW`）：
///   OpenGL 路线实测两版都黑屏（GL 上下文与显示链不可靠），软件渲染稳定。
///   代价是色彩转换/缩放在 CPU 上单线程做，比 GPU 渲染费 CPU —— 这一点如实记着，
///   如果以后用户报"播放时 CPU 高"，第一个该看的就是它。
///
/// ## 线程模型
///
/// `mpv_*` 调用是线程安全的，但 Swift 侧的状态必须固定在一个 actor 上。
/// 这里统一用 `@MainActor`：`mpv_wait_event` 由主线程定时器驱动，
/// 回调也在主线程发出，避免把 mpv 的事件对象跨线程传。
@MainActor
final class MPVPlayerCore {
    /// 播放器状态，对齐我们原来用 VLCKit 时的语义。
    enum State: Equatable {
        case idle
        case loading
        case playing
        case paused
        case buffering
        case ended
        case failed(String)
    }

    private(set) var handle: OpaquePointer?
    private var didConfigure = false
    private var renderCount = 0
    private var glFrameCount = 0
    /// mpv 最近一次写回的行步长（字节）。用于和视图侧的推算值对照。
    private(set) var lastStride = 0
    private var renderContext: OpaquePointer?
    /// 线程无关的渲染句柄：画面在 Core Animation 的渲染线程里画（见 `MPVGLLayer`）。
    nonisolated let renderBridge = MPVRenderBridge()
    private var eventTimer: Timer?

    // MARK: - 对外回调

    var onStateChange: ((State) -> Void)?
    var onTimeChange: ((Double, Double) -> Void)?   // (当前秒, 总秒)
    var onLog: ((String) -> Void)?

    // MARK: - 对外只读状态

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    private(set) var currentTime: Double = 0
    /// 观察到的属性最新值（见 `configure`）。主线程只读这些缓存，不再向 mpv 发阻塞请求。
    private var observedTime: Double = 0
    private var observedDuration: Double = 0
    private var observedPaused = true
    private var observedEOF = false
    private(set) var duration: Double = 0

    // MARK: - 渲染

    /// 软件渲染出来的 BGRA 像素缓冲。由 `MPVSoftwareRenderer` 在每次 draw 前填充。
    private(set) var pixelWidth = 0
    private(set) var pixelHeight = 0
    private(set) var frameBuffer: UnsafeMutableRawPointer?

    /// 必须自己持有格式串：`(s as NSString).utf8String` 是临时转换，
    /// 出作用域即悬空 —— 实测会直接 Segmentation fault。
    private let pixelFormat: UnsafeMutablePointer<CChar> = strdup("bgra")!
    private var frameBufferCapacity = 0

    // MARK: - 生命周期

    init() {
        handle = mpv_create()
    }

    // 刻意**不写 deinit**：Swift 6 的 nonisolated deinit 不允许碰这些
    // MainActor 隔离、且非 Sendable 的成员（handle / renderContext / 缓冲指针）。
    // 清理统一走 `shutdown()` —— 这个播放器与 App 同生命周期，只有退出时才需要清。

    /// 初始化播放器。必须在设置完选项、创建渲染上下文之前调用一次。
    func configure(options: [String: String]) {
        guard let handle else {
            PlaybackTrace.log("[mpv] configure: handle 为空")
            return
        }
        if didConfigure {
            PlaybackTrace.log("[mpv] configure: 重复调用，忽略")
            return
        }
        didConfigure = true
        PlaybackTrace.log("[mpv] configure: 开始，选项 \(options.count) 项")
        for (key, value) in options {
            let status = mpv_set_option_string(handle, key, value)
            if status < 0 {
                log("选项 \(key)=\(value) 失败: \(errorText(status))")
            }
        }
        let status = mpv_initialize(handle)
        PlaybackTrace.log("[mpv] mpv_initialize -> \(status) (\(errorText(status)))")
        // **必须显式订阅**：mpv 不会主动把日志作为事件推给客户端，
        // 光设 `msg-level` 只会影响它自己的控制台。少了这一行，
        // `MPV_EVENT_LOG_MESSAGE` 永远不会到，排查"加载失败"时就一片空白。
        _ = mpv_request_log_messages(handle, "warn")
        NSLog("[swiftlili-mpv] initialize -> %d", status)
        if status < 0 {
            state = .failed("mpv 初始化失败: \(errorText(status))")
            return
        }
        // **属性用"观察"（事件推送），不在主线程轮询 `mpv_get_property`。**
        // `mpv_get_property` 是阻塞调用：要等 mpv 核心线程响应。主线程每个 tick 都这样等，一旦核心线程恰好在等主线程
        // （全屏 / 显示切换引起的音频或视频输出重配置），就是死锁 —— 实测某个视频一进全屏主线程就永久停住。
        // 观察属性的变化由 `mpv_wait_event(…, 0)`（非阻塞）取回，主线程再也不会因为读属性而被 mpv 卡住。
        _ = mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
        _ = mpv_observe_property(handle, 4, "eof-reached", MPV_FORMAT_FLAG)
        // 渲染上下文由控制器在 GL 上下文 current 之后显式创建（见 configureCore）。
        startEventPump()
    }

    /// `get_proc_address` 回调：mpv 用它取 GL 函数地址。
    /// macOS 上用 `dlsym(RTLD_DEFAULT, ...)` 即可（OpenGL.framework 已在进程中）。
    private static let getProcAddress: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? = { _, name in
        guard let name else { return nil }
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }

    /// 创建 **OpenGL（GPU）渲染上下文**。
    ///
    /// **调用前必须先让一个 `NSOpenGLContext` current**，mpv 会立刻用它初始化 GL 状态。
    ///
    /// 为什么优先用它：软件渲染的 CPU 开销实测 **单核 145~182%**（1080p），
    /// 因为它每帧都要在 CPU 上做色彩转换 + 缩放；走 GL 这些交给 GPU。
    @discardableResult
    func createOpenGLRenderContext() -> Bool {
        guard let handle, renderContext == nil else { return renderContext != nil }
        let apiType = strdup(MPV_RENDER_API_TYPE_OPENGL)!
        defer { free(apiType) }
        var initParams = mpv_opengl_init_params(get_proc_address: Self.getProcAddress,
                                                get_proc_address_ctx: nil)
        var params: [mpv_render_param] = [
            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE,
                             data: UnsafeMutableRawPointer(apiType)),
            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
                             data: UnsafeMutableRawPointer(&initParams)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
        ]
        let status = mpv_render_context_create(&renderContext, handle, &params)
        MPVLogSink.write("[gl] createOpenGLRenderContext -> \(status) (\(errorText(status))) ctx=\(renderContext != nil)")
        if status >= 0, let renderContext { renderBridge.attach(renderContext) }
        return status >= 0
    }

    /// 用 GPU 渲染到指定 framebuffer（视图用 `fbo = 0`，即默认帧缓冲）。
    @discardableResult
    func renderGL(fbo: Int32, width: Int, height: Int) -> Bool {
        guard let renderContext, width > 0, height > 0 else { return false }
        guard mpv_render_context_update(renderContext) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else {
            return false
        }
        var fboInfo = mpv_opengl_fbo(fbo: fbo, w: Int32(width), h: Int32(height), internal_format: 0)
        var flip: Int32 = 1
        var params: [mpv_render_param] = [
            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO,
                             data: UnsafeMutableRawPointer(&fboInfo)),
            mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y,
                             data: UnsafeMutableRawPointer(&flip)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
        ]
        let status = mpv_render_context_render(renderContext, &params)
        if status < 0 {
            log("GL 渲染失败: \(errorText(status))")
            return false
        }
        glFrameCount += 1
        if glFrameCount % 300 == 0 {
            MPVLogSink.write("[gl] 已渲染 \(glFrameCount) 帧（\(width)x\(height)）")
        }
        return true
    }

    private func createSoftwareRenderContext() {
        guard let handle, renderContext == nil else { return }
        // **API 类型串必须自己持有**。
        //
        // 坑（踩了两次，第二次是在移植时）：`UnsafeMutableRawPointer(mutating: MPV_RENDER_API_TYPE_SW)`
        // 里 `MPV_RENDER_API_TYPE_SW` 是 Swift 从 C 字符串常量桥接来的**临时**指针，
        // 出了这个表达式就失效。mpv 在创建期间要读它，拿到悬空指针后行为不可预测
        // —— 实测表现为 `mpv_render_context_create` 返回 -19（operation not implemented），
        // 而且**同一个进程里随后再创建也会继续失败**，非常像"这个库不支持 SW"。
        // 正确做法：`strdup` 拷一份，用完释放。
        let apiType = strdup(MPV_RENDER_API_TYPE_SW)!
        defer { free(apiType) }
        // **关闭 advanced control**（默认是开的）。
        //
        // 开启时 `mpv_render_context_render()` 允许在下一帧还没准备好时"跳帧返回"，
        // 于是返回后缓冲里可能是**上一帧的部分内容/中间状态** —— 表现为画面出现
        // 横向彩色撕裂带。关掉它，render 返回即表示这一帧已经完整写进缓冲，
        // 我们紧接着拷贝就是一致的一帧（代价是少了 mpv 的零拷贝优化）。
        var advancedControl: Int32 = 0
        var params: [mpv_render_param] = [
            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE,
                             data: UnsafeMutableRawPointer(apiType)),
            mpv_render_param(type: MPV_RENDER_PARAM_ADVANCED_CONTROL,
                             data: UnsafeMutableRawPointer(&advancedControl)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
        ]
        let status = mpv_render_context_create(&renderContext, handle, &params)
        NSLog("[swiftlili-mpv] render_context_create(SW) -> %d ctx=%@", status, renderContext == nil ? "nil" : "ok")
        if status < 0 {
            log("软件渲染上下文创建失败: \(errorText(status))")
        }
    }

    // MARK: - 播放控制

    /// 打开一条媒体（B 站 DASH 的**视频**流）。
    ///
    /// 音频是另一条流，必须在文件加载完成后用 `attachAudio` 挂上 ——
    /// `--audio-file` 只是命令行别名，`audio-files-append` 是运行时属性，
    /// 在这份 libmpv 里都不当初始化选项使（实测分别报 option/property not found）。
    /// 打开媒体。
    ///
    /// - Parameter httpHeaders: 追加到请求上的 HTTP 头。**B 站取流必须带 Cookie**：
    ///   App 是登录态时请求的是高码率流，服务端会校验会话；而 mpv 不像 VLCKit 那样
    ///   自动共享 `HTTPCookieStorage`，缺 Cookie 会直接 `403 Forbidden`
    ///   （实测现象：`END_FILE reason=4 error=-13`，mpv 日志里是 `HTTP error 403`）。
    /// 一次装载的结果。由 `FILE_LOADED` / `END_FILE(error)` 事件兑现。
    /// 供"换节点重试"判断这一条到底成没成 —— 只看事件回调无法同步等待。
    private var pendingLoadContinuation: CheckedContinuation<Bool, Never>?

    /// 正在装载新文件。装载期间到达的 `END_FILE(reason=.stop)`
    /// 属于被替换掉的旧媒体，不应被当成"播完"。
    private var isLoadingNewFile = false

    func load(url: String, startTime: Double? = nil, autoplay: Bool = true,
              httpHeaders: [String: String] = [:]) {
        guard let handle else { return }
        isLoadingNewFile = true
        applyHTTPHeaders(httpHeaders)
        // 把实际要打开的地址打出来：加载失败时它是第一手证据
        // （URL 过期、路径被改写、参数拼接错误，看这一行就能分辨）。
        NSLog("[swiftlili-mpv] loadfile -> %@", url)
        NSLog("[swiftlili-mpv] loadfile 参数 start=%@ autoplay=%@", startTime.map { String($0) } ?? "nil", autoplay ? "yes" : "no")
        state = .loading
        hasLoadedCurrentFile = false
        // **不要在这里清 `pendingAudioURL`**：调用顺序是
        // `setAudioURL(...)` → `load(...)`，在 load 里清空等于每次加载都主动
        // 丢弃音频地址 —— 表现为"有画面但完全没声音"，而且日志里连 audio-add
        // 的调用都不会出现，很容易误判成"音轨挂载失败"。
        // 音频是另一条流，必须留到 `FILE_LOADED` 之后由 `audio-add` 挂上。
        didAttachAudio = false
        var args: [String] = ["loadfile", url, "replace"]
        if let startTime, startTime > 1 {
            args.append("start=\(String(format: "%.3f", startTime))")
        }
        command(args, on: handle)
        setProperty("pause", autoplay ? "no" : "yes")
    }

    private var pendingAudioURL: String?
    private var didAttachAudio = false

    /// 当前这个文件是否已经加载完成（收到过 `FILE_LOADED`）。
    ///
    /// 用来防 `eof-reached` 的残留：它在 EOF 置真后会**一直保持为真**，
    /// 自动连播换到下一集时可把新一集误判为"播完" → 暂停 + 连播链断掉。
    private var hasLoadedCurrentFile = false

    /// 挂外部音轨。由 `FILE_LOADED` 事件触发，早于它调用会回 "error running command"。
    fileprivate func attachPendingAudioIfNeeded() {
        guard !didAttachAudio, let url = pendingAudioURL, let handle else {
            MPVLogSink.write("[audio] 跳过挂载（已挂=\(didAttachAudio) 有地址=\(pendingAudioURL != nil)）")
            return
        }
        // 只在**真的成功**之后才记下"挂过了"，失败时要留给下一次事件重试
        // （文件加载与事件到达的先后顺序在不同流上并不一致）。
        let status = rawCommand(["audio-add", url], on: handle)
        if status >= 0 {
            didAttachAudio = true
            MPVLogSink.write("[audio] audio-add 成功")
        } else {
            MPVLogSink.write("[audio] audio-add 失败(\(errorText(status)))，等待下次事件重试")
        }
    }

    /// 把 HTTP 头落到 mpv 的 `http-header-fields` 选项上。
    ///
    /// 每个"媒体项"都要重设一次：这个选项是 per-file 的，挂在播放器实例上
    /// 只对下一次 `loadfile` 生效。
    private func applyHTTPHeaders(_ headers: [String: String]) {
        guard let handle, !headers.isEmpty else { return }
        // mpv 要的是逗号分隔的 "Name: value" 列表。
        // `http-header-fields` 是 mpv 的**字符串列表**选项（官方例子
        // `--http-header-fields='A: 1','B: 2'`），分隔符是 `,`。
        //
        // 危险点：**不能把含逗号的值放进列表**。`User-Agent` 就自带逗号
        // （`(KHTML, like Gecko)`），放进来会被切成两半，生成无冒号的畸形头，
        // 服务端直接 400。所以调用方只传不含逗号的头（当前只有 Cookie），
        // Referer/User-Agent 由 `referrer` / `user-agent` 专用选项承担。
        let value = headers.map { "\($0.key): \($0.value)" }.joined(separator: ",")
        // **必须用 property 而不是 option**：`mpv_set_option_string` 只在
        // `mpv_initialize` 之前有效，初始化之后调用会直接失败（这就是第一版
        // 里"附加了 Cookie 却仍然 403"的原因）。`http-header-fields` 是
        // per-file 属性，播放中也能设，对下一次 `loadfile` 生效。
        let status = mpv_set_property_string(handle, "http-header-fields", value)
        // 落到文件日志里（NSLog 我在这台机器上读不稳定）。
        // 只记长度，不记内容：Cookie 属于凭据，不该落盘。
        MPVLogSink.write("[headers] -> \(status) 头数=\(headers.count) 长=\(value.count)")
        if ProcessInfo.processInfo.environment["SWIFTLILI_DUMP_HEADERS"] != nil {
            MPVLogSink.write("[headers-full] \(value)")
        }
    }

    /// 等待"当前这一次装载"的结果。由 `load(videoURLs:...)` 的重试循环调用。
    func awaitCurrentLoad() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if let existing = pendingLoadContinuation {
                // 上一次的等待还没兑现（理论上不该发生）：先让它失败，避免悬挂。
                pendingLoadContinuation = nil
                existing.resume(returning: false)
            }
            pendingLoadContinuation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                self?.finishPendingLoad(success: false)
            }
        }
    }

    private func finishPendingLoad(success: Bool) {
        guard let continuation = pendingLoadContinuation else { return }
        pendingLoadContinuation = nil
        continuation.resume(returning: success)
    }

    /// 记录要挂的音轨地址。**这里不立刻挂** —— 文件还没加载完时 `audio-add`
    /// 必定报 "error running command"，而 `didAttachAudio` 会被提前置真，
    /// 导致后续正确的时机也不再尝试。统一由 `FILE_LOADED` 事件触发挂载。
    func setAudioURL(_ url: String?) {
        pendingAudioURL = url
    }

    func play() {
        guard let handle else { return }
        observedPaused = false
        setProperty("pause", "no", on: handle)
    }

    func pause() {
        guard let handle else { return }
        observedPaused = true
        setProperty("pause", "yes", on: handle)
    }

    /// 显式设置暂停状态（`pause` 属性跨媒体保留，加载新文件时必须明确指定）。
    func setPaused(_ paused: Bool) {
        guard let handle else { return }
        observedPaused = paused
        setProperty("pause", paused ? "yes" : "no", on: handle)
    }

    func togglePause() {
        guard let handle else { return }
        observedPaused.toggle()
        setProperty("pause", observedPaused ? "yes" : "no", on: handle)
    }

    var isPaused: Bool { observedPaused }

    /// 设定倍速。**这是换到 mpv 的核心收益**：mpv 原生处理音调补偿，
    /// 不需要任何"先还倍速再 seek"之类的规避动作。
    func setRate(_ rate: Double) {
        setProperty("speed", String(rate))
    }

    var rate: Double {
        guard let handle else { return 1 }
        var value: Double = 1
        mpv_get_property(handle, "speed", MPV_FORMAT_DOUBLE, &value)
        return value
    }

    func seek(to seconds: Double) {
        guard let handle else { return }
        command(["seek", String(format: "%.3f", seconds), "absolute+exact"], on: handle)
    }

    func seek(by delta: Double) {
        guard let handle else { return }
        command(["seek", String(format: "%.3f", delta), "relative+exact"], on: handle)
    }

    func setVolume(_ volume: Int) {
        setProperty("volume", String(min(100, max(0, volume))))
    }

    func setMuted(_ muted: Bool) {
        setProperty("mute", muted ? "yes" : "no")
    }

    func stop() {
        guard let handle else { return }
        NSLog("[swiftlili-mpv] stop() 被调用（会中断正在加载的流）")
        command(["stop"], on: handle)
        state = .idle
        currentTime = 0
        duration = 0
        observedTime = 0
        observedDuration = 0
        observedEOF = false
    }

    func shutdown() {
        NSLog("[swiftlili-mpv] shutdown() 被调用")
        eventTimer?.invalidate()
        eventTimer = nil
        renderBridge.detach()
        if let renderContext { mpv_render_context_free(renderContext); self.renderContext = nil }
        if let handle { mpv_terminate_destroy(handle); self.handle = nil }
        state = .idle
    }

    // MARK: - 软件渲染

    /// 渲染一帧到内部缓冲。返回是否真的产生了新帧。
    /// 软件渲染的像素上限（宽）。
    ///
    /// 为什么要有：软件渲染的色彩转换与缩放全在 CPU 单线程做，**渲染目标越大越贵**。
    /// 实测数据（1080p 源、视图约 2000×1200）：
    /// - 渲染到 2000×1200：单核约 **145~170%**
    /// - 渲染到 1280×720：单核约 **135~211%**（差别不大 —— 说明瓶颈不只在像素数，
    ///   还在于 mpv 每帧都要把 1080p **缩放**到目标尺寸，缩放本身就很贵）
    /// - 再压到 960×540 并配合 30fps 渲染节流，才是明显可见的下降
    ///
    /// 结论：软件渲染的**缩放**是主要成本，压尺寸只能缓解。根治要回到 GPU 渲染。
    ///
    /// 这是权衡不是最优：真正的解法是回到 GPU 渲染（Metal/GL）。
    /// 当前取"先让机器不烫、画面够看"。
    static let maximumRenderWidth = 960

    @discardableResult
    func renderFrame(width: Int, height: Int) -> Bool {
        guard let renderContext, width > 0, height > 0 else { return false }
        // 按上限等比缩减渲染尺寸。
        var width = width
        var height = height
        if width > Self.maximumRenderWidth {
            let scale = Double(Self.maximumRenderWidth) / Double(width)
            width = Self.maximumRenderWidth
            height = max(1, Int(Double(height) * scale))
        }
        guard mpv_render_context_update(renderContext) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else {
            return false
        }
        ensureFrameBuffer(width: width, height: height)
        guard let frameBuffer else { return false }
        var size: [Int32] = [Int32(width), Int32(height)]
        var stride = Int64(width * 4)
        var params: [mpv_render_param] = [
            mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(&size)),
            mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(pixelFormat)),
            mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(&stride)),
            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: frameBuffer),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
        ]
        // 记录 mpv 实际写回的 stride：它不保证等于当前宽×4，
        // 如果视图按自己的算法解读这块内存，画面就会错行（花屏）。
        lastStride = Int(stride)
        let status = mpv_render_context_render(renderContext, &params)
        lastStride = Int(stride)
        if status < 0 {
            log("渲染失败: \(errorText(status))")
            return false
        }
        if renderCount == 120 {
            MPVLogSink.write("[render] 请求=\(width)x\(height) 缓冲属性=\(pixelWidth)x\(pixelHeight) mpvStride=\(lastStride) 期望Stride=\(width * 4) 缓冲容量=\(frameBufferCapacity)")
        }
        renderCount += 1
        // 轻量健康检查：把中心区亮度写进可选日志，便于日后核对"是不是黑屏"。
        // 这里**不做**"撕裂指标"之类的自造量化 —— 实测那种指标会误判
        // （自然画面的水平边缘同样让相邻行差很大），需要判断画面时
        // 应当直接导出帧缓冲看（见 git 历史里的排查记录）。
        if renderCount % 300 == 0 {
            let bytes = frameBuffer.assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = width * 4
            var sum = 0
            let side = 16
            for row in 0..<side {
                let y = height / 2 + row - side / 2
                for col in 0..<side {
                    let x = width / 2 + col - side / 2
                    let offset = y * bytesPerRow + x * 4
                    sum += Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])
                }
            }
            let avg = sum / (side * side * 3)
            MPVLogSink.write("[render] 第 \(renderCount) 帧 中心亮度=\(avg)/255 \(avg > 8 ? "（有画面）" : "（黑屏）")")
        }
        return true
    }

    private func ensureFrameBuffer(width: Int, height: Int) {
        let needed = width * height * 4
        if frameBuffer == nil || frameBufferCapacity < needed || pixelWidth != width || pixelHeight != height {
            frameBuffer?.deallocate()
            frameBuffer = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: 64)
            frameBufferCapacity = needed
            pixelWidth = width
            pixelHeight = height
        }
    }

    // MARK: - 事件泵

    /// 当前视频的解码 / 渲染参数（只用于全屏黑匣子日志）。
    func debugVideoInfo() -> String {
        guard let handle else { return "无 mpv 句柄" }
        func prop(_ name: String) -> String {
            guard let c = mpv_get_property_string(handle, name) else { return "-" }
            defer { mpv_free(c) }
            return String(cString: c)
        }
        return "解码=\(prop("hwdec-current")) 编码=\(prop("video-codec")) 尺寸=\(prop("video-params/w"))x\(prop("video-params/h")) 像素格式=\(prop("video-params/pixelformat")) 帧率=\(prop("container-fps")) 色彩=\(prop("video-params/colormatrix"))/\(prop("video-params/gamma")) 旋转=\(prop("video-params/rotate"))"
    }

    private func startEventPump() {
        guard eventTimer == nil else { return }
        // 25Hz：位置对外本来就只以 10Hz 发布（见 `MPVPlaybackController.applyProgress`），
        // 弹幕分段、心跳、播完判定要的精度 40ms 绰绰有余。
        // 原来是 100Hz，而每次 `mpv_get_property` 都要拿 mpv 核心的锁（实测滚动时这一项占主线程约 18%，
        // 其中一半是在等锁）。
        let timer = Timer(timeInterval: 1.0 / 25.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drainEvents() }
        }
        RunLoop.main.add(timer, forMode: .common)
        eventTimer = timer
    }

    private func drainEvents() {
        guard let handle else { return }
        // **播完的判定不能用 `MPV_EVENT_END_FILE`。**
        //
        // 我们给 mpv 设了 `keep-open=yes`（播完停在最后一帧、不关闭文件），
        // 而这正是它的语义：EOF 时**不发 END_FILE**。于是"播完"永远检测不到，
        // 连播与"播完暂停"都无从触发 —— 实测视频走到 64.41/64.4 秒后毫无动静。
        // 正确做法是轮询 mpv 的 `eof-reached` 属性（keep-open 下它在 EOF 置真）。
        //
        // **但不能无条件采信**：`eof-reached` 在 EOF 置真后会**一直保持为真**，
        // 直到新文件真正开始播放。若不设防，自动连播换到下一集后，新一集会在
        // 下一次轮询里被立刻判成"播完"→ 暂停 → 连播链断掉。
        // 因此只有"当前这个文件确实加载完成过"时才看这个属性。
        if hasLoadedCurrentFile, state != .ended {
            if observedEOF {
                MPVLogSink.write("[eof] eof-reached=true，判定为播完")
                state = .ended
            }
        }
        // **每次事件泵都刷一次播放位置。**
        // 之前漏了这一步：`refreshProgress()` 写了却没人调用，于是 `timeSeconds`
        // 永远是 0 —— 表现为"进度条一直显示 0:00"，并且连带影响心跳上报与弹幕分段。
        defer { refreshProgress() }
        while true {
            guard let event = mpv_wait_event(handle, 0) else { return }
            switch event.pointee.event_id {
            case MPV_EVENT_NONE:
                // **必须是 `return`，不能写 `break`。**
                //
                // Swift 的 `break` 只跳出 `switch`，**不跳出外层 `while`**。
                // 一旦写成 `break`：没有事件 → 回到 while 顶部 → 再问一次 →
                // 又是 NONE → **无限空转**。这个 `drainEvents()` 由 100Hz 定时器
                // 驱动，于是每次 tick 都在里面烧掉整个 tick —— 实测进程常驻
                // **单核 60~90%**，是"播放视频时温度特别高"的主因之一。
                //
                // 因为每次循环极短，`sample` 抓出来会显示"所有线程空闲"，
                // 与 `top` 显示的 80% CPU 自相矛盾 —— 这个矛盾本身就是线索。
                // NONE 的语义是"当前没有更多事件"，直接结束这一轮即可。
                return
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let raw = event.pointee.data else { break }
                let prop = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
                // 没有媒体时 time-pos / duration 变成"不可用"（格式 NONE）：缓存归零，别留着上一个视频的值。
                guard prop.format != MPV_FORMAT_NONE, let value = prop.data else {
                    switch String(cString: prop.name) {
                    case "time-pos": observedTime = 0
                    case "duration": observedDuration = 0
                    case "eof-reached": observedEOF = false
                    default: break
                    }
                    break
                }
                switch String(cString: prop.name) {
                case "time-pos": observedTime = value.load(as: Double.self)
                case "duration": observedDuration = value.load(as: Double.self)
                case "pause": observedPaused = value.load(as: Int32.self) != 0
                case "eof-reached": observedEOF = value.load(as: Int32.self) != 0
                default: break
                }
            case MPV_EVENT_FILE_LOADED:
                observedEOF = false
                isLoadingNewFile = false
                hasLoadedCurrentFile = true
                finishPendingLoad(success: true)
                MPVLogSink.write("[audio] FILE_LOADED，待挂音轨=\(pendingAudioURL == nil ? "无" : "有") 已挂=\(didAttachAudio)")
                attachPendingAudioIfNeeded()
                refreshDuration()
                state = .playing
            case MPV_EVENT_PLAYBACK_RESTART:
                if state != .playing { state = .playing }
            case MPV_EVENT_END_FILE:
                // **必须区分结束原因**。
                //
                // `loadfile replace` 替换媒体时，libmpv 会为**被替换掉的旧媒体**发一条
                // END_FILE，其 reason 是 `.stop`（用户/程序主动停）而不是 `.eof`。
                // 早先版本把任何 END_FILE 都当成"这一集播完了"，于是**每次换视频都会
                // 误触发一次"已播放完"**，还会连带触发自动连播跳到队列最后一集。
                guard let data = event.pointee.data else {
                    state = .idle
                    continue
                }
                let info = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                // 这些常量在 Swift 里是**整数**（C 枚举未作为 Swift enum 导入），
                // 按数值判断：EOF=0、STOP=2、QUIT=3、ERROR=4、REDIRECT=5。
                let reason = Int32(info.reason.rawValue)
                switch reason {
                case 0:   // MPV_END_FILE_REASON_EOF
                    // 真正播到结尾。
                    state = .ended
                case 4:   // MPV_END_FILE_REASON_ERROR
                    state = .failed("播放失败（error=\(info.error)）")
                    finishPendingLoad(success: false)
                case 2, 3, 5:  // STOP / QUIT / REDIRECT
                    // 主动停止、退出、重定向：**不是**"播完"，不要上报结束。
                    if !isLoadingNewFile { state = .idle }
                default:
                    state = .idle
                }

            case MPV_EVENT_SHUTDOWN:
                state = .idle
            case MPV_EVENT_LOG_MESSAGE:
                if let data = event.pointee.data {
                    let message = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    let prefix = message.prefix.map { String(cString: $0) } ?? "?"
                    let text = message.text.map { String(cString: $0) } ?? ""
                    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty {
                        MPVLogSink.write("[\(prefix)] \(line)")
                        // mpv 自己的日志（含加载失败原因）也走 NSLog：
                        // 排查"文件加载失败"时这几行是唯一的直接证据。
                        NSLog("[swiftlili-mpv/%@] %@", prefix, line)
                        onLog?(line)
                    }
                }
            default:
                break
            }
        }
    }

    /// 每次事件泵都刷新位置/时长：读的是上面观察到的缓存值，**不向 mpv 发阻塞请求**。
    func refreshProgress() {
        if observedTime.isFinite { currentTime = max(0, observedTime) }
        if observedDuration.isFinite, observedDuration > 0 { duration = observedDuration }
        if state == .playing || state == .paused {
            state = isPaused ? .paused : .playing
        }
        onTimeChange?(currentTime, duration)
    }

    private func refreshDuration() {
        if observedDuration.isFinite, observedDuration > 0 { duration = observedDuration }
    }

    // MARK: - 小工具

    private func command(_ args: [String], on handle: OpaquePointer) {
        let status = rawCommand(args, on: handle)
        if status < 0 { log("命令 \(args.first ?? "?") 失败: \(errorText(status))") }
    }

    /// 执行 mpv 命令并返回状态码（不打印错误），供需要自行处理失败的调用方使用。
    ///
    /// 注意类型：`strdup` 返回 `UnsafeMutablePointer<CChar>?`，
    /// 直接 `map { strdup($0) }` 会被推断成 `[UnsafePointer<CChar>?]` 而编译不过。
    @discardableResult
    private func rawCommand(_ args: [String], on handle: OpaquePointer) -> Int32 {
        let cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        defer { for pointer in cStrings { free(pointer) } }
        var pointers: [UnsafePointer<CChar>?] = cStrings.map { $0.map { UnsafePointer($0) } }
        pointers.append(nil)
        return mpv_command(handle, &pointers)
    }

    private func setProperty(_ name: String, _ value: String, on handle: OpaquePointer? = nil) {
        guard let target = handle ?? self.handle else { return }
        let status = mpv_set_property_string(target, name, value)
        if status < 0 { log("设置 \(name)=\(value) 失败: \(errorText(status))") }
    }

    private func errorText(_ status: Int32) -> String {
        String(cString: mpv_error_string(status))
    }

    private func log(_ message: String) {
        // 同时走 NSLog：统一日志管道对 `log show` 偶尔会有延迟，
        // 但 NSLog 的输出一定会进系统日志，排查时更可靠。
        NSLog("[swiftlili-mpv] %@", message)
        PlaybackTrace.log("[mpv] \(message)")
        onLog?(message)
    }
}
