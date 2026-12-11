import AppKit
import SwiftUI

/// 盖在播放画面上的卡片（评论 / 相关推荐 / 直播消息）占的区域。
///
/// 为什么需要：右侧卡片收起后，鼠标移上去会**滑出来盖在播放画面上**。但播放画面是一块 AppKit 视图，
/// 事件按 AppKit 的视图层级分发，SwiftUI 里的 `zIndex` 管不到它 —— 结果是滚轮、点击落在卡片上，
/// 却被底下的播放画面截走：滚轮被"转发给页面滚动"（于是整页在滚、卡片列表不动）。
///
/// 这里记下卡片当前的矩形（SwiftUI 全局坐标，左上原点），播放画面相关的视图在命中测试和
/// 滚轮转发时都先问一句"这个点是不是在卡片上"，是的话就让出去。
@MainActor
enum PlayerOverlayExclusion {
    private static var rects: [String: CGRect] = [:]

    static func set(_ rect: CGRect?, for key: String) {
        if let rect { rects[key] = rect } else { rects.removeValue(forKey: key) }
    }

    /// `windowPoint` 是窗口坐标（AppKit，左下原点）。
    static func contains(windowPoint: NSPoint, in window: NSWindow?) -> Bool {
        guard !rects.isEmpty, let contentView = window?.contentView else { return false }
        var point = contentView.convert(windowPoint, from: nil)
        if !contentView.isFlipped { point.y = contentView.bounds.height - point.y }
        return rects.values.contains { $0.contains(point) }
    }
}
