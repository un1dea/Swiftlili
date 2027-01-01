import AppKit
import SwiftUI
import SwiftliliKit

/// 侧栏「追番」：账号的追番 / 追剧列表。分类和状态筛选在窗口工具栏里。
struct BangumiFollowsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var model = BangumiFollowListModel.shared
    @State private var message: String?

    var body: some View {
        BangumiPosterGrid(
            cards: model.cards,
            skeletonCount: model.isLoading ? (model.items.isEmpty ? 24 : 6) : 0,
            // 和视频网格一样，第一排与工具栏之间留出间距。
            header: AnyView(Color.clear.frame(height: 12)),
            onNearEnd: { Task { await model.loadMore() } },
            onOpen: { appState.openBangumi($0.seasonID) },
            menu: menu)
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .center) { status }
            .background(AppTheme.background)
            .task(id: appState.user?.id) { await model.appear(mid: appState.user?.id) }
            .onChange(of: appState.refreshTick) { _ in Task { await model.reload() } }
            .alert("操作失败", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(message ?? "") }
    }

    @ViewBuilder private var status: some View {
        if appState.user == nil, !appState.isRestoringSession {
            VStack(spacing: 10) {
                BangumiEmptyView(symbol: "person.crop.circle", text: "登录后查看追番和追剧")
                Button("登录…") { appState.isShowingLogin = true }.buttonStyle(.pillProminent)
            }
        } else if model.items.isEmpty, !model.isLoading {
            if let error = model.errorMessage {
                BangumiErrorView(message: error) { Task { await model.reload() } }
            } else {
                BangumiEmptyView(symbol: "tv", text: model.filter.map { "没有标记为「\($0.title)」的内容" } ?? "还没有\(model.kind.title)")
            }
        }
    }

    private func menu(_ card: BangumiCard) -> NSMenu? {
        guard let item = model.items.first(where: { $0.id == card.seasonID }) else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "打开详情", icon: .details) { appState.openBangumi(item.id) })
        menu.addItem(.separator())
        for status in BangumiFollowStatus.allCases {
            let entry = ClosureMenuItem(title: "标记为\(status.title)", icon: status.icon) { perform(.status(status), item.id) }
            entry.state = item.status == status ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(ClosureMenuItem(title: "取消\(model.kind.title)", icon: .unfollow) { perform(.unfollow, item.id) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "拷贝链接", icon: .link) { BangumiLink.copy(item.id) })
        menu.addItem(ClosureMenuItem(title: "在浏览器中打开", icon: .browser) { NSWorkspace.shared.open(BangumiLink.url(item.id)) })
        return menu
    }

    private func perform(_ action: BangumiFollowActionEndpoint.Action, _ seasonID: Int64) {
        Task {
            do { _ = try await model.perform(action, seasonID: seasonID) }
            catch { message = error.localizedDescription }
        }
    }
}

/// 工具栏：「追番 | 追剧」+ 状态筛选。
struct BangumiFollowToolbarTabs: View {
    @ObservedObject private var model = BangumiFollowListModel.shared

    var body: some View {
        if #available(macOS 26.0, *) {
            content(height: 32)
        } else {
            content(height: 28).glassSurface(.control, in: .control(height: 32))
        }
    }

    private func content(height: CGFloat) -> some View {
        HStack(spacing: 8) {
            FullWidthSegmented(options: BangumiFollowKind.allCases.map { ($0.title, $0) }, selection: $model.kind,
                               height: height, showsTrack: false, fitsContent: true, maxWidth: 200)
            FilterMenu(name: "状态",
                       options: [("全部状态", BangumiFollowStatus?.none)] + BangumiFollowStatus.allCases.map { ($0.title, Optional($0)) },
                       selection: $model.filter, symbol: "line.3.horizontal.decrease", showsTrack: false, height: height)
                .padding(2)
        }
    }
}

/// 详情页 / 播放页的「追番」按钮：没追时直接追上，追了以后弹菜单改状态或取消。
struct BangumiFollowButton: View {
    enum Style { case hero, pill }
    let seasonID: Int64
    let seasonType: Int
    var style: Style = .pill
    var onMessage: (String) -> Void = { _ in }

    @EnvironmentObject private var appState: AppState
    @StateObject private var state = BangumiFollowState()

    private var name: String { BangumiFollowKind(seasonType: seasonType).title }
    private var title: String { state.status == nil ? name : "已\(name)" }

    var body: some View {
        Group {
            switch style {
            case .hero:
                Button(action: tapped) {
                    Label(title, systemImage: state.status == nil ? "plus" : "checkmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 18).frame(height: 36)
                        .glassSurface(.control, in: .capsule, interactive: true).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            case .pill:
                Button(title, action: tapped)
                    .buttonStyle(PillButtonStyle(kind: state.status == nil ? .prominent : .normal,
                                                 fixedHeight: VideoActionItem.height, fill: .glassFillQuiet))
                    .fixedSize()
            }
        }
        .disabled(state.isBusy)
        .accessibilityLabel(state.status.map { "\(title)，\($0.title)" } ?? title)
        .task(id: "\(seasonID)-\(appState.user?.id ?? 0)") {
            await state.load(seasonID: appState.user == nil ? nil : seasonID)
        }
    }

    private func tapped() {
        guard appState.user != nil else { appState.isShowingLogin = true; return }
        guard let current = state.status else { perform(.follow); return }
        let menu = NSMenu()
        for status in BangumiFollowStatus.allCases {
            let entry = ClosureMenuItem(title: status.title) { perform(.status(status)) }
            entry.state = current == status ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "取消\(name)") { perform(.unfollow) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func perform(_ action: BangumiFollowActionEndpoint.Action) {
        Task {
            do {
                let message = try await state.perform(action)
                if !message.isEmpty { onMessage(message) }
            } catch {
                onMessage(error.localizedDescription)
            }
        }
    }
}
