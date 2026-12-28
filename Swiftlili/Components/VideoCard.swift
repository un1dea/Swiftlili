import AppKit
import SwiftUI

enum VideoCardLibraryContext: Equatable {
    case standard
    case history
    case watchLater
    case favorites(folderID: Int64)
}

/// 列表捲动状态。
///
/// 实测（Instruments，首页捲动 10 秒）：主线程约 29% 的时间花在 hover 与鼠标指针的追踪上 ——
/// 鼠标不动、内容在底下飞过时，SwiftUI 每一帧都要对每张卡片的 `onHover` 重新做命中判断，
/// 每张卡片上 `.pointerCursor()` 那个带追踪区的 NSView 也每帧都要更新。
/// 光是"忽略回调"省不掉这部分，必须在捲动期间**把这些追踪整个拿掉**。
///
/// 这里用一个本地滚轮监听记下"最近是否在捲动"（惯性滑动的事件也算）。
/// 它是 `ObservableObject`，但只有下面那两个很小的"追踪层"视图观察它，
/// 卡片本身不观察，所以开始 / 结束捲动时不会让所有卡片重算。
@MainActor
final class ScrollActivity: ObservableObject {
    static let shared = ScrollActivity()

    @Published private(set) var isScrolling = false
    private var monitor: Any?
    private var endWork: DispatchWorkItem?
    /// 最后一个滚轮事件之后，再等多久才算"停了"。
    private let settleDelay: TimeInterval = 0.15

    private init() {}

    /// 装上滚轮监听。幂等，卡片出现时调一次即可。
    func startMonitoringIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.noteScrollEvent() }
            return event
        }
    }

    /// 记一次滚轮事件。滚轮被别处的监听截走、转发给页面时（播放画面上的滚轮转发），也要调这个，
    /// 不然从播放画面上滚动时这里什么都看不到。
    func noteScrollEvent() {
        if !isScrolling { isScrolling = true }
        endWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.isScrolling = false }
        }
        endWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }
}
        	
