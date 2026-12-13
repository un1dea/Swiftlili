import SwiftUI

/// 分段控件：选中的底色块在各段之间平移（matchedGeometryEffect）。
///
/// 原来用 `NSSegmentedControl` 保证撑满宽度，但它切换时底色是瞬间跳变的；
/// 这里用 SwiftUI 自绘，既保持各段等宽、撑满可用宽度，又能做滑动动画。
struct FullWidthSegmented<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    var height: CGFloat = 28
    var fontSize: CGFloat = 13

    @Namespace private var pill
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .contentShape(Rectangle())
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: (height - 4) / 2, style: .continuous)
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: selection)
        .padding(2)
        .background(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: (height + 4) / 2, style: .continuous))
    }
}
