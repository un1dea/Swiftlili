import AppKit
import SwiftUI

/// 撑满可用宽度、各段等宽的分段控件。
///
/// SwiftUI 的 `Picker(.segmented)` 在 macOS 上永远是内容宽度（`maxWidth: .infinity` 无效），
/// 在右侧栏顶部会缩在中间、左右与下面的内容对不齐。这里直接用 `NSSegmentedControl`。
struct FullWidthSegmented<Value: Hashable>: NSViewRepresentable {
    /// 宽度不设固有值，由 SwiftUI 给多宽就多宽（`sizeThatFits` 要 macOS 13，这里用固有尺寸兼容 macOS 12）。
    final class Control: NSSegmentedControl {
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height) }
    }

    let options: [(title: String, value: Value)]
    @Binding var selection: Value

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = Control()
        control.segmentCount = options.count
        control.trackingMode = .selectOne
        for (i, option) in options.enumerated() { control.setLabel(option.title, forSegment: i) }
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != options.count {
            control.segmentCount = options.count
        }
        for (i, option) in options.enumerated() where control.label(forSegment: i) != option.title {
            control.setLabel(option.title, forSegment: i)
        }
        if let index = options.firstIndex(where: { $0.value == selection }), control.selectedSegment != index {
            control.selectedSegment = index
        }
    }

    final class Coordinator: NSObject {
        var parent: FullWidthSegmented
        init(_ parent: FullWidthSegmented) { self.parent = parent }
        @objc func changed(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            guard parent.options.indices.contains(i) else { return }
            parent.selection = parent.options[i].value
        }
    }
}
