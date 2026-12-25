import SwiftUI
import SwiftliliKit

/// 「关注」页：关注的 UP 主 + 内容（原来的「动态」页和「关注」页合并）。
///
/// HIG：
/// - 宽屏（iPad、展开的 Duo）：左侧 UP 主列表（`sidebars.md` 的源列表 + `split-views.md` 的主从结构），右侧内容。
/// - 窄屏（iPhone）：UP 主收成顶部一行横向滑动的头像条（`scroll-views.md`：横向滚动嵌在纵向内容上方，头像露出一半提示可滑）。
/// - 选中某位 UP 主后，内容在「投稿 / 动态」两个相关子视图之间用分段控件切换（`segmented-controls.md`：
///   在相关的子视图间切换；两个分段、名词标签），默认「投稿」。
/// - 列表最前面的「全部」= 所有关注的人的动态流（原动态页），不分投稿 / 动态。
struct FollowingScreen: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.switchSection) private var switchSection

    /// 调试：`-debugFollowingMid UID` 用某个公开账号的关注列表看版面（模拟器没有登录态）。
    private static var debugMid: Int64? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugFollowingMid"), args.indices.contains(i + 1) { return Int64(args[i + 1]) }
        #endif
        return nil
    }

    var body: some View {
        Group {
            if let mid = Self.debugMid, !session.isRestoring {
                FollowingHub(mid: mid)
            } else if let user = session.user {
                FollowingHub(mid: user.id).id(user.id)
            } else if session.isRestoring {
                // 登录还在恢复：先按正常版面显示骨架屏。
                FollowingHub(mid: nil)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "person.2")
                        .font(.system(size: 42, weight: .light)).foregroundStyle(.tertiary)
                    Text("登录后查看关注的 UP 主").font(.headline)
                    Button("去登录") { switchSection(.me) }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.systemBackground))
        .toolbar(.hidden, for: .navigationBar)
    }
}


/// 选中项：全部动态流 / 某位 UP 主。
private enum FollowingSelection: Hashable, Sendable {
    case all
    case user(Int64)
}

/// 选中 UP 主后右侧显示的内容。
private enum FollowingPane: String, CaseIterable, Identifiable {
    case videos = "投稿", dynamics = "动态"
    var id: String { rawValue }
}

private struct FollowingHub: View {
    @StateObject private var list: MobileFollowingsModel
    @State private var selection: FollowingSelection?
    /// 「投稿 / 动态」两页：左右滑动和点分段都能切（与其他页面的标签切换一致）。
    @State private var paneIndex = 0
    @StateObject private var paneProgress = PagerProgress()
    /// 看过的 UP 主投稿 / 动态留着，切回来不用重新请求。
    @State private var videoModels: [Int64: MobileUserModel] = [:]
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @Environment(\.openUser) private var openUser

    /// nil = 登录还在恢复，只显示骨架屏，不请求也不响应点击。
    private let mid: Int64?
    init(mid: Int64?) {
        self.mid = mid
        _list = StateObject(wrappedValue: MobileFollowingsModel(mid: mid ?? 0))
    }

    /// UP 主名单还没到。
    private var isListPending: Bool { list.users.isEmpty && (list.isLoading || !list.hasLoaded) }
    /// 还没选中任何人、但很快会默认选第一位：内容区按「投稿」显示骨架屏。
    private var isSelectionPending: Bool { selection == nil && (isListPending || !list.users.isEmpty) }
    private var showsPanes: Bool { selectedUser != nil || isSelectionPending }

    private let wideThreshold: CGFloat = 700
    private var selectedUser: FollowingUser? {
        guard case .user(let mid)? = selection else { return nil }
        return list.users.first { $0.mid == mid }
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if geo.size.width >= wideThreshold { wide } else { narrow }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(mid != nil)
        // 单独的 Task：名单没到就切走标签页会取消 `.task`，但请求要拉完，否则回来是「还没有关注任何人」。
        .task { if mid != nil, !list.hasLoaded { await Task { await list.loadMoreIfNeeded() }.value } }
        .onChange(of: list.users.first?.mid) { first in
            // 默认进入第一位 UP 主的投稿。
            if selection == nil, let first { select(.user(first)) }
        }
        .alert(list.notice ?? "", isPresented: Binding(get: { list.notice != nil }, set: { if !$0 { list.notice = nil } })) {
            Button("好") {}
        }
    }

    private func select(_ new: FollowingSelection) {
        if case .user(let mid) = new, videoModels[mid] == nil { videoModels[mid] = MobileUserModel(mid: mid) }
        selection = new
    }

    // MARK: 宽屏：左列表 + 右内容

    private var barHeight: CGFloat { SafeInsets.top + 50 }
    private let paneHeaderHeight: CGFloat = 44

    private var wide: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                userColumn
                    .frame(width: 250)
                    .padding(.top, barHeight)
                Divider().padding(.top, barHeight)
                content(top: barHeight + (showsPanes ? paneHeaderHeight : 0), wide: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if showsPanes { paneHeader(selectedUser).padding(.top, barHeight) }
                    }
            }
            .ignoresSafeArea(edges: .vertical)

            TopScrim(height: SafeInsets.top + 64)
            // 与侧栏按钮同一条水平中线。
            Text("关注")
                .font(.title2.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 44)
                .padding(.leading, max(16, 12 + sidebarInset))
                .padding(.top, SafeInsets.barTop(height: 44))
                .allowsHitTesting(false)
        }
    }

    /// 右栏页头：名字 + 「投稿 / 动态」分段 + 主页入口。
    private func paneHeader(_ user: FollowingUser?) -> some View {
        HStack(spacing: 12) {
            if let user { Text(user.uname).font(.headline).lineLimit(1) } else { SkeletonBar(width: 110, height: 15).skeleton() }
            Spacer(minLength: 8)
            TabSwitcher(titles: FollowingPane.allCases.map(\.rawValue), progress: paneProgress) { paneIndex = $0 }
                .frame(width: 150, height: TabSwitcherView.height)
            if let user { profileButton(user) }
        }
        .padding(.horizontal, 16)
        .frame(height: paneHeaderHeight)
    }

    private func profileButton(_ user: FollowingUser) -> some View {
        Button { openUser(user.mid) } label: {
            HStack(spacing: 4) {
                Text("主页")
                Image(systemName: "chevron.right").imageScale(.small)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color("AccentColor"))
        .accessibilityLabel("\(user.uname) 的主页")
    }

    @ViewBuilder private var userColumn: some View {
        if list.users.isEmpty, !isListPending {
            emptyState.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            RowCollection(items: entries, key: { $0.id == selection }, margin: 8, rowSpacing: 2, estimatedHeight: 56,
                          contentTop: 8, bottomInset: 8,
                          footer: isListPending ? AnyView(UserColumnSkeleton()) : list.isLoading ? AnyView(ProgressView().padding(12)) : nil,
                          onNearEnd: loadMoreUsers, onRefresh: {
                await list.reload()
                if case .user(let mid)? = selection, !list.users.contains(where: { $0.mid == mid }) {
                    selection = list.users.first.map { .user($0.mid) } ?? .all
                }
            }) { entry in
                if let user = entry.user { row(user) } else { allRow }
            }
        }
    }

    /// 列表的条目：首项「全部动态」，后面是关注的 UP 主。
    private struct Entry: Identifiable {
        let user: FollowingUser?
        var id: FollowingSelection { user.map { .user($0.mid) } ?? .all }
    }
    private var entries: [Entry] { [Entry(user: nil)] + list.users.map { Entry(user: $0) } }
    private func loadMoreUsers() { Task { await list.loadMoreIfNeeded() } }

    private func sidebarRow<Icon: View>(selected: Bool, title: String, action: @escaping () -> Void,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon().frame(width: 40, height: 40)
                Text(title)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color("AccentColor") : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 56)
            .background(selected ? Color("AccentColor").opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var allRow: some View {
        sidebarRow(selected: selection == .all, title: "全部动态", action: { select(.all) }) {
            Image(systemName: "rectangle.stack.fill").font(.system(size: 17))
                .foregroundStyle(Color("AccentColor"))
                .frame(width: 40, height: 40)
                .background(Color("AccentColor").opacity(0.14), in: Circle())
        }
    }

    private func row(_ user: FollowingUser) -> some View {
        sidebarRow(selected: selection == .user(user.mid), title: user.uname, action: { select(.user(user.mid)) }) {
            CachedImage(url: URL(string: user.face.replacingOccurrences(of: "http://", with: "https://") + "@96w_96h_1c.webp"),
                        placeholder: Color.secondary.opacity(0.18), shimmers: true)
                .clipShape(Circle())
        }
    }

    // MARK: 窄屏：顶部头像条 + 内容

    private let stripHeight: CGFloat = 84
    private let segmentedBlock: CGFloat = 40

    private var narrow: some View {
        let stripTop = SafeInsets.barTop(height: stripHeight)
        let top = stripTop + stripHeight + (showsPanes ? segmentedBlock : 0)
        return ZStack(alignment: .top) {
            content(top: top)
            // 「全部」时筛选条在动态流里，毛玻璃由动态页画在它下面（画在这一层会把筛选条一起糊住）。
            if selection != .all { TopBlurBar(height: top + 8, solid: 0.8) }
            VStack(spacing: 8) {
                userStrip
                if showsPanes {
                    TabSwitcher(titles: FollowingPane.allCases.map(\.rawValue), progress: paneProgress) { paneIndex = $0 }
                        .padding(.horizontal, 14)
                }
            }
            .padding(.top, stripTop)
        }
    }

    private var userStrip: some View {
        RowCollection(items: entries, key: { $0.id == selection }, axis: .horizontal, itemWidth: 60, margin: 14, rowSpacing: 12,
                      footer: isListPending ? AnyView(UserStripSkeleton().padding(.leading, -2))
                          : list.isLoading ? AnyView(ProgressView().frame(width: 52, height: 52)) : nil,
                      onNearEnd: loadMoreUsers) { entry in
            if let user = entry.user {
                stripItem(title: user.uname, selected: selection == entry.id, action: { select(entry.id) }) {
                    CachedImage(url: URL(string: user.face.replacingOccurrences(of: "http://", with: "https://") + "@96w_96h_1c.webp"),
                                placeholder: Color.secondary.opacity(0.18), shimmers: true)
                        .frame(width: 52, height: 52).clipShape(Circle())
                }
            } else {
                stripItem(title: "全部", selected: selection == .all, action: { select(.all) }) {
                    Image(systemName: "rectangle.stack.fill").font(.system(size: 20))
                        .foregroundStyle(Color("AccentColor"))
                        .frame(width: 52, height: 52)
                        .background(Color("AccentColor").opacity(0.14), in: Circle())
                }
            }
        }
        .frame(height: stripHeight)
    }

    private func stripItem<Icon: View>(title: String, selected: Bool, action: @escaping () -> Void,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon()
                    .padding(2)
                    .overlay(Circle().strokeBorder(Color("AccentColor"), lineWidth: selected ? 2.5 : 0))
                Text(title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color("AccentColor") : Color.secondary)
                    .lineLimit(1)
                    .frame(width: 60)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 内容

    @ViewBuilder private func content(top: CGFloat, wide: Bool = false) -> some View {
        switch selection {
        case .none:
            if isSelectionPending { videosSkeleton(top: top) } else { emptyState.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity) }
        case .all:
            DynamicScreen(embeddedTop: top,
                          backdrop: wide ? nil : AnyView(TopBlurBar(height: top + TabSwitcherView.height + 16, solid: 0.75)))
                .id("all")
        case .user(let mid):
            if let model = videoModels[mid], let user = list.users.first(where: { $0.mid == mid }) {
                PagerRepresentable(
                    pages: [
                        AnyView(FollowingVideos(model: model, name: user.uname, topInset: top)),
                        AnyView(DynamicScreen(hostMid: mid, embeddedTop: top))
                    ],
                    selection: $paneIndex,
                    progress: paneProgress
                )
                .id("u\(mid)")
            } else { videosSkeleton(top: top) }
        }
    }

    private func videosSkeleton(top: CGFloat) -> some View { VideoCollection(videos: [], topInset: top, footer: .loading) }

    @ViewBuilder private var emptyState: some View {
        if let error = list.errorMessage {
            VStack(spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await list.reload() } }.buttonStyle(.bordered)
            }
        } else {
            Text("还没有关注任何人").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// UP 主的投稿（复用 `VideoCollection`）。页头由外层的「投稿 / 动态」分段负责。
private struct FollowingVideos: View {
    @ObservedObject var model: MobileUserModel
    let name: String
    let topInset: CGFloat
    @Environment(\.openVideo) private var openVideo

    var body: some View {
        VideoCollection(
            videos: model.videos,
            topInset: topInset,
            footer: footer,
            onNearEnd: { video in Task { await model.loadMoreIfNeeded(current: video) } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await model.loadVideos(reset: model.videos.isEmpty) } },
            onRefresh: { await model.loadVideos(reset: true) }
        )
        .task {
            model.knownName = name
            if model.videos.isEmpty { await model.loadVideos(reset: true) }
        }
    }

    private var footer: VideoCollectionFooter {
        if let error = model.videosError { return .message(error, retryable: true) }
        if model.isLoadingVideos { return .loading }
        if model.videos.isEmpty { return model.hasMoreVideos ? .loading : .message("还没有投稿视频", retryable: false) }
        return model.hasMoreVideos ? .none : .end("没有更多了")
    }
}


/// 顶部控件（头像条 / 标签切换器）的背景：毛玻璃，从上到下平滑地变透明。
/// 原来只有一层渐变色，下面的卡片文字 / 封面直接透出来，和头像、名字叠在一起看不清。
struct TopBlurBar: View {
    var height: CGFloat
    /// 从顶部起保持实色的比例。控件行靠下的页面（头像条、数据栏）要调大，否则内容会透到文字后面。
    var solid: Double = 0.5

    /// 实色段以下沿 S 形曲线淡出；色标取得密，才看不出分界。
    private var fade: [Gradient.Stop] {
        (0...24).map { i in
            let t = Double(i) / 24
            let x = min(max((t - solid) / (1 - solid), 0), 1)
            return .init(color: .black.opacity(1 - x * x * x * (x * (x * 6 - 15) + 10)), location: t)
        }
    }

    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(LinearGradient(stops: fade, startPoint: .top, endPoint: .bottom))
            .overlay(Color(.systemBackground).opacity(0.25).mask(
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)))
            .frame(height: height)
            .frame(maxWidth: .infinity)
            // 左右也铺出安全区：iPhone Duo 的系统状态栏 / 标签栏占右侧一列，背景不能在那里断开。
            .ignoresSafeArea(edges: [.top, .horizontal])
            .allowsHitTesting(false)
    }
}
