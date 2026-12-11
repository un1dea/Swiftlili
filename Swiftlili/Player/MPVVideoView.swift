import AppKit
import CoreGraphics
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

/// **GPU 画布**：用 `NSOpenGLView` 让 mpv 直接渲染进视图的默认帧缓冲。
///
/// 为什么需要它：软件渲染每帧都要在 CPU 上做色彩转换 + 缩放，1080p 实测
/// **单核 145~182%**，是发热的主因。走 GL 后这些交给 GPU。
///
/// 注意：`fbo = 0` 指的是**当前 GL 上下文的默认帧缓冲**，即这个视图自己那块，
/// 所以不需要任何读回/拷贝。
final class MPVOpenGLVideoView: NSOpenGLView, MPVVideoSurface {
    private let player: MPVPlayerCore
    var onFrameRendered: (() -> Void)?
    private var glFrames = 0
    private var lastSize: (Int, Int) = (0, 0)

    init(player: MPVPlayerCore) {
        self.player = player
        // 3.2 Core Profile：mpv 的 GL 渲染后端要求核心 profile。
        let attributes: [NSOpenGLPixelFormatAttribute] = [
            UInt32(NSOpenGLPFAOpenGLProfile), UInt32(NSOpenGLProfileVersion3_2Core),
            UInt32(NSOpenGLPFAColorSize), 24,
            UInt32(NSOpenGLPFAAlphaSize), 8,
            UInt32(NSOpenGLPFADoubleBuffer),
            UInt32(NSOpenGLPFAAccelerated),
            0
        ]
        let format = NSOpenGLPixelFormat(attributes: attributes)
        super.init(frame: .zero, pixelFormat: format)!
        wantsBestResolutionOpenGLSurface = true
    }

    required init?(coder: NSCoder) { fatalError("不支持从 nib 加载") }

    override func prepareOpenGL() {
        super.prepareOpenGL()
        // 让 mpv 在 GL 上下文 current 的情况下完成初始化。
        openGLContext?.makeCurrentContext()
    }

    func renderTick() {
        guard let context = openGLContext else { return }
        context.makeCurrentContext()
        // 渲染目标用**后备像素**尺寸（Retina 下比 point 大），否则会糊。
        let backing = convertToBacking(bounds)
        let width = Int(backing.width.rounded())
        let height = Int(backing.height.rounded())
        guard width > 0, height > 0 else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        if player.renderGL(fbo: 0, width: width, height: height) {
            let t1 = CFAbsoluteTimeGetCurrent()
            context.flushBuffer()
            let t2 = CFAbsoluteTimeGetCurrent()
            onFrameRendered?()
            if FlightRecorder.isRecording {
                glFrames += 1
                let sizeChanged = (width, height) != lastSize
                lastSize = (width, height)
                // 尺寸变化、前 12 帧、以及任何一帧慢（渲染或 flushBuffer 超过 80ms）都记录。
                if sizeChanged || glFrames <= 12 || (t1 - t0) > 0.08 || (t2 - t1) > 0.08 {
                    FlightRecorder.log(String(format: "GL 帧#%d %dx%d render=%.0fms flush=%.0fms", glFrames, width, height, (t1 - t0) * 1000, (t2 - t1) * 1000))
                }
            } else { glFrames = 0 }
        }
    }

    override func reshape() {
        super.reshape()
        openGLContext?.update()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        openGLContext?.update()
        needsDisplay = true
    }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        renderTick()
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
