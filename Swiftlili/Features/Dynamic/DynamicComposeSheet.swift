import SwiftUI
import SwiftliliKit

/// 没发出去的动态：关掉弹层再打开还在，发布成功或换账号后清空。
@MainActor
enum DynamicDraft {
    private static var owner: Int64?
    private static var model = ComposerModel()

    static func model(for uid: Int64) -> ComposerModel {
        if owner != uid { owner = uid; model = ComposerModel() }
        return model
    }
}

/// 发动态。⌘↩ 发布，⎋ 取消。失败原因就地显示，内容保留。
struct DynamicComposeSheet: View {
    @ObservedObject var model: ComposerModel
    let close: (_ published: Bool) -> Void

    @StateObject private var editor = ComposerEditorController()
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("发动态").font(.headline)

            RichComposer(model: model, editor: editor, kind: .dynamic, placeholder: "有什么想和大家分享的？",
                         editorHeight: 150) { EmptyView() }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                if model.isSubmitting { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { close(false) }.buttonStyle(.pill)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isSubmitting)
                Button("发布", action: publish)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.pillProminent)
                    .help("发布（⌘↩）")
                    .disabled(!model.canSubmit(.dynamic))
            }
        }
        .padding(20)
        // 高度跟着内容走：加图、报错时弹层自己长高。
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { editor.focus() }
    }

    private func publish() {
        guard model.canSubmit(.dynamic) else { return }
        let content = model.content, images = model.images
        model.isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await ComposeService.publishDynamic(content, images: images)
                model.isSubmitting = false
                model.reset()
                close(true)
            } catch {
                model.isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
