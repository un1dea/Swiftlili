import SwiftUI
import AppKit
import DanmakuKit

/// 过滤结果缓存：签名（条数、首尾 ID、过滤设置）没变就直接返回上次的结果。
///
/// 是引用类型、不是 `@Published`：在 body 里读写它不会触发界面刷新。
final class DanmakuFilterCache {
    private struct Signature: Equatable {
        let count: Int
        let firstID: UInt64?
        let lastID: UInt64?
        let filter: DanmakuFilterSettings
    }

    private var signature: Signature?
    private var result: [DanmakuMessage] = []

    func messages(from messages: [DanmakuMessage], filter: DanmakuFilterSettings) -> [DanmakuMessage] {
        let current = Signature(
            count: messages.count,
            firstID: messages.first?.id,
            lastID: messages.last?.id,
            filter: filter
        )
        if current == signature { return result }
        result = DanmakuFilter.apply(filter, to: messages)
        signature = current
        return result
    }
}

struct DanmakuOverlay: View {
    let messages: [DanmakuMessage]
    @ObservedObject var controller: MPVPlaybackController
    @EnvironmentObject private var settings: SettingsStore

    /// 过滤结果的缓存。过滤要逐条判断屏蔽词、类型、权重，还要做密度抽稀，弹幕多的视频有几千到几万条；
    /// 而结果只在"弹幕数据变了"或"过滤设置变了"时才会变，不该每次 body 重算都做一遍。
    @State private var filterCache = DanmakuFilterCache()

    /// 过滤后的弹幕。**过滤就放在这里** —— 它是"流动弹幕"和"简洁弹幕"两种模式的
    /// 共同上游，所以简洁模式同样受过滤设置影响，但它的呈现方式一点没动。
    private func visibleMessages(filter: DanmakuFilterSettings) -> [DanmakuMessage] {
        filterCache.messages(from: messages, filter: filter)
    }

    var body: some View {
        Group {
            if controller.danmakuEnabled && controller.flowingDanmaku { flowingOverlay }
            else if controller.danmakuEnabled { staticOverlay }
        }
        .allowsHitTesting(false)
    }

    private var staticOverlay: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let time = controller.timeSeconds
            let current = visibleMessages(filter: settings.danmakuFilter)
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(Array(current.filter { $0.time <= time && $0.time > time - 4 }.prefix(6).enumerated()), id: \.element.id) { _, message in
                    Text(message.text)
                        .font(.system(size: controller.isVideoFullscreen ? 20 : 14, weight: .medium))
                        .foregroundStyle(color(message.color))
                        .shadow(color: .black, radius: 0, x: -1, y: 0)
                        .shadow(color: .black, radius: 0, x: 1, y: 0)
                        .shadow(color: .black, radius: 0, x: 0, y: -1)
                        .shadow(color: .black, radius: 0, x: 0, y: 1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(12)
        }
    }

    private var flowingOverlay: some View {
        let filter = settings.danmakuFilter
        return FlowingDanmakuKitOverlay(
            messages: visibleMessages(filter: filter),
            controller: controller,
            isFullscreen: controller.isVideoFullscreen,
            filter: filter
        )
            // DanmakuKit calculates its tracks when the backing NSView starts.
            // Recreate that view as the player enters or exits fullscreen so
            // the new font and track height apply immediately without a seek.
            .id(controller.isVideoFullscreen)
            .clipped()
    }

    private func color(_ value: UInt32) -> Color { Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255) }
}

private struct FlowingDanmakuKitOverlay: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: MPVPlaybackController
    let isFullscreen: Bool
    /// 参与"是否需要重建"的签名判断：改了过滤条件必须立刻重排画面，
    /// 否则 count/firstID/lastID 都可能不变，覆层不会刷新。
    let filter: DanmakuFilterSettings

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DanmakuView {
        let view = DanmakuView(frame: .zero)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.enableCellReusable = true
        view.trackHeight = 35
        view.displayArea = 0.72
        view.isOverlap = false
        view.enableTopDanmaku = false
        view.enableBottomDanmaku = false
        context.coordinator.update(
            view: view,
            messages: messages,
            controller: controller,
            isFullscreen: isFullscreen,
            filter: filter
        )
        return view
    }

    func updateNSView(_ nsView: DanmakuView, context: Context) {
        context.coordinator.update(
            view: nsView,
            messages: messages,
            controller: controller,
            isFullscreen: isFullscreen,
            filter: filter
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
        private weak var controller: MPVPlaybackController?
        private var messages: [DanmakuMessage] = []
        private var signature = MessageSignature(count: 0, firstID: nil, lastID: nil, filter: DanmakuFilterSettings())
        private var timer: Timer?
        private var nextMessageIndex = 0
        private var lastPlaybackTime = 0.0
        private var lastSeekGeneration = -1
        private var lastPlaying = false
        private var lastSpeed: Float = 1
        private var danmakuFontSize: CGFloat = 0
        private var needsReset = true
        private var hasActivatedAtUsableSize = false
        private let travelTime = 11.0

        func update(
            view: DanmakuView,
            messages: [DanmakuMessage],
            controller: MPVPlaybackController,
            isFullscreen: Bool,
            filter: DanmakuFilterSettings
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
                signature = newSignature
                self.messages = messages
                needsReset = true
            }

            let requestedFontSize: CGFloat = isFullscreen ? 28 : 20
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

            if lastSpeed != controller.speed {
                lastSpeed = controller.speed
                view.playingSpeed = max(0.1, controller.speed)
                if !controller.isPlaying {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak view] in
                        view?.pause()
                    }
                }
            }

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

            performResetIfPossible()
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
    let type: DanmakuCellType = .floating
    var cellClass: DanmakuCell.Type { SwiftliliDanmakuCell.self }

    init(message: DanmakuMessage, displayTime: Double, fontSize: CGFloat) {
        identifier = String(message.id)
        text = message.text
        font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        textColor = NSColor(
            red: CGFloat((message.color >> 16) & 255) / 255,
            green: CGFloat((message.color >> 8) & 255) / 255,
            blue: CGFloat(message.color & 255) / 255,
            alpha: 1
        )
        self.displayTime = displayTime
        let bounds = (message.text as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: font.pointSize + 16),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        size = CGSize(width: ceil(bounds.width) + 6, height: ceil(bounds.height) + 6)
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
        let origin = CGPoint(x: 3, y: 3)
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
