import SwiftUI
import SwiftliliKit

/// 「关注」页（仅 iPad）：左侧是关注的 UP 主，右侧是当前选中那位的投稿。与 tvOS 版同一种分栏结构。
struct FollowingScreen: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.switchSection) private var switchSection

    var body: some View {
        Group {
            if let user = session.user {
                FollowingSplit(mid: user.id).id(user.id)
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

private struct FollowingSplit: View {
    @StateObject private var list: MobileFollowingsModel
    @State private var selected: Int64?
    /// 看过的 UP 主投稿留着，切回来不用重新请求。
    @State private var videoModels: [Int64: MobileUserModel] = [:]
    @Environment(\.padSidebarButtonInset) private var sidebarInset

    init(mid: Int64) { _list = StateObject(wrappedValue: MobileFollowingsModel(mid: mid)) }

    private let barHeight = SafeInsets.top + 50

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                userColumn
                    .frame(width: 250)
                    .padding(.top, barHeight)
                Divider().padding(.top, barHeight)
                Group {
                    if let selected, let model = videoModels[selected],
                       let user = list.users.first(where: { $0.mid == selected }) {
                        FollowingVideos(model: model, name: user.uname, topInset: barHeight).id(selected)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .ignoresSafeArea(edges: .top)
        .task {
            if !list.hasLoaded { await list.loadMoreIfNeeded() }
        }
        .onChange(of: list.users.first?.mid) { first in
            if selected == nil, let first { select(first) }
        }
    }

    private func select(_ mid: Int64) {
        if videoModels[mid] == nil { videoModels[mid] = MobileUserModel(mid: mid) }
        selected = mid
    }

    @ViewBuilder private var userColumn: some View {
        if list.users.isEmpty {
            VStack(spacing: 10) {
                if list.isLoading || !list.hasLoaded {
                    GlassLoadingView()
                } else if let error = list.errorMessage {
                    Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") { Task { await list.reload() } }.buttonStyle(.bordered)
                } else {
                    Text("还没有关注任何人").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(list.users) { user in
                        row(user).onAppear { Task { await list.loadMoreIfNeeded(current: user) } }
                    }
                    if list.isLoading { ProgressView().padding(12) }
                }
                .padding(8)
            }
            .refreshable {
                await list.reload()
                if let first = list.users.first?.mid, !list.users.contains(where: { $0.mid == selected }) { select(first) }
            }
        }
    }

    private func row(_ user: FollowingUser) -> some View {
        let isSelected = user.mid == selected
        return Button { select(user.mid) } label: {
            HStack(spacing: 12) {
                CachedImage(url: URL(string: user.face.replacingOccurrences(of: "http://", with: "https://") + "@96w_96h_1c.webp"),
                            placeholder: Color.secondary.opacity(0.18))
                    .frame(width: 40, height: 40).clipShape(Circle())
                Text(user.uname)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color("AccentColor") : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 56)
            .background(isSelected ? Color("AccentColor").opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 右栏：某位 UP 主的投稿（复用 `VideoCollection`），顶部一行名字 + 主页入口。
private struct FollowingVideos: View {
    @ObservedObject var model: MobileUserModel
    let name: String
    let topInset: CGFloat
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openUser) private var openUser

    var body: some View {
        VideoCollection(
            videos: model.videos,
            topInset: topInset,
            header: AnyView(header),
            headerHeight: 44,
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

    private var header: some View {
        HStack {
            Text(name).font(.headline).lineLimit(1)
            Spacer(minLength: 12)
            Button { openUser(model.mid) } label: {
                HStack(spacing: 4) {
                    Text("主页")
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name) 的主页")
            .foregroundStyle(Color("AccentColor"))
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var footer: VideoCollectionFooter {
        if let error = model.videosError { return .message(error, retryable: true) }
        if model.isLoadingVideos { return .loading }
        if model.videos.isEmpty { return model.hasMoreVideos ? .loading : .message("还没有投稿视频", retryable: false) }
        return model.hasMoreVideos ? .none : .end("没有更多了")
    }
}
