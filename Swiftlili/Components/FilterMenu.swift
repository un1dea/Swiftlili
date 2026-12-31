import SwiftUI

/// 筛选用的下拉按钮（外形见 `ControlCorner`）：和 `FullWidthSegmented` 同一套底色、圆角和高亮，点开是系统弹层里的自绘选项。
/// 收起时只显示一个词：没选时是筛选项的名字，选了就换成选中的值并染成品牌色。
struct FilterMenu<Value: Hashable>: View {
    /// 筛选项名字，如「地区」。
    let name: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    /// 代表「没筛选」的值；nil = 总有一个选中（排序），不染色。
    var defaultValue: Value?
    var symbol: String?
    /// 已经放在一整块玻璃里（macOS 26 的工具栏）时传 false，不再垫自己的底色。
    var showsTrack = true
    var height: CGFloat = 30

    @State private var isOpen = false
    @State private var lastClosedAt = Date.distantPast
    @State private var hovering = false

    private var isActive: Bool { defaultValue != nil && selection != defaultValue }
    private var selectedTitle: String { options.first { $0.value == selection }?.title ?? name }

    var body: some View {
        // 弹层在鼠标按下时先自己关，紧接着的这次点击不要再把它打开。
        Button {
            if isOpen { isOpen = false }
            else if Date().timeIntervalSince(lastClosedAt) > 0.25 { isOpen = true }
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
                Text(defaultValue != nil && !isActive ? name : selectedTitle)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.55)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .foregroundStyle(isActive ? Color.glassHighlightText : Color.glassPrimary)
            .padding(.horizontal, 13).frame(height: height)
            .background(isActive ? Color.glassHighlight.opacity(0.16) : showsTrack ? Color.glassFill : Color.clear, in: ControlShape())
            .background(hovering || isOpen ? Color.glassHover : Color.clear, in: ControlShape())
            .contentShape(ControlShape())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.18), value: isOpen)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            FilterOptions(options: options, selection: selection) { value in
                isOpen = false
                if value != selection { selection = value }
            }
        }
        .onChange(of: isOpen) { if !$0 { lastClosedAt = Date() } }
        .accessibilityLabel(name)
        .accessibilityValue(selectedTitle)
    }
}

/// 弹层里的选项：少的排一列；多而短的（风格、年份）排成四列，一眼看全不用滚动；
/// 名字长的（收藏夹）始终一列，宽度跟着最长的名字走，太多时滚动。
struct FilterOptions<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    let selection: Value
    let choose: (Value) -> Void

    private static var maxRows: Int { 12 }
    private static var rowHeight: CGFloat { 30 }

    private var longest: CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        return options.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    }

    var body: some View {
        let needed = ceil(longest) + 24
        let columns = options.count > 8 && needed <= 100 ? 4 : 1
        let width = columns == 4 ? 100 : min(max(needed, 132), 320)
        Group {
            if columns == 1, options.count > Self.maxRows {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { grid(columns: 1, width: width) }
                        // 露出半行，看得出下面还有。
                        .frame(width: width, height: Self.rowHeight * (CGFloat(Self.maxRows) - 0.5))
                        .onAppear {
                            guard let i = options.firstIndex(where: { $0.value == selection }) else { return }
                            DispatchQueue.main.async { proxy.scrollTo(i, anchor: .center) }
                        }
                }
            } else {
                grid(columns: columns, width: width)
            }
        }
        .padding(8)
        .glassPopover()
    }

    private func grid(columns: Int, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(stride(from: 0, to: options.count, by: columns)), id: \.self) { start in
                HStack(spacing: 2) {
                    ForEach(start..<min(start + columns, options.count), id: \.self) { i in
                        FilterOption(title: options[i].title, isSelected: options[i].value == selection,
                                     width: width) { choose(options[i].value) }
                    }
                }
                .id(start)
            }
        }
    }
}

private struct FilterOption: View {
    let title: String
    let isSelected: Bool
    let width: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium)).lineLimit(1)
                .foregroundStyle(isSelected ? Color.glassOnHighlight : Color.glassPrimary)
                .padding(.horizontal, 8)
                .frame(width: width, height: 28)
                .background(isSelected ? Color.glassHighlight : hovering ? Color.glassHover : Color.clear, in: ControlShape())
                .contentShape(ControlShape())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
