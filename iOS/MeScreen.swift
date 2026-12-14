import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftliliKit

struct MeScreen: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        Group {
            if let user = session.user {
                ProfileView(user: user)
            } else if session.isRestoring {
                ProgressView()
            } else {
                LoginScreen()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private enum MeLibraryTab: String, CaseIterable, Identifiable {
    case history = "历史记录"
    case watchLater = "稍后再看"
    case favorites = "我的收藏"
    var id: String { rawValue }
}

@MainActor
private final class MobileLibraryModel: ObservableObject {
    @Published var tab: MeLibraryTab = .history
    @Published private(set) var videos: [Video] = []
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published var selectedFolderID: Int64?
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = true
    @Published var errorMessage: String?

    private var historyMax: Int64 = 0
    private var historyViewAt = 0
    private var historyBusiness = ""
    private var page = 0
    private var generation = 0
    private var hasLoaded = false

    func loadInitialIfNeeded(user: AuthenticatedUser) async {
        guard !hasLoaded else { return }
        await reload(user: user)
    }

    func switchTab(_ next: MeLibraryTab, user: AuthenticatedUser) async {
        guard tab != next else { return }
        tab = next
        await reload(user: user)
    }

    func selectFolder(_ folderID: Int64, user: AuthenticatedUser) async {
        guard selectedFolderID != folderID else { return }
        selectedFolderID = folderID
        await reload(user: user, keepFolders: true)
    }

    func reload(user: AuthenticatedUser, keepFolders: Bool = false) async {
        generation += 1
        let reqGen = generation
        videos = []
        if !keepFolders && tab == .favorites { folders = [] }
        historyMax = 0; historyViewAt = 0; historyBusiness = ""; page = 0
        hasMore = true; errorMessage = nil
        isLoading = true
        defer { if reqGen == generation { isLoading = false } }

        do {
            if tab == .favorites, folders.isEmpty {
                let resp = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
                guard reqGen == generation else { return }
                guard resp.code == 0, let data = resp.data else {
                    throw APIError.server(code: resp.code, message: resp.message)
                }
                folders = data.list ?? []
                if selectedFolderID == nil || !folders.contains(where: { $0.id == selectedFolderID }) {
                    selectedFolderID = folders.first?.id
                }
            }
            try await fetchNextPage(reqGen: reqGen)
            if reqGen == generation { hasLoaded = true }
        } catch is CancellationError {
        } catch {
            if reqGen == generation { errorMessage = error.localizedDescription }
        }
    }

    func loadMoreIfNeeded(current: Video, user: AuthenticatedUser) async {
        guard current.id == videos.last?.id, hasMore, !isLoading, !isLoadingMore else { return }
        let reqGen = generation
        isLoadingMore = true
        defer { if reqGen == generation { isLoadingMore = false } }
        do {
            try await fetchNextPage(reqGen: reqGen)
        } catch {
            if reqGen == generation { hasMore = false }
        }
    }

    private func fetchNextPage(reqGen: Int) async throws {
        switch tab {
        case .history:
            let oldMax = historyMax, oldViewAt = historyViewAt, oldBiz = historyBusiness
            let resp = try await APIClient.shared.send(HistoryEndpoint(
                max: historyMax, viewAt: historyViewAt, business: historyBusiness, type: "archive"
            ))
            guard reqGen == generation else { return }
            guard resp.code == 0, let data = resp.data else {
                throw APIError.server(code: resp.code, message: resp.message)
            }
            let mapped = data.list.compactMap { item -> Video? in
                guard let bvid = item.history.bvid, !bvid.isEmpty else { return nil }
                let progressText = item.progress < 0 ? "已看完" : (item.progress > 0 ? "看到 \(Formatters.duration(item.progress))" : "")
                return Video(
                    id: bvid,
                    title: item.title,
                    creator: item.authorName,
                    views: progressText,
                    published: Formatters.relativeDate(item.viewAt),
                    duration: Formatters.duration(item.duration),
                    thumbnailURL: secureURL(item.cover),
                    ownerID: item.authorMid
                )
            }
            appendUnique(mapped)
            historyMax = data.cursor.max
            historyViewAt = data.cursor.viewAt
            historyBusiness = data.cursor.business
            let advanced = historyMax != oldMax || historyViewAt != oldViewAt || historyBusiness != oldBiz
            hasMore = !data.list.isEmpty && advanced

        case .watchLater:
            guard page == 0 else { hasMore = false; return }
            let resp = try await APIClient.shared.send(WatchLaterEndpoint())
            guard reqGen == generation else { return }
            guard resp.code == 0, let data = resp.data else {
                throw APIError.server(code: resp.code, message: resp.message)
            }
            let mapped = data.list.map { item in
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
            appendUnique(mapped)
            page = 1
            hasMore = false

        case .favorites:
            guard let folderID = selectedFolderID else { hasMore = false; return }
            let nextPage = page + 1
            let resp = try await APIClient.shared.send(FavoriteResourcesEndpoint(folderID: folderID, page: nextPage))
            guard reqGen == generation else { return }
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
            appendUnique(mapped)
            page = nextPage
            hasMore = data.hasMore && !medias.isEmpty
        }
    }

    private func appendUnique(_ fresh: [Video]) {
        var known = Set(videos.map(\.id))
        videos.append(contentsOf: fresh.filter { known.insert($0.id).inserted })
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
    @EnvironmentObject private var session: SessionModel
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @StateObject private var library = MobileLibraryModel()
    @State private var showLogoutConfirm = false

    var body: some View {
        ScrollView {
            profileHeader
            if library.tab == .favorites, !library.folders.isEmpty {
                folderStrip
            }
            if library.isLoading && library.videos.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else if let error = library.errorMessage, library.videos.isEmpty {
                VStack(spacing: 10) {
                    Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") { Task { await library.reload(user: user) } }.buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .padding(.horizontal, 24)
            } else if library.videos.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: emptyIcon)
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(emptyText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
            } else {
                VideoGridView(videos: library.videos) { video in
                    Task { await library.loadMoreIfNeeded(current: video, user: user) }
                }
                if library.isLoadingMore {
                    ProgressView().padding(20)
                } else if !library.hasMore {
                    Text("没有更多了")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(20)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // 顶部无背景条：液态玻璃标签胶囊直接悬浮在内容上方。
            let selectedIndex = MeLibraryTab.allCases.firstIndex(of: library.tab) ?? 0
            TabSwitcher(
                titles: MeLibraryTab.allCases.map(\.rawValue),
                progress: CGFloat(selectedIndex)
            ) { idx in
                let target = MeLibraryTab.allCases[idx]
                Task { await library.switchTab(target, user: user) }
            }
            .frame(maxWidth: 320)
            .padding(.leading, max(16, 12 + sidebarInset))
            .padding(.trailing, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: sidebarInset > 0 ? .leading : .center)
        }
        .refreshable { await library.reload(user: user) }
        .background(Color(.systemBackground))
        .task { await library.loadInitialIfNeeded(user: user) }
        .confirmationDialog("确定要退出当前账号吗？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { session.logOut() }
            Button("取消", role: .cancel) {}
        }
    }

    private var profileHeader: some View {
        HStack(spacing: 12) {
            CachedImage(url: user.avatarURL, placeholder: Color.secondary.opacity(0.2))
                .frame(width: 52, height: 52)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(user.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(user.vipTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Menu {
                Button {
                    Task { await library.reload(user: user) }
                } label: {
                    Label("刷新列表", systemImage: "arrow.clockwise")
                }
                Divider()
                Button(role: .destructive) {
                    showLogoutConfirm = true
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("账号操作")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var folderStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(library.folders) { folder in
                    let active = folder.id == library.selectedFolderID
                    Button {
                        Task { await library.selectFolder(folder.id, user: user) }
                    } label: {
                        Text("\(folder.title) (\(folder.mediaCount))")
                            .font(.footnote.weight(active ? .semibold : .regular))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(active ? Color("AccentColor") : Color(.secondarySystemFill), in: Capsule())
                            .foregroundStyle(active ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private var emptyIcon: String {
        switch library.tab {
        case .history: return "clock"
        case .watchLater: return "play.square.stack"
        case .favorites: return "star"
        }
    }

    private var emptyText: String {
        switch library.tab {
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
