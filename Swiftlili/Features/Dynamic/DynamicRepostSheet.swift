import SwiftUI
import SwiftliliKit

/// 转发动态的统一入口：发请求、记本地增量（`DynamicItem` 是只读的），「动态」页和 UP 主主页共用。
@MainActor
final class DynamicReposts: ObservableObject {
    static let shared = DynamicReposts()
    @Published private var added: [String: Int] = [:]

    func count(_ item: DynamicItem) -> Int { item.forwardCount + (added[item.id] ?? 0) }

    /// 成功返回 nil，失败返回给用户看的原因。
    func repost(_ item: DynamicItem, content: ComposedContent) async -> String? {
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(
                DynamicRepostEndpoint(dynamicID: item.id, content: content, csrf: csrf))
            guard response.code == 0 else {
                return response.message.isEmpty ? "转发失败（\(response.code)）" : response.message
            }
            added[item.id, default: 0] += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// 转发面板：附一句话 + 被转发动态的摘要。⌘↩ 转发，⎋ 取消。失败原因就地显示，保留已输入的文字。
struct DynamicRepostSheet: View {
    let item: DynamicItem
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ComposerModel()
    @StateObject private var editor = ComposerEditorController()
    @State private var errorMessage: String?

    private var summary: String {
        let body = item.modules.moduleDynamic
        let raw = body.desc?.text ?? body.major?.archive?.title ?? body.major?.opus?.summary?.text ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var summaryEmotes: [String: Comment.Content.Emote] {
        let body = item.modules.moduleDynamic
        return (body.desc ?? body.major?.opus?.summary)?.emotes ?? [:]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("转发动态").font(.headline)

            RichComposer(model: model, editor: editor, kind: .repost, placeholder: "说点什么…（可留空）",
                         editorHeight: 96) { EmptyView() }

            VStack(alignment: .leading, spacing: 4) {
                Text("@\(item.modules.moduleAuthor.name)")
                    .font(.system(size: 12, weight: .semibold))
                if !summary.isEmpty {
                    EmoteText(message: summary, emotes: summaryEmotes, pointSize: 12).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                if model.isSubmitting { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }.buttonStyle(.pill)
                    .keyboardShortcut(.cancelAction)
                Button("转发", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.pillProminent)
                    .help("转发（⌘↩）")
                    .disabled(!model.canSubmit(.repost))
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { editor.focus() }
    }

    private func submit() {
        guard model.canSubmit(.repost) else { return }
        let content = model.content
        model.isSubmitting = true
        errorMessage = nil
        Task {
            errorMessage = await DynamicReposts.shared.repost(item, content: content)
            model.isSubmitting = false
            if errorMessage == nil { dismiss() }
        }
    }
}
