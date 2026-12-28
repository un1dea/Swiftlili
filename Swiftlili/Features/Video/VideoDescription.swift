import SwiftUI

/// 视频简介：正文直接排在页面上，与标题左对齐，占满内容宽度，不加底框。
/// 平时最多露出两行，「更多」在第二行末尾，文字在它前面淡出；展开后「收起」在最下面。
struct VideoDescription: View {
    private let text: String
    private let previewLines: Int
    @State private var isExpanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let moreWidth: CGFloat = 34

    /// 没有内容（或 UP 主只填了 "-"）时返回 nil。
    init?(_ raw: String) {
        // 连续空行并成一行，首尾空白去掉。
        var lines: [String] = []
        for line in raw.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        if lines.last?.isEmpty == true { lines.removeLast() }
        // 第一段只有短短一行、后面空一行：只露这一行，不留一截空白。
        previewLines = lines.count > 1 && lines[1].isEmpty && lines[0].count < 30 ? 1 : 2
        text = lines.joined(separator: "\n")
        if text.isEmpty || text == "-" { return nil }
    }

    /// 只多出一行时直接全部显示，不为一行字放按钮。
    private var isCollapsible: Bool { fullHeight > previewHeight * CGFloat(previewLines + 1) / CGFloat(previewLines) + 4 }
    private var isCollapsed: Bool { isCollapsible && !isExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 文字始终按完整高度排好，展开只改变露出多少，过程中不会重新折行。
            content
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: fullHeight > 0 ? (isCollapsed ? previewHeight : fullHeight) : nil, alignment: .top)
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        Color.black
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .black.opacity(isCollapsed ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 40)
                            Color.black.opacity(isCollapsed ? 0 : 1).frame(width: Self.moreWidth)
                        }
                        .frame(height: previewHeight / CGFloat(previewLines))
                    }
                }
                // 没露出来的文字仍占着下面的位置，收起时不接收点击，免得盖住按钮。
                .allowsHitTesting(!isCollapsed)
                .background(measure)
                .overlay(alignment: .bottomTrailing) { if isCollapsed { toggle("更多") } }
            if isCollapsible, isExpanded { toggle("收起") }
        }
    }

    private func toggle(_ title: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { isExpanded.toggle() }
        } label: {
            Text(title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                // 点按范围比文字大一圈，排版上不占地方。
                .padding(8).contentShape(Rectangle()).padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "收起简介" : "展开简介")
    }

    private var content: some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(4)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var measure: some View {
        ZStack {
            content.fixedSize(horizontal: false, vertical: true).background(reader { fullHeight = $0 })
            content.lineLimit(previewLines).fixedSize(horizontal: false, vertical: true).background(reader { previewHeight = $0 })
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func reader(_ update: @escaping (CGFloat) -> Void) -> some View {
        GeometryReader { geo in
            Color.clear.onAppear { update(geo.size.height) }.onChange(of: geo.size.height) { update($0) }
        }
    }
}
