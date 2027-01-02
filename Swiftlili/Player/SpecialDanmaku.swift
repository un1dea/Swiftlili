import SwiftUI
import AppKit
import SwiftliliKit

/// 高级弹幕（mode 7）的画布。摆放和绘制都在共享包的 `SpecialDanmakuStage`，这里只负责推进时间和拖动进度后的等待。
@MainActor
final class SpecialDanmakuView: NSView {
    weak var controller: PlaybackController?
    var isFullscreen = false
    /// 作者可以把字放到画面边角。只有真有高级弹幕时才裁圆角。
    var cornerRadius: CGFloat = 0
    var opacity: Float = 1 { didSet { stage?.opacity = opacity } }
    private var signature: (count: Int, first: UInt64?, last: UInt64?) = (0, nil, nil)
    private var stage: SpecialDanmakuStage?
    /// 拖动进度条后，等视频恢复播放再过这么久才重新渲染高级弹幕。
    private static let resumeDelay: TimeInterval = 0.5
    private var suppressed = false
    private var resumeAt: Date?
    private var lastSeek: Int?
    private var stopTicker: (() -> Void)?
    private var setFrameRate: ((Bool) -> Void)?
    private var wasMoving = false

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func setMessages(_ messages: [DanmakuMessage]) {
        let new = (messages.count, messages.first?.id, messages.last?.id)
        guard new != signature else { return }
        signature = new
        if stage == nil, !messages.isEmpty, let layer {
            stage = SpecialDanmakuStage(host: layer, contentsScale: window?.backingScaleFactor ?? 2)
            stage?.opacity = opacity
        }
        layer?.cornerRadius = messages.isEmpty ? 0 : cornerRadius
        layer?.cornerCurve = .continuous
        stage?.setMessages(messages) { [weak self] in self?.startTicking() }
        if messages.isEmpty { stopTicking() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopTicking()
        startTicking()
        if window != nil { controller?.specialDanmakuViews.add(self) } else { controller?.specialDanmakuViews.remove(self) }
    }

    /// 全屏过渡要露出这块画布之前看它摆好没有。拖动后正等着重新出现的，本来就没有弹幕。
    var isSettled: Bool { suppressed || stage?.isSettled(in: bounds) ?? true }

    func makeFlight(to size: CGSize) -> SpecialDanmakuFlight? {
        guard let controller, !suppressed else { return nil }
        return stage?.makeFlight(to: size, at: controller.danmakuTime,
                                 rate: controller.isDanmakuAdvancing ? max(0.1, Double(controller.danmakuRate)) : 0)
    }

    /// 没有高级弹幕的视频不用推进。
    private func startTicking() {
        guard stopTicker == nil, window != nil, let stage, !stage.isEmpty else { return }
        if #available(macOS 14, *) {
            let link = displayLink(target: self, selector: #selector(tick))
            setFrameRate = { moving in
                link.preferredFrameRateRange = moving ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                                                      : CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            }
            setFrameRate?(false)
            link.add(to: .main, forMode: .common)
            stopTicker = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            stopTicker = { timer.invalidate() }
        }
        wasMoving = false
    }

    private func stopTicking() {
        stopTicker?()
        stopTicker = nil
        setFrameRate = nil
    }

    @objc private func tick() {
        guard let controller, let stage else { return }
        let seek = controller.playbackSeekGeneration
        if seek != lastSeek {
            if lastSeek != nil { suppressed = true; stage.clear() }
            lastSeek = seek; resumeAt = nil
        }
        if suppressed {
            // 拖动后：先清空；视频真正恢复播放（缓冲结束）后再等 500ms 才重新显示。中途又暂停 / 缓冲就重新计时。
            guard controller.isPlaying else { resumeAt = nil; return }
            if resumeAt == nil { resumeAt = Date().addingTimeInterval(Self.resumeDelay) }
            guard let at = resumeAt, Date() >= at else { return }
            suppressed = false; resumeAt = nil
        }
        stage.update(at: controller.danmakuTime, bounds: bounds)
        let moving = stage.isMoving && controller.isPlaying
        if moving != wasMoving { wasMoving = moving; setFrameRate?(moving) }
    }
}

struct SpecialDanmaku: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: PlaybackController
    let isFullscreen: Bool
    let opacity: Double
    @Environment(\.stageCorners) private var corners

    func makeNSView(context: Context) -> SpecialDanmakuView {
        let view = SpecialDanmakuView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SpecialDanmakuView, context: Context) {
        view.controller = controller
        view.isFullscreen = isFullscreen
        view.cornerRadius = corners.radius
        view.opacity = Float(opacity)
        view.setMessages(messages)
    }
}
