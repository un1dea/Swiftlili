import SwiftUI
import SwiftliliKit

/// 悬停时出现的圆形翻页按钮。
struct BangumiArrowButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34).glassSurface(.control, in: .circle, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

enum BangumiLayout {
    static let inset: CGFloat = 24
    static let posterWidth: CGFloat = 150
}

struct BangumiFilterChip: View {
    let title: String
    let symbol: String
    var active = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 12.5, weight: .medium))
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(active ? Color.glassOnHighlight : Color.glassPrimary)
        .padding(.horizontal, 12).frame(height: 28)
        .background(active ? Color.glassHighlight : Color.glassFill, in: Capsule())
        .contentShape(Capsule())
    }
}


extension View {
    /// 下拉胶囊用的菜单样式：macOS 13+ 用「按钮样式」菜单（保留自绘的胶囊底色），12 上退回无边框样式。
    @ViewBuilder func bangumiChipMenu() -> some View {
        if #available(macOS 13.0, *) {
            self.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        } else {
            self.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }
}
