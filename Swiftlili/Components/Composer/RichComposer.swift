import AppKit
import SwiftUI
import SwiftliliKit
import UniformTypeIdentifiers

/// 评论、发动态、转发共用的编辑区：输入框、配图缩略图、表情 / 图片 / @ 三个按钮。
/// 提交按钮由使用方放进 `trailing`。
struct RichComposer<Trailing: View>: View {
    @ObservedObject var model: ComposerModel
    @ObservedObject var editor: ComposerEditorController
    let kind: ComposerKind
    let placeholder: String
    var editorHeight: CGFloat = 72
    /// false 时只有一行输入框。
    var isExpanded = true
    var onCancel: () -> Void = {}
    @ViewBuilder var trailing: () -> Trailing

    @State private var showsEmotes = false
    @State private var showsMentions = false
    /// @ 面板是敲「@」弹出的：插入时把那个「@」换掉。
    @State private var mentionTyped = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComposerTextEditor(text: $model.text, model: model, controller: editor, placeholder: placeholder, label: placeholder,
                               isEditable: !model.isSubmitting, onCancel: onCancel,
                               onAt: { mentionTyped = true; showsMentions = true },
                               onImages: kind.allowsImages ? { add($0) } : nil)
                .frame(height: isExpanded ? editorHeight : 32)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isExpanded && editor.isFocused ? 0.6 : 0), lineWidth: 1)
                }
            if isExpanded {
                if !model.images.isEmpty { attachments }
                tools
                if let problem {
                    Text(problem).font(.system(size: 11.5)).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .background(ComposerArea(controller: editor))
        .onChange(of: showsEmotes) { _ in syncPicking() }
        .onChange(of: showsMentions) { _ in syncPicking() }
        .onDisappear { editor.isPicking = false }
    }

    private func syncPicking() {
        editor.isPicking = showsEmotes || showsMentions
        if !showsMentions { mentionTyped = false }
    }

    private var tools: some View {
        HStack(spacing: 2) {
            ComposerToolButton(symbol: "face.smiling", title: "表情") { showsEmotes.toggle() }
                .popover(isPresented: $showsEmotes, arrowEdge: .top) {
                    EmotePicker(business: kind.emoteBusiness) { emote, isImage in
                        if isImage {
                            model.noteEmote(emote.text, url: emote.url)
                            editor.insertEmote(emote.text, url: emote.url)
                        } else {
                            editor.insert(emote.text)
                        }
                    }
                    .glassPopover()
                }
            if kind.allowsImages {
                ComposerToolButton(symbol: "photo", title: "添加图片", action: chooseImages)
                    .disabled(model.images.count >= ComposerModel.maxImages)
            }
            ComposerToolButton(symbol: "at", title: "@ 人") { mentionTyped = false; showsMentions.toggle() }
                .popover(isPresented: $showsMentions, arrowEdge: .top) {
                    MentionPicker { user in
                        let replacing = mentionTyped
                        showsMentions = false
                        model.noteMention(user)
                        editor.insertMention(user.name, replacingAt: replacing)
                        editor.focus()
                    }
                    .glassPopover()
                }
            Spacer(minLength: 8)
            if model.text.count > kind.characterLimit - 100 {
                Text("\(model.text.count)/\(kind.characterLimit)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(model.text.count > kind.characterLimit ? Color.red : Color.secondary)
                    .padding(.trailing, 6)
            }
            trailing()
        }
        .disabled(model.isSubmitting)
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.images) { image in
                    Image(decorative: image.thumbnail, scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { model.removeImage(image.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.white, Color.black.opacity(0.55))
                                    .padding(2).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).pointerCursor()
                            .disabled(model.isSubmitting)
                            .help("移除图片").accessibilityLabel("移除图片")
                        }
                }
            }
        }
        .frame(height: 56)
    }

    private func chooseImages() {
        guard let window = editor.textView?.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        editor.isPicking = true
        panel.beginSheetModal(for: window) { response in
            editor.isPicking = false
            guard response == .OK else { return }
            add(panel.urls.compactMap { try? Data(contentsOf: $0) })
        }
    }

    private func add(_ sources: [Data]) {
        Task { problem = await model.addImages(sources) }
    }
}

private struct ComposerToolButton: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(Color.secondary)
                .frame(width: 30, height: 30)
                .background(hovering && isEnabled ? Color.glassHover : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .pointerCursor()
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// 记下编辑区占的位置，输入框用它判断点击是不是落在外面。
private struct ComposerArea: NSViewRepresentable {
    let controller: ComposerEditorController
    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> PassthroughView { PassthroughView() }
    func updateNSView(_ view: PassthroughView, context: Context) { controller.area = view }
}
