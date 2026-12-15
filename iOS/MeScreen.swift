import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftliliKit

struct MeScreen: View {
    @EnvironmentObject private var session: SessionModel
    @State private var showSettings = false

    var body: some View {
        Group {
            if let user = session.user {
                ProfileView(user: user, onSettings: { showSettings = true })
            } else if session.isRestoring {
                ProfileSkeleton()
            } else {
                LoginScreen()
                    .overlay(alignment: .topTrailing) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape").font(.system(size: 19))
                                .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4).padding(.trailing, 8)
                        .accessibilityLabel("设置")
                    }
            }
        }
        .sheet(isPresented: $showSettings) { MobileSettingsScreen() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private enum MeLibraryTab: Int, CaseIterable, Identifiable {
    case history = 0
    case watchLater = 1
    case favorites = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .history: "历史记录"
        case .watchLater: "稍后再看"
        case .favorites: "我的收藏"
        }
    }
}

@MainActor
private final class MobileLibraryModel: ObservableObject {
    @Published private(set) var historyVideos: [Video] = []
    @Published private(set) var watchLaterVideos: [Video] = []
    @Published private(set) var favoriteVideos: [Video] = []
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published var selectedFolderID: Int64?
    /// 历史记录类型筛选：all 全部 / archive 视频 / live 直播。
    @Published private(set) var historyFilter = "all"

    @Published private(set) var loadingTabs: Set<MeLibraryTab> = []
    @Published private(set) var loadingMoreTabs: Set<MeLibraryTab> = []
    @Published private(set) var loadedTabs: Set<MeLibraryTab> = []
    @Published private(set) var hasMoreTabs: [MeLibraryTab: Bool] = [.history: true, .watchLater: false, .favorites: true]
    @Published private(set) var errors: [MeLibraryTab: String] = [:]

    private var historyMax: Int64 = 0
    private var historyViewAt = 0
    private var historyBusiness = ""
    private var favoritePage = 0

    func videos(for tab: MeLibraryTab) -> [Video] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeUser") {   // DBGFAKE
            return (0..<60).map { Video(id: "BVfake\($0)", title: "调试视频标题 \($0) 一二三四五六七八九十", creator: "UP主", views: "1万播放", published: "1小时前", duration: "10:00", thumbnailURL: nil, ownerID: nil) }
        }
        #endif
        switch tab {
        case .history: return historyVideos
        case .watchLater: return watchLaterVideos
        case .favorites: return favoriteVideos
        }
    }

    func ensureLoaded(_ tab: MeLibraryTab, user: AuthenticatedUser) async {
        guard !loadedTabs.contains(tab), !loadingTabs.contains(tab) else { return }
        await reload(tab, user: user)
    }

    func selectHistoryFilter(_ filter: String, user: AuthenticatedUser) async {
        guard historyFilter != filter else { return }
        historyFilter = filter
        await reload(.history, user: user)
    }

    func selectFolder(_ folderID: Int64, user: AuthenticatedUser) async {
        guard selectedFolderID != folderID else { return }
        selectedFolderID = folderID
        await reload(.favorites, user: user, keepFolders: true)
    }

    /// `isRefresh`：下拉刷新时保留旧内容直到新的第一页回来（不先清空列表，避免闪一下空白 / 触发取消）。
    func reload(_ tab: MeLibraryTab, user: AuthenticatedUser, keepFolders: Bool = false, isRefresh: Bool = false) async {
        guard !loadingTabs.contains(tab) else { return }
        loadingTabs.insert(tab)
        errors.removeValue(forKey: tab)
        defer { loadingTabs.remove(tab) }

        do {
            switch tab {
            case .history:
                historyMax = 0; historyViewAt = 0; historyBusiness = ""
                if !isRefresh { historyVideos = [] }
                hasMoreTabs[.history] = true
                try await fetchHistoryPage()
            case .watchLater:
                if !isRefresh { watchLaterVideos = [] }
                let resp = try await APIClient.shared.send(WatchLaterEndpoint())
                guard resp.code == 0, let data = resp.data else {
                    throw APIError.server(code: resp.code, message: resp.message)
                }
                watchLaterVideos = data.list.map { item in
                    Video(
                        id: item.bvid,
                        title: item.title,
                        creator: item.owner.name,
                        views: "\(Formatters.count(item.stat.view))播放",
                        published: "",
                        duration: Formatters.duration(item.duration),
                        thumbnailURL: secureURL(item.pic),
                        ownerID: item.owner.mid,
                        danmaku: item.stat.danmaku,
                        comments: item.stat.reply
                    )
                }
                hasMoreTabs[.watchLater] = false
            case .favorites:
                if !keepFolders || folders.isEmpty {
                    let resp = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
                    guard resp.code == 0, let data = resp.data else {
                        throw APIError.server(code: resp.code, message: resp.message)
                    }
                    folders = data.list ?? []
                    if selectedFolderID == nil || !folders.contains(where: { $0.id == selectedFolderID }) {
                        selectedFolderID = folders.first?.id
                    }
                }
                favoritePage = 0
                if !isRefresh { favoriteVideos = [] }
                hasMoreTabs[.favorites] = true
                try await fetchFavoritesPage()
            }
            loadedTabs.insert(tab)
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errors[tab] = error.localizedDescription
        }
    }

    func loadMoreIfNeeded(_ tab: MeLibraryTab, current: Video) async {
        let list = videos(for: tab)
        guard current.id == list.last?.id,
              hasMoreTabs[tab] == true,
              !loadingTabs.contains(tab),
              !loadingMoreTabs.contains(tab) else { return }
        loadingMoreTabs.insert(tab)
        defer { loadingMoreTabs.remove(tab) }
        do {
            switch tab {
            case .history: try await fetchHistoryPage()
            case .favorites: try await fetchFavoritesPage()
            case .watchLater: hasMoreTabs[.watchLater] = false
            }
        } catch {
            hasMoreTabs[tab] = false
        }
    }

    private func fetchHistoryPage() async throws {
        let oldMax = historyMax, oldViewAt = historyViewAt, oldBiz = historyBusiness
        let resp = try await APIClient.shared.send(HistoryEndpoint(
            max: historyMax, viewAt: historyViewAt, business: historyBusiness, type: historyFilter
        ))
        guard resp.code == 0, let data = resp.data else {
            throw APIError.server(code: resp.code, message: resp.message)
        }
        let mapped = data.list.compactMap { item -> Video? in
            // 直播记录：点开进直播间。
            if item.history.business == "live", let room = item.history.oid {
                var live = Video(
                    id: "live:\(room)", title: item.title, creator: item.authorName,
                    views: item.liveStatus == 1 ? "直播中" : "未开播",
                    published: Formatters.relativeDate(item.viewAt), duration: "直播",
                    thumbnailURL: secureURL(item.cover), ownerID: item.authorMid)
                live.liveRoomID = room
                live.liveOffline = item.liveStatus != 1
                return live
            }
            guard let bvid = item.history.bvid, !bvid.isEmpty else { return nil }
            let progressText = item.progress < 0 ? "已看完" : (item.progress > 0 ? "看到 \(Formatters.duration(item.progress))" : "")
            var video = Video(
                id: bvid,
                title: item.title,
                creator: item.authorName,
                views: progressText,
                published: Formatters.relativeDate(item.viewAt),
                duration: Formatters.duration(item.duration),
                thumbnailURL: secureURL(item.cover),
                ownerID: item.authorMid
            )
            if item.progress > 0 { video.resumeSeconds = item.progress }
            if item.progress < 0 { video.watchedFraction = 1 }
            else if item.progress > 0, item.duration > 0 { video.watchedFraction = min(1, Double(item.progress) / Double(item.duration)) }
            return video
        }
        // 第一页（游标为空）整个替换；后续页追加。
        if oldMax == 0, oldViewAt == 0, oldBiz.isEmpty { historyVideos = [] }
        var known = Set(historyVideos.map(\.id))
        historyVideos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
        historyMax = data.cursor.max
        historyViewAt = data.cursor.viewAt
        historyBusiness = data.cursor.business
        let advanced = historyMax != oldMax || historyViewAt != oldViewAt || historyBusiness != oldBiz
        hasMoreTabs[.history] = !data.list.isEmpty && advanced
    }

    private func fetchFavoritesPage() async throws {
        guard let folderID = selectedFolderID else { hasMoreTabs[.favorites] = false; return }
        let nextPage = favoritePage + 1
        let resp = try await APIClient.shared.send(FavoriteResourcesEndpoint(folderID: folderID, page: nextPage))
        guard resp.code == 0, let data = resp.data else {
            throw APIError.server(code: resp.code, message: resp.message)
        }
        let medias = data.medias ?? []
        let mapped = medias.map { item in
            Video(
                id: item.bvid,
                title: item.title,
                creator: item.upper.name,
                views: "\(Formatters.count(item.cntInfo.play))播放",
                published: "",
                duration: Formatters.duration(item.duration),
                thumbnailURL: secureURL(item.cover),
                ownerID: item.upper.mid,
                danmaku: item.cntInfo.danmaku
            )
        }
        if nextPage == 1 { favoriteVideos = [] }
        var known = Set(favoriteVideos.map(\.id))
        favoriteVideos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
        favoritePage = nextPage
        hasMoreTabs[.favorites] = data.hasMore && !medias.isEmpty
    }

    private func secureURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { return URL(string: "https:\(s)") }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
}

private struct ProfileView: View {
    let user: AuthenticatedUser
    var onSettings: () -> Void = {}
    @EnvironmentObject private var session: SessionModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @StateObject private var library = MobileLibraryModel()
    @State private var tabIndex = 0
    @StateObject private var tabProgress = PagerProgress()
    @State private var showLogoutConfirm = false
    @State private var showFollowings = false

    private var currentTab: MeLibraryTab {
        MeLibraryTab(rawValue: tabIndex) ?? .history
    }

    var body: some View {
        // 头像昵称一行和标签切换器一起吸顶（都在状态栏下方，无通栏背景），三页可跟手左右滑动。
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: MeLibraryTab.allCases.map { tab in
                    AnyView(tabPage(tab).environment(\.openVideo, openVideo))
                },
                selection: $tabIndex,
                progress: tabProgress
            )
            .ignoresSafeArea()

            TopScrim(height: SafeInsets.top + 130)

            VStack(spacing: 10) {
                profileHeader
                if UIDevice.current.userInterfaceIdiom != .pad {
                    TabSwitcher(titles: MeLibraryTab.allCases.map(\.title), progress: tabProgress) { tabIndex = $0 }
                        .padding(.horizontal, 14)
                }
            }
            // iPad：头像一行与侧栏按钮在同一条水平中线上（头像 44pt，和按钮同高）。
            .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? SafeInsets.barTop(height: 44) : SafeInsets.top)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
        .task { await library.ensureLoaded(.history, user: user) }
        .onChange(of: tabIndex) { next in
            if let tab = MeLibraryTab(rawValue: next) {
                Task { await library.ensureLoaded(tab, user: user) }
            }
        }
        .sheet(isPresented: $showFollowings) { FollowingsScreen(mid: user.id) }
        .confirmationDialog("确定要退出当前账号吗？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { session.logOut() }
            Button("取消", role: .cancel) {}
        }
    }

    private func tabPage(_ tab: MeLibraryTab) -> some View {
        let videos = library.videos(for: tab)
        let isLoading = library.loadingTabs.contains(tab)
        let isLoadingMore = library.loadingMoreTabs.contains(tab)
        let hasMore = library.hasMoreTabs[tab] ?? false
        let error = library.errors[tab]

        let footer: VideoCollectionFooter = {
            if videos.isEmpty {
                // 还没开始加载的那一帧也算"加载中"（否则会先闪一下"列表为空"）→ 显示骨架屏。
                if isLoading || (!library.loadedTabs.contains(tab) && error == nil) { return .loading }
                if let error { return .message(error, retryable: true) }
                return .message(emptyText(for: tab), retryable: false)
            }
            if isLoadingMore { return .loading }
            return hasMore ? .none : .end("没有更多了")
        }()
        let strip: AnyView? = tab == .favorites && !library.folders.isEmpty ? AnyView(folderStrip)
            : (tab == .history ? AnyView(historyFilterStrip) : nil)
        return VideoCollection(
            videos: videos,
            topInset: UIDevice.current.userInterfaceIdiom == .pad ? 60 + SafeInsets.top : (strip == nil ? 98 : 96) + SafeInsets.top,
            header: strip,
            headerHeight: strip == nil ? nil : Self.listHeaderHeight,
            footer: footer,
            onNearEnd: { video in Task { await library.loadMoreIfNeeded(tab, current: video) } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await library.reload(tab, user: user) } },
            onRefresh: { await library.reload(tab, user: user, isRefresh: true) },
            context: tab == .watchLater ? .watchLater
                : (tab == .favorites ? (library.selectedFolderID.map { .favorites(folderID: $0) } ?? .normal) : .normal),
            onRemoved: { _ in Task { await library.reload(tab, user: user, isRefresh: true) } }
        )
        .ignoresSafeArea()
    }

    private var profileHeader: some View {
        HStack(spacing: 12) {
            CachedImage(url: user.avatarURL, placeholder: Color.secondary.opacity(0.2))
                .frame(width: 44, height: 44)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(user.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(user.vipTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if UIDevice.current.userInterfaceIdiom == .pad {
                // iPad（`toolbars.md`）：头像昵称在左、标签切换在右，同一行，省下一整行竖向空间给内容。
                TabSwitcher(titles: MeLibraryTab.allCases.map(\.title), progress: tabProgress) { tabIndex = $0 }
                    .frame(width: 320)
            }

            Menu {
                Button {
                    Task { await library.reload(currentTab, user: user) }
                } label: {
                    Label("刷新列表", systemImage: "arrow.clockwise")
                }
                Button { showFollowings = true } label: {
                    Label("我的关注", systemImage: "person.2")
                }
                Button { onSettings() } label: {
                    Label("设置", systemImage: "gearshape")
                }
                Divider()
                Button(role: .destructive) {
                    showLogoutConfirm = true
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            // 菜单默认按强调色（粉）着色，叠在 secondary 上就发淡；顶栏控件保持单色、对比足够（`liquid-glass.md`：标签保持单色）。
            .tint(.primary)
            .accessibilityLabel("账号操作")
        }
        .padding(.leading, max(14, 12 + sidebarInset))
        .padding(.trailing, 12)
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 0 : 6)
    }

    /// 列表头：左边一行安静的说明文字，右边一个下拉菜单按钮（`pull-down-buttons.md`：用菜单承载"同一列表的筛选"，
    /// 而不是再摆一排胶囊——那样会和上面的标签切换器抢同一种视觉形式）。
    private func listHeader<Option: Hashable>(
        caption: String, current: String, options: [(Option, String)], selected: Option, choose: @escaping (Option) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(caption).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Picker(selection: Binding(get: { selected }, set: { choose($0) })) {
                    ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
                } label: { EmptyView() }
            } label: {
                HStack(spacing: 4) {
                    Text(current).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("筛选")
        }
        .padding(.horizontal, 14)
        // 列表头高度固定为 `listHeaderHeight`（比 36 的内容矮 7pt，让行内文字上下各约 10pt）。
        // 以前用负的 bottom padding 抵掉，列表头是自适应高度的格子，负边距会让它的测量高度来回变，
        // 滑到它挪出顶栏的位置时整个列表被一上一下地推——所以改成固定高度、不再自适应。
        .frame(height: Self.listHeaderHeight, alignment: .top)
    }

    static let listHeaderHeight: CGFloat = 29

    private var historyFilterStrip: some View {
        let options = [("all", "全部"), ("archive", "视频"), ("live", "直播")]
        let current = options.first { $0.0 == library.historyFilter }?.1 ?? "全部"
        return listHeader(caption: "观看记录", current: current, options: options, selected: library.historyFilter) { value in
            Task { await library.selectHistoryFilter(value, user: user) }
        }
    }

    private var folderStrip: some View {
        let options = library.folders.map { ($0.id, "\($0.title)（\($0.mediaCount)）") }
        let current = options.first { $0.0 == library.selectedFolderID }?.1 ?? "选择收藏夹"
        return listHeader(caption: "收藏夹", current: current, options: options, selected: library.selectedFolderID ?? 0) { value in
            Task { await library.selectFolder(value, user: user) }
        }
    }

    private func emptyIcon(for tab: MeLibraryTab) -> String {
        switch tab {
        case .history: return "clock"
        case .watchLater: return "play.square.stack"
        case .favorites: return "star"
        }
    }

    private func emptyText(for tab: MeLibraryTab) -> String {
        switch tab {
        case .history: return "还没有观看记录"
        case .watchLater: return "稍后再看列表为空"
        case .favorites: return "这个收藏夹还没有视频"
        }
    }
}

/// 登录：短信验证码（手机本机就能完成）+ 扫码（给 iPad 用另一台手机扫）。
private struct LoginScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sms = "短信登录", qr = "扫码登录"
        var id: String { rawValue }
    }

    @EnvironmentObject private var session: SessionModel
    @StateObject private var sms = SMSLoginViewModel()
    @StateObject private var qr = LoginViewModel()
    @State private var mode: Mode = .sms
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("登录哔哩哔哩").font(.title2.weight(.semibold)).padding(.top, 24)
                // 扫码要用"另一台设备"的哔哩哔哩 App 扫：手机本机用不上，只在 iPad 上提供。
                if sizeClass == .regular {
                    BiliSegmentedPicker(items: Mode.allCases, title: \.rawValue, selection: $mode)
                        .frame(height: 32)
                }
                switch mode {
                case .sms: smsForm
                case .qr: qrCode
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { dismissKeyboard() }
        .onChange(of: mode) { value in
            if value == .qr { qr.start { session.user = $0 } } else { qr.stop() }
        }
        .onDisappear { qr.stop(); sms.stop() }
        .sheet(isPresented: Binding(get: { sms.captcha != nil }, set: { if !$0 { sms.captchaFinished(nil) } })) {
            if let captcha = sms.captcha {
                NavigationStack {
                    GeetestView(captcha: captcha) { sms.captchaFinished($0) }
                        .navigationTitle("安全验证")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { sms.captchaFinished(nil) } } }
                }
                .presentationDetents([.large])
            }
        }
    }

    private var smsForm: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Menu {
                        ForEach(SMSLoginViewModel.countryCodes, id: \.code) { item in
                            Button {
                                sms.cid = item.code
                            } label: {
                                if sms.cid == item.code {
                                    Label("\(item.name)  +\(item.code)", systemImage: "checkmark")
                                } else {
                                    Text("\(item.name)  +\(item.code)")
                                }
                            }
                        }
                    } label: {
                        Text("+\(sms.cid)").monospacedDigit()
                    }
                    Divider().frame(height: 18)
                    TextField("手机号", text: $sms.phone)
                        .keyboardType(.numberPad).textContentType(.telephoneNumber)
                        .onChange(of: sms.phone) { sms.phone = String($0.filter(\.isNumber).prefix(15)) }
                }
                .padding(.horizontal, 14).frame(height: 48)
                Divider()
                HStack(spacing: 10) {
                    TextField("验证码", text: $sms.code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .onChange(of: sms.code) { sms.code = String($0.filter(\.isNumber).prefix(6)) }
                    Button(sms.countdown > 0 ? "\(sms.countdown) 秒后重发" : "获取验证码") { sms.requestCode() }
                        .disabled(!sms.canRequestCode).monospacedDigit()
                }
                .padding(.horizontal, 14).frame(height: 48)
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                sms.login { session.user = $0 }
            } label: {
                HStack(spacing: 6) {
                    if sms.isBusy { ProgressView().tint(.white) }
                    Text("登录 / 注册").frame(maxWidth: .infinity)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!sms.canLogin)

            Text(sms.message ?? " ")
                .font(.callout).foregroundStyle(sms.messageIsError ? Color.red : .secondary)
                .multilineTextAlignment(.center)
            Text("未注册的手机号验证后将自动创建账号").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var qrCode: some View {
        VStack(spacing: 14) {
            Group {
                if let content = qr.qrContent, let image = qrImage(content) {
                    Image(uiImage: image).interpolation(.none).resizable().padding(14).background(Color.white)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            Text(qr.state.message).font(.callout).foregroundStyle(.secondary)
            switch qr.state {
            case .expired, .failure:
                Button("刷新二维码") { qr.start { session.user = $0 } }.buttonStyle(.borderedProminent)
            default: EmptyView()
            }
        }
        .onAppear { if qr.qrContent == nil { qr.start { session.user = $0 } } }
    }

    private func qrImage(_ content: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
