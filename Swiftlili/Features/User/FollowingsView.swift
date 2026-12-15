import SwiftUI
import SwiftliliKit

/// 「我的关注」。每个人是"头像 + 名字 + 签名"的一行：文字为主的内容用列表，而不是卡片网格
/// （`lists-and-tables.md`："Prefer displaying text in a list or table"）。
/// 与「动态」页同一条阅读列宽；人多时顶部有一个筛选框（只筛已加载的）。
struct FollowingsView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: FollowingsViewModel
    @State private var filter = ""

    private let columnWidth: CGFloat = 680

    init(mid: Int64) { _model = StateObject(wrappedValue: FollowingsViewModel(mid: mid)) }

    private var filtered: [FollowingUser] {
        let keyword = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return model.users }
        return model.users.filter {
            $0.uname.localizedCaseInsensitiveContains(keyword) || $0.sign.localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(filtered) { user in
                    row(user)
                        .onAppear {
                            guard user.id == model.users.last?.id else { return }
                            Task { await model.loadMoreIfNeeded(current: user) }
                        }
                    if user.id != filtered.last?.id { Divider().padding(.leading, 56) }
                }
                footer
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: columnWidth)
            .frame(maxWidth: .infinity)
            .backToTopButton()
        }
        .overlay { emptyOrLoading }
        .background(AppTheme.background)
        .task { await model.loadMoreIfNeeded() }
    }

    // MARK: 头部：数量 + 筛选

    @ViewBuilder private var header: some View {
        if model.total > 0 {
            HStack(spacing: 12) {
                Text("共关注 \(model.total) 位 UP 主")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if model.users.count > 8 { filterField }
            }
            .padding(.top, 6).padding(.bottom, 10)
        }
    }

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("筛选", text: $filter).textFieldStyle(.plain)
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("清空筛选")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 200, height: 28)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: 行

    private func row(_ user: FollowingUser) -> some View {
        Button { appState.openUser(user.mid) } label: {
            HStack(spacing: 12) {
                CachedAsyncImage.avatar(url: secureURL(user.face), pointSize: 40)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.uname).font(.system(size: 13, weight: .semibold))
                    Text(user.sign.isEmpty ? "这个人很神秘，什么都没有写" : user.sign)
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("打开主页") { appState.openUser(user.mid) }
            Button("复制主页链接") {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString("https://space.bilibili.com/\(user.mid)", forType: .string)
            }
        }
        .accessibilityLabel("\(user.uname)，\(user.sign.isEmpty ? "没有签名" : user.sign)")
    }

    // MARK: 状态

    @ViewBuilder private var footer: some View {
        if model.isLoading && !model.users.isEmpty {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 20)
        }
        if let error = model.errorMessage, !model.users.isEmpty {
            Button { Task { await model.loadMoreIfNeeded() } } label: {
                Label("\(error)，点击重试", systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(.plain)
        }
        if !filter.isEmpty && filtered.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
                Text("没有匹配「\(filter)」的已加载关注").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 60)
        }
    }

    @ViewBuilder private var emptyOrLoading: some View {
        if model.users.isEmpty {
            if model.isLoading {
                UserRowsSkeleton().padding(.top, 52)
            } else if let error = model.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                    Text("加载失败").font(.headline)
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("重试") { Task { await model.loadMoreIfNeeded() } }.buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "person.2").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                    Text("还没有关注任何人").font(.headline)
                }
            }
        }
    }

    private func secureURL(_ value: String) -> URL? {
        URL(string: value.replacingOccurrences(of: "http://", with: "https://"))
    }
}
