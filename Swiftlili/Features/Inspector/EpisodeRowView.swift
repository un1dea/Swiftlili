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
    private static func titleWidth(_ row: EpisodeRow) -> CGFloat {
        let text = row.entry.title, key = (row.isCurrent ? "b" : "r") + text as NSString
        if let cached = titleWidths.object(forKey: key) { return CGFloat(cached.doubleValue) }
        let width = ceil((text as NSString).size(withAttributes: [.font: titleFont(isCurrent: row.isCurrent)]).width)
        titleWidths.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }

    /// 正在播的那一集是半粗体。
    private static func titleFont(isCurrent: Bool) -> NSFont { .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular) }

    private static func durationWidth(_ entry: PlaylistEntry) -> CGFloat {
        entry.duration > 0 ? CGFloat(Formatters.duration(entry.duration).count) * 7.5 + 4 : 0
    }

    /// 标题能用的宽度。标签左右各有 2pt 内边距，画框比它宽 4pt。
    private static func titleSpace(_ row: EpisodeRow, width: CGFloat) -> CGFloat {
        max(width - titleX - 14 - 8 - durationWidth(row.entry), 0)
    }

    private static func titleLines(_ row: EpisodeRow, width: CGFloat) -> CGFloat {
        titleWidth(row) > titleSpace(row, width: width) ? 2 : 1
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
        title.font = Self.titleFont(isCurrent: isCurrent)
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
        let time = Self.durationWidth(row.entry), lines = Self.titleLines(row, width: bounds.width)
        let titleHeight = lines * Self.lineHeight
        // 算出来是一行就按一行画，差一点点放不下时截断，不会折到看不见的第二行。
        title.maximumNumberOfLines = Int(lines)
        number.frame = NSRect(x: 8, y: bounds.midY - 8, width: 32, height: 16)
        duration.frame = NSRect(x: bounds.width - 14 - time, y: bounds.midY - 7, width: time, height: 14)
        title.frame = NSRect(x: Self.titleX - 2, y: (bounds.height - titleHeight) / 2,
                             width: Self.titleSpace(row, width: bounds.width) + 4, height: titleHeight)
    }

    override func hoverChanged() { needsDisplay = true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = isCurrent ? NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            : hovering ? NSColor.labelColor.withAlphaComponent(0.05).cgColor : NSColor.clear.cgColor
    }
}
