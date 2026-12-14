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
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider()

            if let subject = current.commentSubject {
                CommentsView(subject: subject, paneWidth: 460)
            } else if isLoadingDetail {
                ProgressView("正在加载动态…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                unavailableState
            }
        }
        .frame(width: 980, height: 520)
        .background(AppTheme.background)
        .task(id: item.id) { await loadDetailIfNeeded() }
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

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { appState.openUser(current.modules.moduleAuthor.mid) } label: {
                CachedAsyncImage(url: secureURL(current.modules.moduleAuthor.face), placeholderSymbol: "person.fill")
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
                .pointerCursor()

            VStack(alignment: .leading, spacing: 4) {
                Text(current.modules.moduleAuthor.name)
                    .font(.system(size: 14, weight: .semibold))
                Text(current.modules.moduleAuthor.pubTime)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryText)
                if let text = current.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(4)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .tint(Color(nsColor: .controlAccentColor))
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 8)

            Button("关闭") { dismiss() }
                .buttonStyle(.plain)
                .pointerCursor()
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.secondaryText)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
