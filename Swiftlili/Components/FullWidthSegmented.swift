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

    @Environment(\.colorScheme) private var scheme
    @State private var pressing = false

    private let inset: CGFloat = 2
    private var index: Int { options.firstIndex { $0.value == selection } ?? 0 }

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
                    .offset(x: inset + segment * CGFloat(index))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)

                HStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { i in
                        Text(options[i].title)
                            .font(.system(size: fontSize, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(i == index ? Color.white : Color.primary)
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
            .animation(.easeOut(duration: 0.18), value: pressing)
        }
        .frame(height: height + inset * 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(options.indices.contains(index) ? options[index].title : "")
        .accessibilityAddTraits(.isButton)
    }
}
