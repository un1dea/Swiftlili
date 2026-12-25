import AppKit
import SwiftUI

/// 自己画占位符的输入框用：编辑器里只要有字（包括输入法还没选定的拼音）就算有内容。
/// SwiftUI 绑定的文字要等选字结束才更新，只看它的话占位符会和拼音叠在一起。
struct EditorTextMonitor: NSViewRepresentable {
    let isActive: Bool
    @Binding var hasText: Bool

    final class MonitorView: NSView {
        var onChange: ((Bool) -> Void)?
        var isActive = false {
            didSet {
                guard isActive != oldValue else { return }
                if isActive {
                    NotificationCenter.default.addObserver(self, selector: #selector(textEdited(_:)),
                                                           name: NSTextStorage.didProcessEditingNotification, object: nil)
                } else {
                    NotificationCenter.default.removeObserver(self)
                    report(false)
                }
            }
        }
        private var last = false

        /// 文字排版在后台线程也可能发这个通知（评论预排版），先挡掉。
        @objc nonisolated private func textEdited(_ note: Notification) {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { check() }
        }

        private func check() {
            guard let storage = (window?.firstResponder as? NSTextView)?.textStorage else { return }
            report(storage.length > 0)
        }

        private func report(_ value: Bool) {
            guard value != last else { return }
            last = value
            // 通知可能就在 SwiftUI 更新视图的过程中发出，晚一拍再改状态。
            DispatchQueue.main.async { [weak self] in self?.onChange?(value) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onChange = { hasText = $0 }
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.onChange = nil
        view.isActive = false
    }
}
