import AppKit
import SwiftliliKit

struct EpisodeRow: Identifiable, Equatable {
    let entry: PlaylistEntry
    let isCurrent: Bool
    var id: String { entry.id }
}

/// 右侧栏选集的一行：序号 + 标题（最多两行）+ 时长。
final class EpisodeRowView: RowCellView, RowListCell {
    private let number = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    private let duration = NSTextField(labelWithString: "")
    private var isCurrent = false

    private static let lineHeight: CGFloat = 16
    private static let titleX: CGFloat = 50

    /// 标题单行时的宽度，与行宽无关，算一次就够（合集可能有上千集，拖动右侧栏时不重复测量）。
    private static let titleWidths = NSCache<NSString, NSNumber>()
    private static func titleWidth(_ text: String) -> CGFloat {
        if let cached = titleWidths.object(forKey: text as NSString) { return CGFloat(cached.doubleValue) }
        // 按加粗的宽度算：正在播的那一集是半粗体。
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        titleWidths.setObject(NSNumber(value: Double(width)), forKey: text as NSString)
        return width
    }

    private static func durationWidth(_ entry: PlaylistEntry) -> CGFloat {
        entry.duration > 0 ? CGFloat(Formatters.duration(entry.duration).count) * 7.5 + 4 : 0
    }

    private static func titleLines(_ row: EpisodeRow, width: CGFloat) -> CGFloat {
        titleWidth(row.entry.title) + 6 > width - titleX - 14 - 8 - durationWidth(row.entry) ? 2 : 1
    }

    static func height(of item: EpisodeRow, width: CGFloat) -> CGFloat { titleLines(item, width: width) * lineHeight + 16 }

    required init(frame: NSRect) {
        super.init(frame: frame)
        number.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        number.alignment = .right
        title.maximumNumberOfLines = 2
        title.cell?.truncatesLastVisibleLine = true
        title.isSelectable = false
        duration.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        duration.textColor = .secondaryLabelColor
        duration.alignment = .right
        [number, title, duration].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var row: EpisodeRow?

    func configure(_ item: EpisodeRow) {
        row = item
        isCurrent = item.isCurrent
        number.stringValue = "\(item.entry.index)"
        number.textColor = isCurrent ? .controlAccentColor : .secondaryLabelColor
        title.stringValue = item.entry.title
        title.font = .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
        title.textColor = isCurrent ? .controlAccentColor : .labelColor
        duration.stringValue = item.entry.duration > 0 ? Formatters.duration(item.entry.duration) : ""
        setAccessibilityLabel("第 \(item.entry.index) 集，\(item.entry.title)")
        setAccessibilitySelected(isCurrent)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard let row else { return }
        let time = Self.durationWidth(row.entry), titleHeight = Self.titleLines(row, width: bounds.width) * Self.lineHeight
        number.frame = NSRect(x: 8, y: bounds.midY - 8, width: 32, height: 16)
        duration.frame = NSRect(x: bounds.width - 14 - time, y: bounds.midY - 7, width: time, height: 14)
        title.frame = NSRect(x: Self.titleX - 2, y: (bounds.height - titleHeight) / 2,
                             width: max(bounds.width - Self.titleX - 14 - 8 - time + 4, 0), height: titleHeight)
    }

    override func hoverChanged() { needsDisplay = true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = isCurrent ? NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            : hovering ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : NSColor.clear.cgColor
    }
}
