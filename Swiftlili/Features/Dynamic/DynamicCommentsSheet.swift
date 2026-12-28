import SwiftUI
import SwiftliliKit

/// 动态详情 + 评论区。
///
/// 复用视频页那套 `CommentsView` —— 这正是之前把评论接口从"写死视频"
/// 泛化成 `CommentSubject`（type=1 视频 / type=17 动态）的原因。
///
/// 两个实测教训（决定了这里的写法）：
/// 1. **不能拿"动态 id + type 17"去硬试**。转发类型的动态没有自己的评论区，
///    服务端会回 `-404 啥都木有`，用户看到的是一句莫名其妙的报错。
///    正确做法是用 feed/detail 在 `basic` 里给的 `comment_id_str` + `comment_type`。
/// 2. 详情要走 `/x/polymer/web-dynamic/**desktop**/v1/detail`：免 WBI 签名，
///    而 `v1/detail` 即使正确签名也一直 `-352`。
struct DynamicCommentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    let item: DynamicItem

    @State private var resolvedItem: DynamicItem?
    @State private var isLoadingDetail = false
    @State private var detailFailed = false

    init(item: DynamicItem) {
        self.item = item
        _resolvedItem = State(initialValue: item)
    }

    /// 详情拉回来之后以详情为准（feed 条目不一定带 `basic`，详情一定有）。
    private var current: DynamicItem { resolvedItem ?? item }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            summary
            Divider()

            if let subject = current.commentSubject {
                CommentsView(subject: subject, ownerMID: current.modules.moduleAuthor.mid, headerTopInset: 10)
            } else if isLoadingDetail {
                CommentsSkeleton()
            } else {
                unavailableState
            }
        }
        .frame(width: 560, height: 680)
        .background(AppTheme.background)
        .task(id: item.id) { await loadDetailIfNeeded() }
    }

    /// 标题栏：居中的页面标题 + 右侧关闭按钮（⎋ 也可关闭），与系统 sheet 的习惯一致。
    private var titleBar: some View {
        ZStack {
            Text("评论").font(.system(size: 13, weight: .semibold))
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("关闭")
                .pointerCursor()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var unavailableState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.bubble")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(AppTheme.secondaryText)
            Text(current.isForwardType
                 ? "这是一条转发动态，评论在被转发的原动态下"
                 : "这条动态没有评论区")
                .font(.system(size: 13))
                .foregroundStyle(AppTheme.secondaryText)
            if detailFailed {
                Text("（动态详情加载失败）")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 只在拿不到评论对象时拉一次详情。
    private func loadDetailIfNeeded() async {
        guard current.commentSubject == nil else { return }
        isLoadingDetail = true
        detailFailed = false
        defer { isLoadingDetail = false }
        do {
            let response = try await APIClient.shared.send(DynamicDetailEndpoint(dynamicID: item.id))
            guard response.code == 0, let detail = response.data?.item else {
                detailFailed = true
                return
            }
            resolvedItem = detail
        } catch {
            detailFailed = true
        }
    }

    /// 被评论的动态摘要：头像 + 昵称/时间，下面最多三行正文；用淡底色框成一块，和下方评论区分开。
    private var summary: some View {
        let author = current.modules.moduleAuthor
        return HStack(alignment: .top, spacing: 10) {
            Button { appState.openUser(author.mid) } label: {
                CachedAsyncImage(url: secureURL(author.face), placeholderSymbol: "person.fill")
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerCursor()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(author.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(author.pubTime).font(.system(size: 11)).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
                }
                if let desc = current.modules.moduleDynamic.desc, !desc.text.isEmpty {
                    EmoteText(message: desc.text, emotes: desc.emotes, pointSize: 12.5)
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(3)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035))
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
