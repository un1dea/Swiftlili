import SwiftUI
import AppKit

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

    /// 滚动弹幕用哪个引擎：默认 DanmakuKit（最初版本用的库，全屏下一直稳定）。
    /// `defaults write life.vae.Swiftlili DanmakuEngine -string canvas` 可切到自研的单图层引擎。
    static let usesDanmakuKit = (UserDefaults.standard.string(forKey: "DanmakuEngine") ?? "kit") != "canvas"

    var body: some View {
        // 过滤是两种形式共同的上游；渲染交给 `DanmakuCanvas`（Core Animation 引擎）。
        if controller.danmakuEnabled, controller.flowingDanmaku, Self.usesDanmakuKit {
            FlowingDanmakuKitOverlay(
                messages: filterCache.messages(from: messages, filter: settings.danmakuFilter),
                controller: controller,
                isFullscreen: controller.isVideoFullscreen,
                filter: settings.danmakuFilter,
                fontScale: settings.danmakuFontScale,
                area: settings.danmakuArea
            )
            // DanmakuKit 在视图启动时计算轨道：进出全屏时重建，字号和轨道高度才会立即生效。
            .id(controller.isVideoFullscreen)
            .opacity(settings.danmakuOpacity)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if controller.danmakuEnabled {
            DanmakuCanvas(
                messages: filterCache.messages(from: messages, filter: settings.danmakuFilter),
                style: controller.flowingDanmaku ? .scrolling : .simple,
                controller: controller,
                settings: settings
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
