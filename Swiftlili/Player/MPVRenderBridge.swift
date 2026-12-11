import Foundation
import MpvRender

/// mpv 渲染上下文的**线程无关**句柄。
///
/// `MPVPlayerCore` 是 `@MainActor`，但画面是在 Core Animation 的渲染线程里画的（`MPVGLLayer`），
/// 所以真正调用 `mpv_render_context_*` 的这部分单独拿出来，不绑定主线程：
/// - 渲染线程：`update()` / `render(...)`；
/// - 任意线程：mpv 有新画面时的回调 `markNeedsFrame()`（只翻一个原子标志）。
final class MPVRenderBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var frameWanted = true
    private var frames = 0

    /// 渲染上下文创建好之后由核心设置（主线程），并注册"有新画面"回调。
    func attach(_ context: OpaquePointer) {
        lock.lock(); self.context = context; lock.unlock()
        let unmanaged = Unmanaged.passUnretained(self).toOpaque()
        mpv_render_context_set_update_callback(context, { raw in
            guard let raw else { return }
            Unmanaged<MPVRenderBridge>.fromOpaque(raw).takeUnretainedValue().markNeedsFrame()
        }, unmanaged)
    }

    /// 释放前必须先摘掉回调，否则 mpv 线程可能在对象销毁后回调。
    func detach() {
        lock.lock(); let c = context; context = nil; lock.unlock()
        if let c { mpv_render_context_set_update_callback(c, nil, nil) }
    }

    func markNeedsFrame() { lock.lock(); frameWanted = true; lock.unlock() }

    /// CA 问"现在要不要画一帧"：mpv 说有新画面，或者尺寸变了需要重画。
    var wantsFrame: Bool { lock.lock(); defer { lock.unlock() }; return frameWanted && context != nil }

    /// 渲染到当前绑定的 framebuffer。只能在 GL 上下文 current 的渲染线程里调用。
    @discardableResult
    func render(fbo: Int32, width: Int, height: Int) -> Bool {
        lock.lock()
        let c = context
        frameWanted = false
        lock.unlock()
        guard let c, width > 0, height > 0 else { return false }
        _ = mpv_render_context_update(c)          // 必须先消费更新标志；即使没有新画面也重画上一帧（尺寸变化时需要）
        var fboInfo = mpv_opengl_fbo(fbo: fbo, w: Int32(width), h: Int32(height), internal_format: 0)
        var flip: Int32 = 1
        var params: [mpv_render_param] = [
            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: UnsafeMutableRawPointer(&fboInfo)),
            mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: UnsafeMutableRawPointer(&flip)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
        ]
        let ok = mpv_render_context_render(c, &params) >= 0
        if ok { frames += 1 }
        return ok
    }
}
