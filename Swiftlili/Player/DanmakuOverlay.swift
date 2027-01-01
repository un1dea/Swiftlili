import SwiftUI
import AppKit
import SwiftliliKit

/// 过滤结果缓存：签名（条数、首尾 ID、过滤设置）没变就沿用上次的结果。
///
/// 直播每来一条只筛新到的；一次来很多条（一段点播弹幕可能上万条）放到后台筛，筛完再刷新界面。
@MainActor
final class DanmakuFilterCache: ObservableObject {
    private struct Signature: Equatable {
        let count: Int
        let firstID: UInt64?
        let lastID: UInt64?
        let filter: DanmakuFilterSettings
    }

    private static let backgroundThreshold = 500
    private var signature: Signature?
    private var task: Task<Void, Never>?
    private(set) var regular: [DanmakuMessage] = []
    private(set) var special: [DanmakuMessage] = []
    /// 现在的结果是按哪套设置筛的。
    private(set) var filter = DanmakuFilterSettings()

    /// 在 body 里调用：能马上算完的当场更新。
    func update(from messages: [DanmakuMessage], filter: DanmakuFilterSettings) {
        let current = Signature(count: messages.count, firstID: messages.first?.id, lastID: messages.last?.id, filter: filter)
        guard current != signature else { return }
        let known = signature
        signature = current
        // 后面接着来的，前面的结果还能用。
        if task == nil, let known, known.filter == filter, known.count > 0, messages.count > known.count,
           messages.count - known.count <= Self.backgroundThreshold,
           messages[0].id == known.firstID, messages[known.count - 1].id == known.lastID {
            let added = Self.sift(Array(messages[known.count...]), filter)
            regular += added.regular
            special += added.special
            return
        }
        task?.cancel()
        task = nil
        guard messages.count > Self.backgroundThreshold else {
            apply(Self.sift(messages, filter), filter)
            return
        }
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.sift(messages, filter) }.value
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.objectWillChange.send()
            self.apply(result, filter)
        }
    }

    private func apply(_ result: (regular: [DanmakuMessage], special: [DanmakuMessage]), _ filter: DanmakuFilterSettings) {
        regular = result.regular
        special = result.special
        self.filter = filter
    }

    nonisolated private static func sift(_ messages: [DanmakuMessage], _ filter: DanmakuFilterSettings)
        -> (regular: [DanmakuMessage], special: [DanmakuMessage]) {
        let allowed = DanmakuFilter.apply(filter, to: messages)
        return (allowed.filter { !$0.isAdvanced }, allowed.filter { $0.mode == 7 })
    }
}

struct DanmakuOverlay: View {
    let messages: [DanmakuMessage]
    @ObservedObject var controller: PlaybackController
    /// 过滤结果只在弹幕数据或过滤设置变了时才重算，不该每次 body 都做一遍。
    /// 放在播放器上：进出全屏会换一套界面，跟着界面新建的话要重新筛一遍，筛完整屏弹幕会重排。
    @ObservedObject var filterCache: DanmakuFilterCache
    /// 控制栏露出时的高度，简洁弹幕据此上移让开。
    var bottomInset: CGFloat = 0
    @EnvironmentObject private var settings: SettingsStore

    private var filtered: [DanmakuMessage] {
        filterCache.update(from: messages, filter: settings.danmakuFilter)
        return filterCache.regular
    }

    var body: some View {
        ZStack {
            let regular = filtered
            // 高级弹幕（mode 7）：定位 / 渐隐 / 旋转，垫在普通弹幕下面；拖动进度条后的延迟重现策略见 `SpecialDanmakuView`。
            if controller.danmakuEnabled {
                SpecialDanmaku(messages: filterCache.special, controller: controller, isFullscreen: controller.isVideoFullscreen,
                               opacity: settings.danmakuOpacity)
                    // 和普通弹幕一样，进出全屏整个重建。
                    .id(controller.isVideoFullscreen)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            regularLayer(regular)
        }
    }

    @ViewBuilder private func regularLayer(_ filtered: [DanmakuMessage]) -> some View {
        // 过滤是两种形式共同的上游；渲染默认交给自写的 `DanmakuCanvasOverlay`。
        if controller.danmakuEnabled, controller.flowingDanmaku {
            // 透明度在画布里按条设置，气泡保持不透明。
            DanmakuCanvasOverlay(
                messages: filtered, controller: controller, isFullscreen: controller.isVideoFullscreen,
                filter: filterCache.filter, fontScale: settings.danmakuFontScale, area: settings.danmakuArea,
                opacity: settings.danmakuOpacity)
            // 进出全屏时整个重建：字号和轨道立即生效，也不让旧图层跨过全屏切换。
            .id(controller.isVideoFullscreen)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if controller.danmakuEnabled {
            SimpleDanmaku(
                messages: filtered,
                controller: controller,
                settings: settings,
                bottomInset: bottomInset
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
