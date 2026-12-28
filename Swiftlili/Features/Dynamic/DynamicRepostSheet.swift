import SwiftUI
import SwiftliliKit

/// 转发动态的统一入口：发请求、记本地增量（`DynamicItem` 是只读的），「动态」页和 UP 主主页共用。
@MainActor
final class DynamicReposts: ObservableObject {
    static let shared = DynamicReposts()
    @Published private var added: [String: Int] = [:]

    func count(_ item: DynamicItem) -> Int { item.forwardCount + (added[item.id] ?? 0) }

    /// 成功返回 nil，失败返回给用户看的原因。
    func repost(_ item: DynamicItem, text: String) async -> String? {
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(
                DynamicRepostEndpoint(dynamicID: item.id, text: text, csrf: csrf))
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
    @State private var text = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool
    @State private var editorHasText = false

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

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackgroundHidden()
                    .focused($focused)
                    .accessibilityLabel("转发附言")
                if text.isEmpty, !editorHasText {
                    // 与 TextEditor 内部文字起点对齐。
                    Text("说点什么…（可留空）")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .frame(height: 96)
            .background(EditorTextMonitor(isActive: focused, hasText: $editorHasText))
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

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
                if isSubmitting { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }.buttonStyle(.pill)
                    .keyboardShortcut(.cancelAction)
                Button("转发", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.pillProminent)
                    .help("转发（⌘↩）")
                    .disabled(isSubmitting)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { focused = true }
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        Task {
            errorMessage = await DynamicReposts.shared.repost(item, text: text)
            isSubmitting = false
            if errorMessage == nil { dismiss() }
        }
    }
}

private extension View {
    /// macOS 13 起才能去掉 `TextEditor` 自带的白底；macOS 12 保留系统样式。
    @ViewBuilder func scrollContentBackgroundHidden() -> some View {
        if #available(macOS 13.0, *) { scrollContentBackground(.hidden) } else { self }
    }
}
