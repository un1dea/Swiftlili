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

    var body: some View {
        Group {
            if let user = session.user {
                FollowingHub(mid: user.id).id(user.id)
            } else if session.isRestoring {
                GlassLoadingView().frame(maxWidth: .infinity, maxHeight: .infinity)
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
private enum FollowingSelection: Hashable {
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

    init(mid: Int64) { _list = StateObject(wrappedValue: MobileFollowingsModel(mid: mid)) }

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
        .task { if !list.hasLoaded { await list.loadMoreIfNeeded() } }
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
                content(top: barHeight + (selectedUser == nil ? 0 : paneHeaderHeight))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if let user = selectedUser { paneHeader(user).padding(.top, barHeight) }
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
    private func paneHeader(_ user: FollowingUser) -> some View {
        HStack(spacing: 12) {
            Text(user.uname).font(.headline).lineLimit(1)
            Spacer(minLength: 8)
            TabSwitcher(titles: FollowingPane.allCases.map(\.rawValue), progress: paneProgress) { paneIndex = $0 }
                .frame(width: 150, height: TabSwitcherView.height)
            profileButton(user)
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
        if list.users.isEmpty {
            emptyState.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    allRow
                    ForEach(list.users) { user in
                        row(user).onAppear { Task { await list.loadMoreIfNeeded(current: user) } }
                    }
                    if list.isLoading { ProgressView().padding(12) }
                }
                .padding(8)
            }
            .refreshable {
                await list.reload()
                if case .user(let mid)? = selection, !list.users.contains(where: { $0.mid == mid }) {
                    selection = list.users.first.map { .user($0.mid) } ?? .all
                }
            }
        }
    }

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
                        placeholder: Color.secondary.opacity(0.18))
                .clipShape(Circle())
        }
    }

    // MARK: 窄屏：顶部头像条 + 内容

    private let stripHeight: CGFloat = 84
    private let segmentedBlock: CGFloat = 40

    private var narrow: some View {
        let stripTop = SafeInsets.barTop(height: stripHeight)
        let top = stripTop + stripHeight + (selectedUser == nil ? 0 : segmentedBlock)
        return ZStack(alignment: .top) {
            content(top: top)
            TopBlurBar(height: top + 8)
            VStack(spacing: 8) {
                userStrip
                if selectedUser != nil {
                    TabSwitcher(titles: FollowingPane.allCases.map(\.rawValue), progress: paneProgress) { paneIndex = $0 }
                        .padding(.horizontal, 14)
                }
            }
            .padding(.top, stripTop)
        }
    }

    private var userStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                stripItem(title: "全部", selected: selection == .all, action: { select(.all) }) {
                    Image(systemName: "rectangle.stack.fill").font(.system(size: 20))
                        .foregroundStyle(Color("AccentColor"))
                        .frame(width: 52, height: 52)
                        .background(Color("AccentColor").opacity(0.14), in: Circle())
                }
                ForEach(list.users) { user in
                    stripItem(title: user.uname, selected: selection == .user(user.mid), action: { select(.user(user.mid)) }) {
                        CachedImage(url: URL(string: user.face.replacingOccurrences(of: "http://", with: "https://") + "@96w_96h_1c.webp"),
                                    placeholder: Color.secondary.opacity(0.18))
                            .frame(width: 52, height: 52).clipShape(Circle())
                    }
                    .onAppear { Task { await list.loadMoreIfNeeded(current: user) } }
                }
                if list.isLoading { ProgressView().frame(width: 52, height: 52) }
            }
            .padding(.horizontal, 14)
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

    @ViewBuilder private func content(top: CGFloat) -> some View {
        switch selection {
        case .none:
            if list.users.isEmpty { emptyState.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity) } else { Color.clear }
        case .all:
            DynamicScreen(embeddedTop: top).id("all")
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
            } else { Color.clear }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if list.isLoading || !list.hasLoaded {
            GlassLoadingView()
        } else if let error = list.errorMessage {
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


/// 顶部头像条的背景：毛玻璃（内容从下面滚上来时被模糊），底边渐隐到透明，不留硬边。
/// 原来只有一层渐变色，下面的卡片文字 / 封面直接透出来，和头像、名字叠在一起看不清。
private struct TopBlurBar: View {
    var height: CGFloat

    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.82),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom)
            )
            .overlay(Color(.systemBackground).opacity(0.25).mask(
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)))
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }
}
