import SwiftUI

/// 页面内的输入框：胶囊形、高 32，底色与 `FullWidthSegmented` 一致，聚焦时描主题色边。
/// 传 `systemImage` 显示前置图标；传 `onClear` 时有内容会出现清空按钮。
struct AppTextField: View {
    let placeholder: String
    @Binding var text: String
    var systemImage: String?
    var onClear: (() -> Void)?
    var onSubmit: () -> Void = {}

    static let height: CGFloat = 32

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.glassSecondary)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit(onSubmit)
            if let onClear, !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(Color.glassSecondary)
                }
                .buttonStyle(.plain)
                .help("清空")
                .accessibilityLabel("清空")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(Color.glassFill, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.glassHighlight, lineWidth: 1.5).opacity(focused ? 1 : 0))
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}
