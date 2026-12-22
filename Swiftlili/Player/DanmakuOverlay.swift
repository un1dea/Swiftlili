import SwiftUI
import AppKit
import SwiftliliKit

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
    private(set) var regular: [DanmakuMessage] = []
    private(set) var special: [DanmakuMessage] = []

    func messages(from messages: [DanmakuMessage], filter: DanmakuFilterSettings) -> [DanmakuMessage] {
        let current = Signature(
            count: messages.count,
            firstID: messages.first?.id,
            lastID: messages.last?.id,
            filter: filter
        )
        if current == signature { return result }
        result = DanmakuFilter.apply(filter, to: messages)
        regular = result.filter { !$0.isAdvanced }
        special = result.filter { $0.mode == 7 }
        signature = current
        return result
    }
}

struct DanmakuOverlay: View {
    let messages: [DanmakuMessage]
    @ObservedObject var controller: PlaybackController
    @EnvironmentObject private var settings: SettingsStore

    /// 过滤结果的缓存。过滤要逐条判断屏蔽词、类型、权重，还要做密度抽稀，弹幕多的视频有几千到几万条；
    /// 而结果只在"弹幕数据变了"或"过滤设置变了"时才会变，不该每次 body 重算都做一遍。
    @State private var filterCache = DanmakuFilterCache()

    private var filtered: [DanmakuMessage] {
        _ = filterCache.messages(from: messages, filter: settings.danmakuFilter)
        return filterCache.regular
    }

    var body: some View {
        ZStack {
            regularLayer(filtered)
            // 高级弹幕（mode 7）：定位 / 渐隐 / 旋转，独立于滚动弹幕；拖动进度条后的延迟重现策略见 `SpecialDanmakuView`。
            if controller.danmakuEnabled {
                SpecialDanmaku(messages: filterCache.special, controller: controller)
                    .opacity(settings.danmakuOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func regularLayer(_ filtered: [DanmakuMessage]) -> some View {
        // 过滤是两种形式共同的上游；渲染默认交给自写的 `DanmakuCanvasOverlay`。
        if controller.danmakuEnabled, controller.flowingDanmaku {
            Group {
                if UserDefaults.standard.string(forKey: "DanmakuEngine") == "kit" {
                    FlowingDanmakuKitOverlay(
                        messages: filtered, controller: controller, isFullscreen: controller.isVideoFullscreen,
                        filter: settings.danmakuFilter, fontScale: settings.danmakuFontScale, area: settings.danmakuArea)
                        .opacity(settings.danmakuOpacity)
                } else {
                    // 透明度在画布里按条设置，气泡保持不透明。
                    DanmakuCanvasOverlay(
                        messages: filtered, controller: controller, isFullscreen: controller.isVideoFullscreen,
                        filter: settings.danmakuFilter, fontScale: settings.danmakuFontScale, area: settings.danmakuArea,
                        opacity: settings.danmakuOpacity)
                }
            }
            // 进出全屏时整个重建：字号和轨道立即生效，也不让旧图层跨过全屏切换。
            .id(controller.isVideoFullscreen)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if controller.danmakuEnabled {
            SimpleDanmaku(
                messages: filtered,
                controller: controller,
                settings: settings
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
