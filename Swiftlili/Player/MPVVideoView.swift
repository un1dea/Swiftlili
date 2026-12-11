import AppKit
import CoreGraphics
import OpenGL
import OpenGL.GL3
import QuartzCore
import MpvRender

/// 显示 mpv 软件渲染输出的视图。
///
/// `MPVPlayerCore.renderFrame(width:height:)` 把一帧渲染进它自己的 BGRA 缓冲，
/// 这里把那块内存包成 `CGImage` 画出来。**没有任何 OpenGL 依赖** —— 这是刻意的：
/// 用 `MPV_RENDER_API_TYPE_OPENGL` 的两版都黑屏（GL 上下文与 AppKit 显示链不可靠），
/// 而软件渲染出帧稳定、可验证（直接从缓冲读像素就能判定有没有画面）。
/// 画面画布的公共接口。
///
/// 有两个实现：`MPVOpenGLVideoView`（GPU，首选）与 `MPVSoftwareVideoView`（CPU，保底）。
/// 宿主视图与控制器只依赖这个协议，换后端不影响挂载/滚动转发那套结构。
protocol MPVVideoSurface: NSView {
    var onFrameRendered: (() -> Void)? { get set }
    func renderTick()
}

/// **GPU 画布**：`CAOpenGLLayer` 承载的视图，由 Core Animation 的渲染线程驱动绘制和提交。
///
/// 为什么不再用 `NSOpenGLView`：它在**主线程**同步 `flushBuffer`，而系统在 `NSCGLSurface synchronize →
/// NSWaitUntilHostTime` 里会等一个显示同步时间点；全屏 Space 切换之后个别视频上这个时间点永远不来，
/// 主线程就永久停在那里（实测采样证据），整个 App 冻住，用户只能重启。
/// 现在绘制和提交都在 CA 自己的线程里：就算显示同步卡住，也只卡那一条后台线程，界面不受影响。
final class MPVOpenGLVideoView: NSView, MPVVideoSurface {
    private let glLayer: MPVGLLayer
    var onFrameRendered: (() -> Void)? {
        get { glLayer.onFrame }
        set { glLayer.onFrame = newValue }
    }

    init(player: MPVPlayerCore) {
        glLayer = MPVGLLayer(bridge: player.renderBridge)
        super.init(frame: .zero)
        wantsLayer = true
        layer = glLayer
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 加载") }

    /// mpv 创建渲染上下文前，要让这个视图的 GL 上下文成为当前上下文。
    func makeRenderContextCurrent() { glLayer.makeContextCurrent() }

    /// 控制器的 30Hz 定时器会调它；画面现在由 Core Animation 驱动，这里不再需要做任何事。
    func renderTick() {}

    override var isOpaque: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        glLayer.contentsScale = window?.backingScaleFactor ?? 2
        glLayer.requestRedraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        glLayer.requestRedraw()          // 尺寸变了：即使没有新画面也要按新尺寸重画一帧
    }
}

final class MPVGLLayer: CAOpenGLLayer, @unchecked Sendable {
    private let bridge: MPVRenderBridge
    private var cglContext: CGLContextObj?
    private var cglPixelFormat: CGLPixelFormatObj?
    var onFrame: (() -> Void)?
    private var glFrames = 0
    private var lastSize: (Int, Int) = (0, 0)

    init(bridge: MPVRenderBridge) {
        self.bridge = bridge
        super.init()
        isAsynchronous = true            // 由 Core Animation 按显示节奏询问"要不要画"，不在主线程画
        isOpaque = true
        backgroundColor = NSColor.black.cgColor
        contentsGravity = .resize
        setupContext()
    }

    /// CA 在创建 presentation 副本时会调这个。
    override init(layer: Any) {
        let other = layer as! MPVGLLayer
        bridge = other.bridge
        super.init(layer: layer)
        cglContext = other.cglContext; cglPixelFormat = other.cglPixelFormat
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupContext() {
        // 3.2 Core Profile：mpv 的 GL 渲染后端要求核心 profile。
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
            kCGLPFAAccelerated, kCGLPFADoubleBuffer,
            kCGLPFAColorSize, CGLPixelFormatAttribute(24), kCGLPFAAlphaSize, CGLPixelFormatAttribute(8),
            CGLPixelFormatAttribute(0)
        ]
        var pf: CGLPixelFormatObj?
        var count: GLint = 0
        CGLChoosePixelFormat(attrs, &pf, &count)
        guard let pf else { return }
        var ctx: CGLContextObj?
        CGLCreateContext(pf, nil, &ctx)
        cglPixelFormat = pf
        cglContext = ctx
    }

    func makeContextCurrent() { if let cglContext { CGLSetCurrentContext(cglContext) } }

    func requestRedraw() { bridge.markNeedsFrame() }

    // MARK: CAOpenGLLayer

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        if let cglPixelFormat { return CGLRetainPixelFormat(cglPixelFormat) }
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        if let cglContext { return CGLRetainContext(cglContext) }
        return super.copyCGLContext(forPixelFormat: pf)
    }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        bridge.wantsFrame
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
        let width = Int((bounds.width * contentsScale).rounded())
        let height = Int((bounds.height * contentsScale).rounded())
        let t0 = CFAbsoluteTimeGetCurrent()
        let ok = bridge.render(fbo: fbo, width: width, height: height)
        let t1 = CFAbsoluteTimeGetCurrent()
        super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)   // glFlush，提交给 CA
        let t2 = CFAbsoluteTimeGetCurrent()
        guard ok else { return }
        if let onFrame { DispatchQueue.main.async(execute: onFrame) }
        if FlightRecorder.isRecording {
            glFrames += 1
            let sizeChanged = (width, height) != lastSize
            lastSize = (width, height)
            if sizeChanged || glFrames <= 12 || (t1 - t0) > 0.08 || (t2 - t1) > 0.08 {
                FlightRecorder.log(String(format: "GL 帧#%d %dx%d render=%.0fms flush=%.0fms（CA 渲染线程）", glFrames, width, height, (t1 - t0) * 1000, (t2 - t1) * 1000))
            }
        } else { glFrames = 0 }
    }
}

final class MPVSoftwareVideoView: NSView, MPVVideoSurface {
    /// 画面变化时回调，让上层知道需要重绘。
    var onFrameRendered: (() -> Void)?

    private var image: CGImage?
    private let player: MPVPlayerCore
    /// 保留最近一帧的快照，避免 `Data` 在绘制前被释放（CGImage 会 retain provider，
    /// 但显式持有更直观，也便于排查）。
    private var lastSnapshot: Data?

    init(player: MPVPlayerCore) {
        self.player = player
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var isFlipped: Bool { true }

    /// 由渲染定时器调用：向播放器要一帧，拿到就重绘。
    func renderTick() {
        let scale = window?.backingScaleFactor ?? 1
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0 else { return }
        guard player.renderFrame(width: width, height: height) else { return }
        makeImage(width: width, height: height)
        needsDisplay = true
        onFrameRendered?()
    }

    private func makeImage(width: Int, height: Int) {
        // **宽度以播放器实际渲染的为准**，不要用视图自己算的那个：
        // 播放器会对渲染尺寸设上限（见 MPVPlayerCore.maximumRenderWidth），
        // 两者不一致时按视图算的宽去解读缓冲就会整屏错行。
        let width = player.pixelWidth
        let height = player.pixelHeight
        guard let buffer = player.frameBuffer, width > 0, height > 0 else { return }
        let byteCount = width * height * 4
        // **必须先拷一份快照**，不能让 `CGDataProvider` 直接指向 mpv 的渲染缓冲。
        //
        // 这是实测崩过的：mpv 的 vo 线程会持续往同一块内存写下一帧，而 CGImage
        // 在被绘制前一直引用那块内存 —— 一边读一边写，最后崩在
        // `makeImage` 里（崩溃报告栈：vo_thread → flip_page → makeImage）。
        // 拷贝的代价是每帧多一次 memcpy，换来的是没有竞态。
        let snapshot = Data(bytes: buffer, count: byteCount)
        lastSnapshot = snapshot
        guard let provider = CGDataProvider(data: snapshot as CFData) else { return }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
        // 让 CGImage 持有快照（provider 内部已 retain），视图侧不再引用播放器内存。
        image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(bounds)
        guard let image else { return }
        // 最近邻之外的插值交给系统；这里保持画面铺满，比例由上层视图控制。
        context.interpolationQuality = .medium
        // 必须翻转：mpv 软件渲染的 `bgra` 缓冲**第 0 行是画面顶部**（自上而下），
        // 而 `CGContext.draw` 按**左下角为原点**摆图，直接画会上下颠倒
        // （POC 实测截图：bilibili 水印跑到了左下角）。
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // 尺寸变了要重绘一帧，否则会留下上一尺寸的画面。
        // （`reshape()` 是 NSOpenGLView 的方法，普通 NSView 没有。）
        renderTick()
    }
}
