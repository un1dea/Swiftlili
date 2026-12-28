import AppKit
import SwiftUI

/// 量侧栏列表还放得下几行：用系统列表真实的行高和可见高度算，侧栏图标大小、系统版本不同都准。
struct SidebarCapacityReader: NSViewRepresentable {
    /// 「关注」展开时列表应有的总行数（含分组标题）。对不上说明分组收起了或列表还没更新完，这次不算。
    let expectedRows: Int
    /// 其中可以增减的行数。
    let flexibleRows: Int
    let onChange: (Int) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }
    func updateNSView(_ view: ReaderView, context: Context) {
        view.reader = self
        view.setNeedsMeasure()
    }

    final class ReaderView: NSView {
        var reader: SidebarCapacityReader?
        private weak var table: NSTableView?
        private var isPending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            setNeedsMeasure()
        }

        override func layout() {
            super.layout()
            setNeedsMeasure()
        }

        /// 等这一轮界面更新完再量，同一轮只量一次。
        @objc func setNeedsMeasure() {
            guard !isPending else { return }
            isPending = true
            DispatchQueue.main.async { [weak self] in
                self?.isPending = false
                self?.measure()
            }
        }

        private func measure() {
            guard let reader, let table = findTable(), let scroll = table.enclosingScrollView,
                  table.numberOfRows == reader.expectedRows, table.numberOfRows > 0 else { return }
            let last = table.rect(ofRow: table.numberOfRows - 1)
            guard last.height > 1 else { return }
            let visible = scroll.contentView.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom
            // 末行下面留一点空，不贴着设置按钮。
            let free = visible - last.maxY - 6
            reader.onChange(reader.flexibleRows + Int((free / last.height).rounded(.down)))
        }

        private func findTable() -> NSTableView? {
            if let table, table.window === window { return table }
            var parent = superview
            while let view = parent {
                if let found = Self.table(in: view) {
                    table = found
                    // 行数变化、窗口高度变化时重新量。
                    for observed in [found, found.enclosingScrollView?.contentView].compactMap({ $0 }) {
                        observed.postsFrameChangedNotifications = true
                        NotificationCenter.default.addObserver(self, selector: #selector(setNeedsMeasure),
                                                               name: NSView.frameDidChangeNotification, object: observed)
                    }
                    return found
                }
                parent = view.superview
            }
            return nil
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews { if let found = table(in: child) { return found } }
            return nil
        }
    }
}
