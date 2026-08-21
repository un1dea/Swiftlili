import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    var showsBrand = true
    var reservesWindowControlsArea = false

    private let groups: [[AppDestination]] = [
        [.home, .popular, .dynamic],
        [.search],
        [.watchLater, .favorites, .history],
        [.following]
    ]

    var body: some View {
        VStack(spacing: 0) {
            if reservesWindowControlsArea {
                Color.clear.frame(height: Metrics.windowControlsInset)
            }
            if showsBrand { brand }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 4) {
                            ForEach(group) { item in navigationButton(item) }
                        }
                        if group != groups.last { Divider().padding(.horizontal, 12) }
                    }
                }
                .padding(.vertical, 8)
            }
            navigationButton(.settings)
                .padding(8)
        }
        .background(SidebarWindowMaterial())
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle.fill")
                .font(.title2).foregroundStyle(Color.accentColor)
            if !appState.isSidebarCollapsed {
                Text(AppEnvironment.displayName)
                    .font(.headline)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, appState.isSidebarCollapsed ? 24 : 78)
        .padding(.trailing, 18)
        .frame(height: Metrics.toolbarHeight)
    }

    private func navigationButton(_ item: AppDestination) -> some View {
        let isSelected = appState.sidebarSelection == item
        return Button {
            if item == .following { appState.selectedUserMID = nil }
            appState.selection = item
            if item == .search { appState.focusSearch() }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: item.symbol).frame(width: 22)
                if !appState.isSidebarCollapsed {
                    Text(item.title)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    Spacer()
                }
            }
            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.accentColor : AppTheme.primaryText)
            .padding(.horizontal, appState.isSidebarCollapsed ? 17 : 16)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .padding(.horizontal, 8)
    }
}

private struct SidebarWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}
