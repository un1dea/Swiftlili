import AppKit
import DanmakuKit
import SwiftUI
import SwiftliliKit

/// 滚动弹幕的 DanmakuKit 实现（最初版本使用的第三方库）。备用引擎：`DanmakuEngine=kit` 时启用，见 `DanmakuOverlay`。
/// 注意：和最初版本一致，不支持顶部 / 底部固定弹幕。
struct FlowingDanmakuKitOverlay: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: PlaybackController
    let isFullscreen: Bool
    /// 参与"是否需要重建"的签名判断：改了过滤条件必须立刻重排画面，
    /// 否则 count/firstID/lastID 都可能不变，覆层不会刷新。
    let filter: DanmakuFilterSettings
    var fontScale: Double = 1
    var area: Double = 0.72

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DanmakuView {
        let view = DanmakuView(frame: .zero)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.enableCellReusable = true
        view.trackHeight = 35
        view.displayArea = CGFloat(area)
        view.isOverlap = false
        view.enableTopDanmaku = true
        view.enableBottomDanmaku = true
        context.coordinator.update(
            view: view,
            messages: messages,
            controller: controller,
            isFullscreen: isFullscreen,
            filter: filter,
            fontScale: fontScale
        )
        return view
    }

    func updateNSView(_ nsView: DanmakuView, context: Context) {
        // 显示区域只在 makeNSView 里设过一次，之后改设置不生效；这里随设置更新（DanmakuKit 会重算轨道）。
        if nsView.displayArea != CGFloat(area) { nsView.displayArea = CGFloat(area) }
        context.coordinator.update(
            view: nsView,
            messages: messages,
            controller: controller,
            isFullscreen: isFullscreen,
            filter: filter,
            fontScale: fontScale
        )
    }

    static func dismantleNSView(_ nsView: DanmakuView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        /// 判定"覆层是否需要重建"的签名。
        ///
        /// **必须把过滤设置纳入进来**：改了屏蔽词/颜色/类型/档位之后，
        /// 弹幕条数、首尾 ID 都可能完全不变，光看 count/firstID/lastID
        /// 是不会重建画面的 —— 用户会以为设置没生效。
        private struct MessageSignature: Equatable {
            let count: Int
            let firstID: UInt64?
            let lastID: UInt64?
            let filter: DanmakuFilterSettings
        }

        private weak var view: DanmakuView?
        private weak var controller: PlaybackController?
        private var messages: [DanmakuMessage] = []
        private var signature = MessageSignature(count: 0, firstID: nil, lastID: nil, filter: DanmakuFilterSettings())
        private var timer: Timer?
        private var nextMessageIndex = 0
        private var lastPlaybackTime = 0.0
        private var lastSeekGeneration = -1
        private var lastPlaying = false
        private var lastOwnID: UInt64?
        private var pendingOwn: DanmakuMessage?
        private var lastSpeed: Float = 1
        private var danmakuFontSize: CGFloat = 0
        private var needsReset = true
        private var hasActivatedAtUsableSize = false
        private let travelTime = 11.0

        func update(
            view: DanmakuView,
            messages: [DanmakuMessage],
            controller: PlaybackController,
            isFullscreen: Bool,
            filter: DanmakuFilterSettings,
            fontScale: Double
        ) {
            self.view = view
            self.controller = controller

            let newSignature = MessageSignature(
                count: messages.count,
                firstID: messages.first?.id,
                lastID: messages.last?.id,
                filter: filter
            )
            if newSignature != signature {
                // 只是追加 / 插入了弹幕（自己刚发的、新加载的分段）：换数组、重算发射下标，屏幕上正在飘的不动；
                // 过滤条件变了、列表被清空或变短（换了视频）才整页重建。
                let softUpdate = signature.filter == filter
                    && !messages.isEmpty && messages.count >= self.messages.count
                signature = newSignature
                self.messages = messages
                if softUpdate && !needsReset {
                    nextMessageIndex = upperBound(for: lastPlaybackTime + 0.05)
                } else {
                    needsReset = true
                }
            }

            let requestedFontSize: CGFloat = (isFullscreen ? 28 : 20) * CGFloat(fontScale)
            if requestedFontSize != danmakuFontSize {
                let isChangingExistingLayout = danmakuFontSize > 0
                danmakuFontSize = requestedFontSize
                if isChangingExistingLayout { view.stop() }
                view.trackHeight = requestedFontSize + 15
                if isChangingExistingLayout {
                    view.play()
                    if !controller.isPlaying { view.pause() }
                }
                needsReset = true
            }

            if timer == nil { startTimer() }

            if view.status == .stop {
                view.play()
                if !controller.isPlaying { view.pause() }
            } else if lastPlaying != controller.isPlaying {
                controller.isPlaying ? view.play() : view.pause()
            }
            lastPlaying = controller.isPlaying

            if lastSeekGeneration != controller.playbackSeekGeneration {
                lastSeekGeneration = controller.playbackSeekGeneration
                needsReset = true
            }

            shootPendingOwn()
            performResetIfPossible()
        }

        /// 自己发的弹幕：临时打开"允许重叠"，轨道满了也一定显示（挑最空的轨道）；暂停中则等恢复播放。
        private func shootPendingOwn() {
            if let controller, let own = controller.ownDanmaku, own.id != lastOwnID {
                lastOwnID = own.id
                // 视图重建（进出全屏）时不要把很早以前发的再放一遍。
                if abs(controller.timeSeconds - own.time) < 3 { pendingOwn = own }
            }
            guard let own = pendingOwn, let view, view.status == .play, view.bounds.width > 0 else { return }
            pendingOwn = nil
            let wasOverlap = view.isOverlap
            view.isOverlap = true
            view.shoot(danmaku: SwiftliliDanmakuCellModel(
                message: own, displayTime: travelTime, fontSize: danmakuFontSize, isOwn: true))
            view.isOverlap = wasOverlap
        }

        func stop() {
            timer?.invalidate()
            timer = nil
            view?.stop()
            view = nil
            controller = nil
        }

        private func startTimer() {
            let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        @objc private func tick() {
            guard let view, let controller,
                  view.bounds.width > 0, view.bounds.height > 0 else { return }

            let isActive = controller.isPlaying

            // SwiftUI can create the representable at zero size. DanmakuKit
            // then has no tracks, but play() still changes its status to
            // `.play`; a later layout recalculates tracks without activating
            // them. Restart once after the first usable layout so the initial
            // rolling danmaku does not remain frozen until the user toggles it.
            if !hasActivatedAtUsableSize {
                hasActivatedAtUsableSize = true
                view.stop()
                view.play()
                if !controller.isPlaying { view.pause() }
                needsReset = true
            } else if isActive, view.status != .play {
                view.play()
            } else if !isActive, view.status == .play {
                view.pause()
            }

            applySpeedIfNeeded()
            shootPendingOwn()
            guard isActive else { return }
            performResetIfPossible()
            guard !needsReset else { return }

            let playbackTime = controller.timeSeconds
            guard playbackTime.isFinite else { return }
            let discontinuityThreshold = max(2.0, Double(controller.speed) * 1.5)
            if playbackTime < lastPlaybackTime - 0.25 || playbackTime > lastPlaybackTime + discontinuityThreshold {
                needsReset = true
                performResetIfPossible()
                return
            }

            while nextMessageIndex < messages.count,
                  messages[nextMessageIndex].time <= playbackTime + 0.05 {
                let message = messages[nextMessageIndex]
                if message.time > lastPlaybackTime - 0.1 {
                    view.shoot(danmaku: SwiftliliDanmakuCellModel(
                        message: message,
                        displayTime: travelTime,
                        fontSize: danmakuFontSize
                    ))
                }
                nextMessageIndex += 1
            }
            lastPlaybackTime = playbackTime
        }

        /// 倍速变化同步到弹幕（在 tick 中轮询：SwiftUI 在属性不变时会跳过 updateNSView）。
        private func applySpeedIfNeeded() {
            guard let view, let controller, lastSpeed != controller.speed else { return }
            lastSpeed = controller.speed
            view.playingSpeed = max(0.1, controller.speed)
            if !controller.isPlaying {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak view] in view?.pause() }
            }
        }

        private func performResetIfPossible() {
            guard needsReset, let view, let controller,
                  view.bounds.width > 0, view.bounds.height > 0 else { return }
            let playbackTime = max(0, controller.timeSeconds)
            guard playbackTime.isFinite else { return }

            view.clean()
            let end = upperBound(for: playbackTime)
            let start = upperBound(for: max(0, playbackTime - travelTime))
            let visibleStart = max(start, end - 30)
            if visibleStart < end {
                for index in visibleStart..<end {
                    let message = messages[index]
                    guard message.mode != 4, message.mode != 5 else { continue }   // 固定弹幕不做拖动后的补画
                    let progress = Float(min(1, max(0, (playbackTime - message.time) / travelTime)))
                    view.sync(
                        danmaku: SwiftliliDanmakuCellModel(
                            message: message,
                            displayTime: travelTime,
                            fontSize: danmakuFontSize
                        ),
                        at: progress
                    )
                }
            }
            nextMessageIndex = end
            lastPlaybackTime = playbackTime
            needsReset = false
        }

        private func upperBound(for time: TimeInterval) -> Int {
            var low = 0
            var high = messages.count
            while low < high {
                let middle = (low + high) / 2
                if messages[middle].time <= time { low = middle + 1 }
                else { high = middle }
            }
            return low
        }
    }
}

private final class SwiftliliDanmakuCellModel: DanmakuCellModel {
    let identifier: String
    let text: String
    let textColor: NSColor
    let font: NSFont
    let size: CGSize
    var track: UInt?
    let displayTime: Double
    let isOwn: Bool
    let type: DanmakuCellType
    var cellClass: DanmakuCell.Type { SwiftliliDanmakuCell.self }

    init(message: DanmakuMessage, displayTime: Double, fontSize: CGFloat, isOwn: Bool = false) {
        self.isOwn = isOwn
        // 4 = 底部、5 = 顶部（固定停留 4 秒），其余（1/2/3 滚动、6 逆向）都按滚动处理。
        type = message.mode == 5 ? .top : (message.mode == 4 ? .bottom : .floating)
        identifier = String(message.id)
        text = message.text
        font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        textColor = NSColor(
            red: CGFloat((message.color >> 16) & 255) / 255,
            green: CGFloat((message.color >> 8) & 255) / 255,
            blue: CGFloat(message.color & 255) / 255,
            alpha: 1
        )
        self.displayTime = (type == .floating) ? displayTime : 4
        let bounds = (message.text as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: font.pointSize + 16),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        size = CGSize(width: ceil(bounds.width) + 6 + (isOwn ? 16 : 0), height: ceil(bounds.height) + 6 + (isOwn ? 4 : 0))
    }

    func isEqual(to cellModel: DanmakuCellModel) -> Bool {
        identifier == cellModel.identifier
    }
}

private final class SwiftliliDanmakuCell: DanmakuCell {
    required init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        displayAsync = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func displaying(_ context: CGContext, _ size: CGSize, _ isCancelled: Bool) {
        guard !isCancelled, let model = model as? SwiftliliDanmakuCellModel else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let text = model.text as NSString
        var origin = CGPoint(x: 3, y: 3)
        if model.isOwn {
            // 自己发的：半透明黑底 + 白色圆角描边，一眼能看到。
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            NSColor.black.withAlphaComponent(0.45).setFill(); path.fill()
            NSColor.white.setStroke(); path.lineWidth = 1.5; path.stroke()
            origin = CGPoint(x: 11, y: 5)
        }
        text.draw(at: origin, withAttributes: [
            .font: model.font,
            .foregroundColor: model.textColor,
            .strokeColor: NSColor.black,
            .strokeWidth: 3
        ])
        text.draw(at: origin, withAttributes: [
            .font: model.font,
            .foregroundColor: model.textColor
        ])
    }
}
