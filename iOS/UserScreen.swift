import SwiftUI
import SwiftliliKit

// MARK: - 路由与环境

struct UserRoute: Hashable { let mid: Int64 }

private struct OpenUserKey: EnvironmentKey {
    static let defaultValue: @Sendable (Int64) -> Void = { _ in }
}

extension EnvironmentValues {
    /// 打开某个 UP 主的主页（点头像 / 昵称）。
    var openUser: @Sendable (Int64) -> Void {
        get { self[OpenUserKey.self] }
        set { self[OpenUserKey.self] = newValue }
    }
}

extension View {
    /// 把头像 / 昵称变成「点一下进对方主页」。`mid` 为空或 0 时不响应。
    @ViewBuilder func opensUserPage(_ mid: Int64?) -> some View {
        if let mid, mid > 0 { modifier(OpensUserPage(mid: mid)) } else { self }
    }
}

private struct OpensUserPage: ViewModifier {
    let mid: Int64
    @Environment(\.openUser) private var openUser
    func body(content: Content) -> some View {
        content.contentShape(Rectangle()).onTapGesture { openUser(mid) }
    }
}

// MARK: - 关注 / 取关（主页和关注列表共用）

enum FollowService {
    /// 关注相关错误码的可读解释。
    static func message(code: Int, fallback: String) -> String {
        switch code {
        case -101: return "请先登录后再关注"
        case -111: return "登录校验失败，请重新登录"
        case 22001: return "不能关注自己"
        case 22002: return "对方隐私设置不允许关注"
        case 22003: return "对方已将你拉黑"
        case 22009: return "关注已达上限"
        case 22013: return "该账号已注销"
        case 22014: return "已经关注过了"
        case 40061: return "用户不存在"
        default: return "操作失败（\(code)）：\(fallback)"
        }
    }

    /// 返回 nil = 成功；否则是错误提示。
    static func set(mid: Int64, follow: Bool) async -> String? {
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(ModifyRelationEndpoint(mid: mid, isFollow: follow, csrf: csrf))
            return response.code == 0 ? nil : message(code: response.code, fallback: response.message)
        } catch {
            return "请先登录后再操作"
        }
    }
}

// MARK: - 主页数据

@MainActor
final class MobileUserModel: ObservableObject {
    let mid: Int64
    @Published private(set) var profile: UserProfile?
    @Published private(set) var stat: UserStatPayload?
    @Published private(set) var relation: UserRelationPayload?
    @Published private(set) var videos: [Video] = []
    @Published private(set) var isLoadingProfile = true
    @Published private(set) var isLoadingStat = true
    @Published private(set) var isLoadingVideos = false
    @Published private(set) var hasMoreVideos = true
    @Published private(set) var videosError: String?
    @Published private(set) var profileError: String?
    @Published private(set) var isUpdatingRelation = false
    @Published var notice: String?
    private var page = 0
    private var started = false
    /// 只拉投稿、不拉资料时（「关注」页），卡片上的 UP 主名用它。
    var knownName = ""

    init(mid: Int64) { self.mid = mid }

    func start() async {
        guard !started else { return }
        started = true
        await reload()
    }

    func reload() async {
        isLoadingProfile = true; profileError = nil
        async let statTask: Void = loadStat()
        async let relationTask: Void = loadRelation()
        do {
            let items = try await WBISigner.shared.sign(["mid": String(mid)])
            let response = try await APIClient.shared.send(UserInfoEndpoint(signedItems: items))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            profile = data
        } catch is CancellationError {
        } catch {
            // acc/info 没登录常被风控拦掉：改用匿名可用的名片接口兜底，至少有昵称 / 头像 / 签名。
            if profile == nil,
               let card = try? await APIClient.shared.send(UserCardEndpoint(mid: mid)),
               card.code == 0, let data = card.data {
                profile = data.profile(mid: mid)
            } else if profile == nil {
                profileError = error.localizedDescription
            }
        }
        isLoadingProfile = false
        await loadVideos(reset: true)
        _ = await (statTask, relationTask)
    }

    private func loadStat() async {
        defer { isLoadingStat = false }
        if let r = try? await APIClient.shared.send(UserStatEndpoint(mid: mid)), r.code == 0 { stat = r.data }
    }

    private func loadRelation() async {
        if let r = try? await APIClient.shared.send(UserRelationEndpoint(mid: mid)), r.code == 0 { relation = r.data }
    }

    func loadMoreIfNeeded(current video: Video) async {
        guard video.id == videos.last?.id, hasMoreVideos, !isLoadingVideos else { return }
        await loadVideos(reset: false)
    }

    func loadVideos(reset: Bool) async {
        guard !isLoadingVideos else { return }
        isLoadingVideos = true; videosError = nil
        defer { isLoadingVideos = false }
        let next = reset ? 1 : page + 1
        do {
            let signed = try await WBISigner.shared.sign(UserVideosEndpoint.parameters(mid: mid, page: next, order: .pubdate, keyword: ""))
            let response = try await APIClient.shared.send(UserVideosEndpoint(signedItems: signed))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let name = profile?.name ?? knownName
            let mapped = data.list.vlist.map {
                Video(id: $0.bvid, title: $0.title, creator: name,
                      views: "\(Formatters.count($0.play))播放",
                      published: Formatters.relativeDate($0.created),
                      duration: $0.length,
                      thumbnailURL: URL(string: $0.pic.replacingOccurrences(of: "http://", with: "https://")),
                      ownerID: mid, danmaku: $0.videoReview, comments: $0.comment)
            }
            if reset { videos = [] }
            var known = Set(videos.map(\.id))
            videos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
            page = next
            let total = data.page?.count ?? 0
            hasMoreVideos = mapped.isEmpty ? false : (total > 0 ? videos.count < total : mapped.count >= 30)
        } catch is CancellationError {
        } catch {
            videosError = error.localizedDescription
        }
    }

    /// 关注 / 取关（先改界面，失败回滚）。
    func toggleFollow() async {
        guard !isUpdatingRelation else { return }
        let was = relation?.isFollowing ?? false
        isUpdatingRelation = true
        relation = UserRelationPayload(attribute: was ? 0 : 2, special: relation?.special)
        defer { isUpdatingRelation = false }
        if let error = await FollowService.set(mid: mid, follow: !was) {
            relation = UserRelationPayload(attribute: was ? 2 : 0, special: relation?.special)
            notice = error
        } else {
            notice = was ? "已取消关注" : "已关注"
            await loadStat()
        }
    }
}

// MARK: - 主页

/// UP 主主页：顶部资料（头像 / 昵称 / 签名 / 粉丝关注数 / 关注按钮）+ 投稿视频列表。
struct UserScreen: View {
    @StateObject private var model: MobileUserModel
    @EnvironmentObject private var session: SessionModel
    @Environment(\.openVideo) private var openVideo
    @State private var confirmUnfollow = false
    @StateObject private var collections: UserCollectionsModel
    @State private var showsCollections = false
    @Environment(\.openCollection) private var openCollection
    /// 资料卡可用宽度（不含右侧竖栏），窗口变化时跟着变。
    @State private var contentWidth: CGFloat?
    @ObservedObject private var padLayout = PadLayout.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sideBar = SafeInsets.hasSideStatusBar

    init(mid: Int64) {
        _model = StateObject(wrappedValue: MobileUserModel(mid: mid))
        _collections = StateObject(wrappedValue: UserCollectionsModel(mid: mid))
    }

    /// iPhone Duo 侧边状态栏时，系统导航栏下沿实测在 81pt（比直板机高），按 44pt 算头像会被标题栏盖住。
    private var barHeight: CGFloat {
        if SafeInsets.hasSideStatusBar { return 80 }
        return SafeInsets.top + (UIDevice.current.userInterfaceIdiom == .pad ? 50 : 44)
    }

    var body: some View {
        VideoCollection(
            videos: showsCollections ? collections.items.map(\.card) : model.videos,
            topInset: barHeight,
            header: AnyView(headerCard),
            headerHeight: headerHeight,
            footer: footer,
            onNearEnd: { video in
                Task {
                    if video.isCollection { await collections.loadMore() } else { await model.loadMoreIfNeeded(current: video) }
                }
            },
            onSelect: { video in
                if let collection = collections.collection(id: video.id) {
                    openCollection(CollectionRoute(collection: collection, ownerName: model.profile?.name ?? ""))
                } else { openVideo(video) }
            },
            onRetry: {
                Task {
                    if showsCollections { await collections.loadMore() } else { await model.loadVideos(reset: model.videos.isEmpty) }
                }
            },
            onRefresh: {
                if showsCollections { await collections.reload() } else { await model.reload() }
            },
            fadesOnlyStatusBar: true
        )
        .ignoresSafeArea()
        .background(Color(.systemBackground))
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { contentWidth = geo.size.width }
                    .onChange(of: geo.size.width) { contentWidth = $0 }
            }
        }
        // 返回按钮画在页面里，跟页面一起移动：系统导航栏的那个在真机上刚开始侧滑返回时会瞬移到屏幕边缘。
        // 不放导航标题，昵称就在下面的资料卡里。iPhone Duo 侧边状态栏时仍交给系统工具栏。
        .overlay(alignment: .topLeading) { if !SafeInsets.hasSideBack { backButton } }
        .sideControls($sideBar) { dismiss() }
        .task { await model.start() }
        .confirmationDialog("确定不再关注 \(model.profile?.name ?? "TA") 吗？", isPresented: $confirmUnfollow, titleVisibility: .visible) {
            Button("取消关注", role: .destructive) { Task { await model.toggleFollow() } }
            Button("再想想", role: .cancel) {}
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("好") {}
        }
    }

    private var backButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .modifier(FloatingGlassCircle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.top, SafeInsets.top)
        .ignoresSafeArea(edges: .top)
        .accessibilityLabel("返回")
    }

    /// 资料卡高度固定（不让列表按"估算高度"自适应）。
    ///
    /// 自适应的头部格子在 `reconfigure`（每次模型更新都会触发）和滑出顶栏时会重新测量高度，
    /// 测量值来回变，整个列表被一上一下地推——和"我的"页以前的毛病一样，头像及描边也跟着错位动画。
    private var headerHeight: CGFloat {
        let sign = model.profile?.sign.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var height: CGFloat = 8 + 72 + 12 + (4 + UIFont.preferredFont(forTextStyle: .headline).lineHeight.rounded(.up)) + 4
        if !sign.isEmpty {
            let font = UIFont.preferredFont(forTextStyle: .footnote)
            let lineHeight = font.lineHeight.rounded(.up)
            // 与签名实际的排版宽度一致（扣掉右侧竖栏和左右边距），多留的行会让下面的网格先后错开。
            let width = (contentWidth ?? (DeviceLayout.window?.bounds.width ?? 0) - SafeInsets.right) - 32
            let rect = (sign as NSString).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil)
            let lines = min(4, max(1, (rect.height / lineHeight).rounded(.up)))
            height += 12 + lines * lineHeight
        } else if isPending {
            height += 12 + UIFont.preferredFont(forTextStyle: .footnote).lineHeight.rounded(.up)
        }
        return height
    }

    /// 未登录时取这个页面的数据，经常被 B 站风控拦下（请求过于频繁 / 数据缺失）。
    /// 错误文案如实说明原因，并保留「重试」；已登录时仍显示原始错误。
    private func displayError(_ raw: String) -> String {
        guard session.user == nil else { return raw }
        return "未登录时 B 站可能触发风控，限制了这个页面的访问（\(raw)）。可以点击重试，或登录后再试。"
    }

    private var footer: VideoCollectionFooter {
        if let error = model.profileError, model.profile == nil { return .message(displayError(error), retryable: true) }
        if showsCollections {
            if let error = collections.errorMessage { return .message(displayError(error), retryable: true) }
            if !collections.hasLoaded || (collections.isLoading && collections.items.isEmpty) { return .loading }
            if collections.items.isEmpty { return .message("还没有合集", retryable: false) }
            if collections.isLoading { return .loading }
            return collections.hasMore ? .none : .end("没有更多了")
        }
        if model.isLoadingProfile || (model.isLoadingVideos && model.videos.isEmpty) { return .loading }
        if let error = model.videosError { return .message(displayError(error), retryable: true) }
        if model.videos.isEmpty { return .message("还没有投稿视频", retryable: false) }
        if model.isLoadingVideos { return .loading }
        return model.hasMoreVideos ? .none : .end("没有更多了")
    }

    // MARK: 资料卡

    /// 资料还没到：按有签名（一行）的版式占位。
    private var isPending: Bool { model.profile == nil && model.profileError == nil }

    private var headerCard: some View {
        let profile = model.profile
        let face = profile.flatMap { URL(string: $0.face.replacingOccurrences(of: "http://", with: "https://")) }
        let isSelf = session.user?.id == model.mid
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                CachedImage(url: face, placeholder: Color.secondary.opacity(0.18))
                    .frame(width: 72, height: 72).clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 5) {
                    if isPending { SkeletonLine(.title3, width: 130).skeleton() }
                    else { Text(profile?.name ?? " ").font(.title3.weight(.bold)).lineLimit(1) }
                    if isPending { SkeletonLine(.caption2, width: 36).padding(.vertical, 1.5).skeleton() }
                    if let profile {
                        HStack(spacing: 8) {
                            LevelBadge(level: profile.level, isSeniorMember: profile.isSeniorMember, height: 14)
                            if let title = profile.officialRoleTitle {
                                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    if let stat = model.stat {
                        Text("\(Formatters.count(stat.follower)) 粉丝 · \(Formatters.count(stat.following)) 关注")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize()
                    } else if model.isLoadingStat {
                        SkeletonLine(.footnote, width: 140).skeleton()
                    }
                }
                Spacer(minLength: 0)
                if !isSelf, profile != nil { followButton }
                else if !isSelf, isPending { SkeletonBar(width: 62, height: 34, radius: 17).skeleton() }
            }
            if let sign = profile?.sign.trimmingCharacters(in: .whitespacesAndNewlines), !sign.isEmpty {
                Text(sign).font(.footnote).foregroundStyle(.secondary).lineLimit(4)
            } else if isPending {
                SkeletonLine(.footnote, width: 240).skeleton()
            }
            HStack(spacing: 18) {
                sectionButton("投稿视频", collections: false)
                sectionButton("合集", collections: true)
                Spacer()
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: headerHeight, alignment: .top)
    }

    /// 两个文字按钮切换投稿和合集（和「追番 / 追剧」一样）。
    private func sectionButton(_ title: String, collections isCollections: Bool) -> some View {
        Button {
            showsCollections = isCollections
            if isCollections { Task { await collections.loadIfNeeded() } }
        } label: {
            Text(title).font(.headline)
                .foregroundStyle(showsCollections == isCollections ? Color.primary : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(showsCollections == isCollections ? .isSelected : [])
    }

    private var followButton: some View {
        let following = model.relation?.isFollowing ?? false
        return Button {
            guard session.user != nil else { model.notice = "请先登录后再关注"; return }
            if following { confirmUnfollow = true } else { Task { await model.toggleFollow() } }
        } label: {
            Text(following ? (model.relation?.isMutual == true ? "互相关注" : "已关注") : "关注")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(following ? Color.secondary : Color.white)
                .padding(.horizontal, 16).frame(height: 34)
                .background(following ? Color.secondary.opacity(0.16) : Color("AccentColor"), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.isUpdatingRelation)
        .accessibilityLabel(following ? "取消关注" : "关注")
    }
}

// MARK: - 我的关注

@MainActor
final class MobileFollowingsModel: ObservableObject {
    @Published private(set) var users: [FollowingUser] = []
    @Published private(set) var total = 0
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasLoaded = false
    @Published var notice: String?
    private let mid: Int64
    private var page = 0
    private var hasMore = true

    init(mid: Int64) { self.mid = mid }

    func loadMoreIfNeeded(current: FollowingUser? = nil) async {
        if let current, current.id != users.last?.id { return }
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false; hasLoaded = true }
        #if DEBUG
        // 调试：`-debugFollowingMid` 用假名单（关注接口必须登录），每页 20 个、共 100 个。
        if ProcessInfo.processInfo.arguments.contains("-debugFollowingMid") {
            try? await Task.sleep(for: .seconds(0.5))
            await DebugSlowLoad.wait()
            let json = (0..<20).map { n -> String in
                let id = page == 0 && n == 0 ? mid : Int64(1000 + page * 20 + n)
                return "{\"mid\":\(id),\"uname\":\"测试UP \(page * 20 + n + 1)\",\"face\":\"\",\"sign\":\"签名\"}"
            }.joined(separator: ",")
            do { users += try JSONDecoder().decode([FollowingUser].self, from: Data("[\(json)]".utf8)) } catch { errorMessage = "\(error)" }
            page += 1; total = 100; hasMore = page < 5
            return
        }
        #endif
        do {
            let next = page + 1
            let response = try await APIClient.shared.send(FollowingsEndpoint(mid: mid, page: next))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let known = Set(users.map(\.id))
            users.append(contentsOf: data.list.filter { !known.contains($0.id) })
            total = data.total
            page = next
            hasMore = users.count < data.total && !data.list.isEmpty
        } catch is CancellationError {
        } catch { errorMessage = error.localizedDescription }
    }

    func reload() async {
        users = []; page = 0; hasMore = true; total = 0
        await loadMoreIfNeeded()
    }

    func unfollow(_ user: FollowingUser) async {
        if let error = await FollowService.set(mid: user.mid, follow: false) { notice = error; return }
        users.removeAll { $0.id == user.id }
        total = max(0, total - 1)
    }
}

/// 我的关注：列表里点人进主页，点「已关注」可取消关注。
struct FollowingsScreen: View {
    @StateObject private var model: MobileFollowingsModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openUser) private var openUser
    @State private var pendingUnfollow: FollowingUser?

    init(mid: Int64) { _model = StateObject(wrappedValue: MobileFollowingsModel(mid: mid)) }

    var body: some View {
        NavigationStack {
            Group {
                if model.users.isEmpty {
                    emptyState
                } else {
                    RowCollection(items: model.users, estimatedHeight: 72, bottomInset: 20,
                                  footer: model.isLoading ? AnyView(rowsSkeleton(2)) : nil,
                                  onNearEnd: { Task { await model.loadMoreIfNeeded() } },
                                  onRefresh: { await model.reload() }) { user in
                        VStack(spacing: 0) {
                            row(user).padding(.horizontal, 16).padding(.vertical, 8)
                            Divider().padding(.leading, 76)
                        }
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle(model.total > 0 ? "我的关注 \(model.total)" : "我的关注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { if !model.hasLoaded { await model.loadMoreIfNeeded() } }
            .confirmationDialog("确定不再关注 \(pendingUnfollow?.uname ?? "TA") 吗？",
                                isPresented: Binding(get: { pendingUnfollow != nil }, set: { if !$0 { pendingUnfollow = nil } }),
                                titleVisibility: .visible) {
                Button("取消关注", role: .destructive) {
                    if let user = pendingUnfollow { Task { await model.unfollow(user) } }
                    pendingUnfollow = nil
                }
                Button("再想想", role: .cancel) { pendingUnfollow = nil }
            }
            .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("好") {}
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.isLoading || !model.hasLoaded {
            rowsSkeleton(14).frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else if let error = model.errorMessage {
            VStack(spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await model.reload() } }.buttonStyle(.bordered)
            }
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("还没有关注任何人").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func rowsSkeleton(_ count: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                MemberRowSkeleton().padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 76)
            }
        }
    }

    private func row(_ user: FollowingUser) -> some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
                // 等关注列表收起后再推进主页，避免在收起动画中途导航被吞掉。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openUser(user.mid) }
            } label: {
                HStack(spacing: 12) {
                    CachedImage(url: URL(string: user.face.replacingOccurrences(of: "http://", with: "https://")),
                                placeholder: Color.secondary.opacity(0.18))
                        .frame(width: 48, height: 48).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(user.uname).font(.body.weight(.medium)).lineLimit(1)
                        if !user.sign.isEmpty { Text(user.sign).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { pendingUnfollow = user } label: {
                Text("已关注").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Color.secondary.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }
}
