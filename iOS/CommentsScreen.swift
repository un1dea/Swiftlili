import SwiftUI
import SwiftliliKit

/// 评论区（视频页的一个标签）：排序、分页累加、回复预览与展开、点赞。
/// 数据层 `CommentsViewModel` 与 macOS 版是同一份（`SwiftliliKit`）。
@MainActor
final class MobileCommentsModel: ObservableObject {
    let vm = CommentsViewModel()
    /// 手机上评论是"一直往下滚、不断加载"：把每一页累加起来（`vm` 自己一次只持有一页）。
    @Published private(set) var items: [Comment] = []
    @Published var message: String?
    @Published private(set) var hasLoaded = false
    private var subject: CommentSubject?
    private var seenRevision = -1

    var sort: CommentSort { vm.sort }
    var total: Int { vm.totalCount }
    var isLoading: Bool { vm.isLoading }
    var canLoadMore: Bool { vm.canGoToNextPage }
    var pageLimitReached: Bool { vm.isPageLimitReached }

    func load(aid: Int64) async {
        guard !hasLoaded else { return }
        subject = .video(aid: aid)
        await reload()
    }

    func reload(sort: CommentSort? = nil) async {
        guard let subject else { return }
        items = []; seenRevision = -1
        await vm.reload(subject: subject, sort: sort)
        absorb()
        hasLoaded = true
    }

    func loadMore() async {
        guard let subject, vm.canGoToNextPage, !vm.isLoading else { return }
        await vm.goToNextPage(subject: subject)
        absorb()
    }

    private func absorb() {
        guard seenRevision != vm.pageRevision else { return }
        seenRevision = vm.pageRevision
        var known = Set(items.map(\.id))
        let fresh = vm.displayComments.filter { known.insert($0.id).inserted }
        items.append(contentsOf: fresh)
        if let error = vm.errorMessage, items.isEmpty { message = error }
    }

    func replies(_ comment: Comment) -> [Comment] { vm.replies(for: comment) }
    func canLoadMoreReplies(_ comment: Comment) -> Bool { vm.canLoadMoreReplies(for: comment) }
    func isLoadingReplies(_ comment: Comment) -> Bool { vm.loadingReplyRoots.contains(comment.rpid) }

    func loadReplies(_ comment: Comment) async {
        guard let subject else { return }
        await vm.loadMoreReplies(subject: subject, root: comment)
        objectWillChange.send()
    }

    func like(_ comment: Comment) async {
        guard let subject else { return }
        do {
            try await vm.toggleLike(subject: subject, comment: comment)
            // 点赞改的是 `vm.comments`：同步回累加列表。
            let latest = Dictionary(uniqueKeysWithValues: vm.comments.map { ($0.id, $0) })
            items = items.map { latest[$0.id] ?? $0 }
        } catch {
            message = error.localizedDescription
        }
    }

    var errorText: String? { vm.errorMessage }
}

struct CommentsList: View {
    @ObservedObject var model: MobileCommentsModel
    let aid: Int64

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("排序", selection: Binding(get: { model.sort }, set: { value in
                    Task { await model.reload(sort: value) }
                })) {
                    ForEach(CommentSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 140)
                Spacer()
                if model.total > 0 { Text("\(Formatters.count(model.total)) 条").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)

            ForEach(model.items) { comment in
                CommentRowView(model: model, comment: comment)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .onAppear {
                        if comment.id == model.items.last?.id { Task { await model.loadMore() } }
                    }
                Divider().padding(.leading, 64)
            }
            footer
        }
        .task { await model.load(aid: aid) }
        .alert("提示", isPresented: Binding(get: { model.message != nil && !model.items.isEmpty },
                                          set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(model.message ?? "") }
    }

    @ViewBuilder private var footer: some View {
        if model.isLoading || !model.hasLoaded {
            ProgressView().frame(maxWidth: .infinity).padding(20)
        } else if let error = model.errorText, model.items.isEmpty {
            VStack(spacing: 8) {
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("重试") { Task { await model.reload() } }.buttonStyle(.bordered)
            }.frame(maxWidth: .infinity).padding(20)
        } else if model.items.isEmpty {
            Text("还没有评论").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
        } else if model.pageLimitReached {
            Text("登录后可查看更多评论").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(20)
        } else if !model.canLoadMore {
            Text("没有更多了").font(.footnote).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(20)
        }
    }
}

struct CommentRowView: View {
    @ObservedObject var model: MobileCommentsModel
    let comment: Comment
    @State private var showAllReplies = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            avatar(comment.member.avatar, size: 36)
            VStack(alignment: .leading, spacing: 6) {
                Text(comment.member.uname).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                CommentText(content: comment.content)
                if !comment.content.pictures.isEmpty { pictures }
                if !model.replies(comment).isEmpty || comment.replyCount > 0 { repliesBox }
                HStack(spacing: 16) {
                    Text(timeText).font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    Button { Task { await model.like(comment) } } label: {
                        Label(comment.like > 0 ? Formatters.count(comment.like) : "赞",
                              systemImage: comment.action == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .font(.caption)
                            .foregroundStyle(comment.action == 1 ? Color("AccentColor") : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var timeText: String {
        comment.replyControl?.timeDescription ?? Formatters.relativeDate(comment.ctime)
    }

    private var pictures: some View {
        let columns = [GridItem(.adaptive(minimum: 90, maximum: 140), spacing: 6)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(comment.content.pictures) { picture in
                AsyncImage(url: URL(string: picture.source.replacingOccurrences(of: "http://", with: "https://"))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.12) }
                }
                .frame(height: 100).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var repliesBox: some View {
        let shown = showAllReplies ? model.replies(comment) : Array(comment.replies.prefix(3))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(shown) { reply in
                (Text(reply.member.uname).font(.footnote.weight(.semibold)).foregroundColor(Color("AccentColor"))
                 + Text("：").font(.footnote)
                 + Text(reply.content.message).font(.footnote))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isLoadingReplies(comment) {
                ProgressView().controlSize(.small)
            } else if !showAllReplies && comment.replyCount > shown.count
                        || showAllReplies && model.canLoadMoreReplies(comment) {
                Button(showAllReplies ? "查看更多回复" : "共 \(comment.replyCount) 条回复 ›") {
                    showAllReplies = true
                    Task { await model.loadReplies(comment) }
                }
                .font(.footnote).buttonStyle(.plain).foregroundStyle(Color("AccentColor"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// 评论正文：文字 + 内嵌表情（`[doge]` 换成图片）。
struct CommentText: View {
    let content: Comment.Content
    @State private var images: [String: UIImage] = [:]

    var body: some View {
        Group {
            if content.emotes.isEmpty { Text(content.message) } else { composed }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: content.message) { await loadEmotes() }
    }

    private var composed: Text {
        var result = Text("")
        var rest = content.message[...]
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            let key = String(rest[open...close])
            result = result + Text(String(rest[..<open]))
            if let image = images[key] {
                let height: CGFloat = (content.emotes[key]?.size ?? 1) == 1 ? 20 : 36
                result = result + Text(Image(uiImage: image.scaled(toHeight: height)))
            } else {
                result = result + Text(key).foregroundColor(.secondary)
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + Text(String(rest))
    }

    private func loadEmotes() async {
        for (key, emote) in content.emotes where images[key] == nil {
            guard let url = URL(string: emote.url.replacingOccurrences(of: "http://", with: "https://")) else { continue }
            if let cached = EmoteCache.shared.object(forKey: url as NSURL) { images[key] = cached; continue }
            if let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) {
                EmoteCache.shared.setObject(image, forKey: url as NSURL)
                images[key] = image
            }
        }
    }
}

private enum EmoteCache {
    nonisolated(unsafe) static let shared: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>(); cache.countLimit = 300; return cache
    }()
}

private extension UIImage {
    /// `Text(Image)` 按位图的点尺寸排版：先缩到目标高度。
    func scaled(toHeight height: CGFloat) -> UIImage {
        guard size.height > 0 else { return self }
        let target = CGSize(width: size.width * height / size.height, height: height)
        return UIGraphicsImageRenderer(size: target).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}

@ViewBuilder
func avatar(_ urlString: String, size: CGFloat) -> some View {
    AsyncImage(url: URL(string: urlString.replacingOccurrences(of: "http://", with: "https://"))) { phase in
        if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.2) }
    }
    .frame(width: size, height: size).clipShape(Circle())
}
