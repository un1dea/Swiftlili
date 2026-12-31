import SwiftUI
import SwiftliliKit

/// 分段控件：一块选中底色在各段之间平移，文字颜色随它过渡。按住拖动只挪滑块，松手才切换（画法和手势在 `SegmentStrip`）。
///
/// 原来用 `NSSegmentedControl` 保证撑满宽度，但它的底色是瞬间跳变的；这里用 SwiftUI 自绘。
struct FullWidthSegmented<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    var height: CGFloat = 28
    var fontSize: CGFloat = 13
    /// 切换会让整块内容（连同这个控件）换成另一棵视图树时用：控件会被销毁重建，滑块本来就没有「从哪里滑到哪里」可言。
    /// 调用方在切换前 `FullWidthSegmentedMemory.note(key, from:)` 记下旧位置，新实例据此从旧位置滑到新位置。
    var memoryKey: String?
    /// 已经放在一整块玻璃里时传 false，不再垫自己的底色。
    var showsTrack = true
    /// 选项多、长短不一时用：每段按文字宽度排，控件总宽由内容决定，不再撑满。
    var fitsContent = false
    /// 仅配合 `fitsContent`：放不下时只排得下的几段，其余收进最后一段「更多」（选中的在里面时显示它的名字），点开是弹层。
    var maxWidth: CGFloat?

    @State private var overflowOpen = false
    @State private var overflowClosedAt = Date.distantPast

    private let inset: CGFloat = 2
    private var index: Int { options.firstIndex { $0.value == selection } ?? 0 }

    init(options: [(title: String, value: Value)], selection: Binding<Value>,
         height: CGFloat = 28, fontSize: CGFloat = 13, memoryKey: String? = nil, showsTrack: Bool = true,
         fitsContent: Bool = false, maxWidth: CGFloat? = nil) {
        self.fitsContent = fitsContent
        self.maxWidth = maxWidth
        self.showsTrack = showsTrack
        self.options = options
        self._selection = selection
        self.height = height
        self.fontSize = fontSize
        self.memoryKey = memoryKey
    }

    private func textWidth(_ title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        return ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 每段的宽度。
    private func widths(in total: CGFloat) -> [CGFloat] {
        guard fitsContent else {
            return options.map { _ in max(total - inset * 2, 0) / CGFloat(max(options.count, 1)) }
        }
        return options.map { textWidth($0.title) + 28 }
    }

    /// 直接排出来几段；后面还有「更多」段时给它的宽度。全部放得下时 `more` 为 nil。
    private var overflow: (shown: Int, more: CGFloat?) {
        guard fitsContent, let maxWidth else { return (options.count, nil) }
        let all = widths(in: 0)
        guard all.reduce(0, +) + inset * 2 > maxWidth else { return (options.count, nil) }
        var shown = options.count - 1
        while true {
            // 按收起项里最长的名字留位置，选中哪一个都不会让前面的段数跳动。
            let longest = (options[shown...].map(\.title) + ["更多"]).map(textWidth).max() ?? 0
            let more = longest + 40
            if shown <= 1 || all.prefix(shown).reduce(0, +) + more + inset * 2 <= maxWidth { return (max(shown, 1), more) }
            shown -= 1
        }
    }

    /// 实际画出来的各段宽度（含「更多」段）。
    private func segments(in total: CGFloat) -> [CGFloat] {
        let layout = overflow
        guard let more = layout.more else { return widths(in: total) }
        return Array(widths(in: total).prefix(layout.shown)) + [more]
    }

    var body: some View {
        let layout = overflow
        var titles = options.prefix(layout.shown).map(\.title)
        if layout.more != nil { titles.append(index >= layout.shown ? options[index].title : "更多") }
        return GeometryReader { geo in
            SegmentStrip(titles: titles, widths: segments(in: geo.size.width),
                         // 选中项被收起时，滑块停在「更多」上。
                         selected: min(index, layout.shown), more: layout.more == nil ? nil : layout.shown,
                         fontSize: fontSize, inset: inset, memoryKey: memoryKey) { pick($0, shown: layout.shown) }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(showsTrack ? Color.glassFill : Color.clear, in: ControlShape())
            .overlay(Group {
                if let more = layout.more {
                    Color.clear.frame(width: more)
                        .popover(isPresented: $overflowOpen, arrowEdge: .bottom) {
                            FilterOptions(options: Array(options.dropFirst(layout.shown)), selection: selection) { value in
                                overflowOpen = false
                                if value != selection { selection = value }
                            }
                        }
                        .padding(.trailing, inset)
                        .allowsHitTesting(false)
                }
            }, alignment: .trailing)
            .onChange(of: overflowOpen) { if !$0 { overflowClosedAt = Date() } }
        }
        .frame(width: fitsContent ? segments(in: 0).reduce(0, +) + inset * 2 : nil, height: height + inset * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(options.indices.contains(index) ? options[index].title : "")
        .accessibilityAddTraits(.isButton)
    }

    private func pick(_ i: Int, shown: Int) {
        if i < shown {
            if options.indices.contains(i), options[i].value != selection { selection = options[i].value }
        } else if Date().timeIntervalSince(overflowClosedAt) > 0.25 {
            // 弹层在鼠标按下时先自己关，紧接着的这次点击不要再把它打开。
            overflowOpen.toggle()
        }
    }
}

/// 见 `FullWidthSegmented.memoryKey`：只在切换发生后的很短时间内有效，免得之后无关的重建也跟着滑一次。
@MainActor
enum FullWidthSegmentedMemory {
    private static var notes: [String: (index: Int, at: Date)] = [:]

    private static var releases: [String: (from: CGRect, to: Int, velocity: CGFloat, began: CFTimeInterval)] = [:]

    static func note(_ key: String, from index: Int) { notes[key] = (index, Date()) }

    /// 松手后滑块已经在飞：记下起点和时刻，重建出来的实例接着同一段动画走，不从头再来。
    static func noteRelease(_ key: String, from: CGRect, to: Int, velocity: CGFloat) {
        releases[key] = (from, to, velocity, CACurrentMediaTime())
    }

    static func takeRelease(_ key: String) -> (from: CGRect, to: Int, velocity: CGFloat, began: CFTimeInterval)? {
        defer { releases[key] = nil }
        guard let release = releases[key], CACurrentMediaTime() - release.began < 0.6 else { return nil }
        return release
    }

    static func take(_ key: String) -> Int? {
        defer { notes[key] = nil }
        guard let n = notes[key], Date().timeIntervalSince(n.at) < 0.6 else { return nil }
        return n.index
    }
}
