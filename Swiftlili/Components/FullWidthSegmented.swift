import SwiftUI
import SwiftliliKit

/// 分段控件：一块选中底色在各段之间平移，文字颜色同步渐变；可按住拖动切换（与原生分段控件一致）。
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

    @Environment(\.colorScheme) private var scheme
    @State private var pressing = false
    /// 滑块实际画在的位置；重建后先在旧位置，出现后再用弹簧滑到新位置。
    @State private var drawnIndex: Int?

    private let inset: CGFloat = 2
    private var index: Int { options.firstIndex { $0.value == selection } ?? 0 }
    private var drawn: Int { drawnIndex ?? index }

    init(options: [(title: String, value: Value)], selection: Binding<Value>,
         height: CGFloat = 28, fontSize: CGFloat = 13, memoryKey: String? = nil) {
        self.options = options
        self._selection = selection
        self.height = height
        self.fontSize = fontSize
        self.memoryKey = memoryKey
        let current = options.firstIndex { $0.value == selection.wrappedValue } ?? 0
        if let memoryKey, let from = FullWidthSegmentedMemory.take(memoryKey), from != current {
            self._drawnIndex = State(initialValue: from)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(options.count, 1)
            let segment = (geo.size.width - inset * 2) / CGFloat(count)
            ZStack(alignment: .leading) {
                // 滑动的选中底色
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: segment, height: geo.size.height - inset * 2)
                    .scaleEffect(pressing ? 0.97 : 1)
                    .offset(x: inset + segment * CGFloat(drawn))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)

                HStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { i in
                        Text(options[i].title)
                            .font(.system(size: fontSize, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(i == drawn ? Color.white : Color.primary)
                            .frame(width: segment)
                    }
                }
                .padding(.horizontal, inset)
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), in: Capsule())
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        pressing = true
                        let i = min(count - 1, max(0, Int((value.location.x - inset) / segment)))
                        if options.indices.contains(i), options[i].value != selection { selection = options[i].value }
                    }
                    .onEnded { _ in pressing = false }
            )
            // 与原生一致：略带回弹的弹簧；文字颜色用较短的渐变。
            .animation(.interpolatingSpring(stiffness: 420, damping: 30), value: index)
            .animation(.interpolatingSpring(stiffness: 420, damping: 30), value: drawnIndex)
            .onAppear {
                guard drawnIndex != nil else { return }
                DispatchQueue.main.async { drawnIndex = nil }
            }
            .animation(.easeOut(duration: 0.18), value: pressing)
        }
        .frame(height: height + inset * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(options.indices.contains(index) ? options[index].title : "")
        .accessibilityAddTraits(.isButton)
    }
}

/// 见 `FullWidthSegmented.memoryKey`：只在切换发生后的很短时间内有效，免得之后无关的重建也跟着滑一次。
@MainActor
enum FullWidthSegmentedMemory {
    private static var notes: [String: (index: Int, at: Date)] = [:]

    static func note(_ key: String, from index: Int) { notes[key] = (index, Date()) }

    static func take(_ key: String) -> Int? {
        defer { notes[key] = nil }
        guard let n = notes[key], Date().timeIntervalSince(n.at) < 0.6 else { return nil }
        return n.index
    }
}
