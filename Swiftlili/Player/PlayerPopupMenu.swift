import SwiftUI
import AppKit

/// 播放器自绘的弹出菜单项。
struct PopupItem: Identifiable {
    enum Kind { case action, header }
    let id: String
    var kind: Kind = .action
    var title: String
    var trailingNote: String? = nil
    var isSelected = false
    var isDisabled = false
    var action: () -> Void = {}

    static func header(_ title: String) -> PopupItem { PopupItem(id: "h-" + title, kind: .header, title: title) }
}

/// macOS 26 的滚动边缘效果会把列表上下沿的文字渐隐 / 模糊，菜单里这几行就看不清了：关掉。
private struct NoScrollEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) { content.scrollEdgeEffectHidden(true, for: .all) } else { content }
    }
}

struct PopupPanel: View {
    let items: [PopupItem]
    let close: () -> Void

    private func list(lazy: Bool) -> some View {
        let rows = ForEach(items) { item in
            switch item.kind {
            case .header:
                Text(item.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.glassSecondary)
                    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
            case .action:
                PopupRow(item: item) {
                    item.action()
                    close()
                }
                .id(item.id)
            }
        }
        return Group {
            // 选集动辄上百项：长列表必须懒加载，否则一次建出全部行（每行还带悬停状态）会很卡。
            if lazy { LazyVStack(alignment: .leading, spacing: 2) { rows } }
            else { VStack(alignment: .leading, spacing: 2) { rows } }
        }
    }

    var body: some View {
        let long = items.count > 10
        Group {
            if long {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) { list(lazy: true) }
                        .modifier(NoScrollEdgeFade())
                        .frame(width: 280, height: 340)
                        // 打开时直接定位到当前（打勾）那一项，居中显示。
                        .onAppear {
                            guard let current = items.first(where: { $0.isSelected }) else { return }
                            DispatchQueue.main.async { proxy.scrollTo(current.id, anchor: .center) }
                        }
                }
            } else {
                list(lazy: false)
            }
        }
        .padding(6)
        .glassPopover()
    }
}

/// 菜单：芯片按钮 + 系统弹层（`.popover`，带小箭头，与「弹幕设置」同一套外观和动画）。
///
/// 为什么不再自绘面板：自绘的面板要处理"超出控制栏边界点不到""位置/动画被布局抵消"等问题，
/// 系统弹层是独立窗口，没有这些问题；点外面 / Esc 自动关闭。
/// 再点一次图标收起：系统弹层会在鼠标按下时先关，按钮随后的 toggle 又会把它打开，
/// 所以记下"刚刚被关"的时刻，紧接着的那次点击不再重新打开。
struct PlayerPopupMenu<Label: View>: View {
    let items: [PopupItem]
    var circle = false
    var trailingEdge = false
    var onPresentationChanged: (Bool) -> Void = { _ in }
    @ViewBuilder var label: () -> Label

    @State private var isOpen = false
    @State private var lastClosedAt = Date.distantPast

    var body: some View {
        Button {
            if isOpen { isOpen = false }
            else if Date().timeIntervalSince(lastClosedAt) > 0.25 { isOpen = true }
        } label: { label() }
            .buttonStyle(PlayerMenuChipStyle(circle: circle))
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                PopupPanel(items: items, close: { isOpen = false })
            }
            .onChange(of: isOpen) { now in
                if !now { lastClosedAt = Date() }
                onPresentationChanged(now)
            }
            .onDisappear { onPresentationChanged(false) }
            .sampledGlass()
    }
}

private struct PopupRow: View {
    let item: PopupItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(item.isSelected ? 1 : 0)
                    .frame(width: 12)
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 16)
                if let note = item.trailingNote {
                    Text(note).font(.system(size: 11)).foregroundStyle(Color.glassSecondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minWidth: 112, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering && !item.isDisabled ? Color.glassHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.4 : 1)
        .onHover { hovering = $0 }
    }
}

/// 菜单触发按钮：玻璃浮片（圆形或胶囊），按下时略缩。
struct PlayerMenuChipStyle: ButtonStyle {
    var circle: Bool
    func makeBody(configuration: Configuration) -> some View {
        Group {
            if circle {
                configuration.label.fixedSize().frame(width: 32, height: 32).playerChip(.circle, pressed: configuration.isPressed)
            } else {
                configuration.label.lineLimit(1).fixedSize().padding(.horizontal, 12).frame(height: 32).playerChip(.capsule, pressed: configuration.isPressed)
            }
        }
        .contentShape(Rectangle())
    }
}
