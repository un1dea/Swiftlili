import SwiftUI
import SwiftliliKit

/// 发送弹幕的半屏面板：输入框（最多 100 字）、位置（滚动 / 顶部 / 底部）、颜色。
struct DanmakuComposer: View {
    @ObservedObject var danmaku: DanmakuSession
    @ObservedObject var playback: PlaybackState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var mode = 1
    @State private var color: UInt32 = 0xFFFFFF
    @State private var isSending = false
    @State private var errorText: String?
    @FocusState private var focused: Bool
    /// 直播的输入框能插表情，是富文本的。
    @StateObject private var liveDraft = ComposerModel()
    @StateObject private var editor = ComposerEditorController()

    private let colors: [UInt32] = [0xFFFFFF, 0xFE0302, 0xFF7204, 0xFFAA02, 0xFFD302, 0x00CD00, 0x4EDDF4, 0x4266BE, 0xCC0273, 0x222222]
    private let modes: [(String, Int)] = [("滚动", 1), ("顶部", 5), ("底部", 4)]

    /// 直播弹幕固定是滚动白字（其它颜色和位置要粉丝牌、大航海等权限），只留输入框。
    /// 只有 Duo 合上时左右安全区不对称（竖着在右，横过来可能在左）；刘海 / 灵动岛横屏两边一样，照常让开。
    private var hasOneSidedInset: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone, let insets = DeviceLayout.window?.safeAreaInsets else { return false }
        return insets.left != insets.right
    }
    private var isLive: Bool { danmaku.liveChat != nil }
    private var limit: Int { danmaku.liveChat?.danmakuLimit ?? 100 }
    private var draft: String { isLive ? liveDraft.text : text }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if isLive {
                    liveField
                } else {
                    TextField("发一条友善的弹幕", text: $text)
                        .focused($focused)
                        .submitLabel(.send)
                        .onSubmit(send)
                        .onChange(of: text) { if $0.count > limit { text = String($0.prefix(limit)) } }
                        .padding(.horizontal, 14).frame(height: 44)
                        .background(Color(.secondarySystemFill), in: Capsule())
                }
                Button(action: send) {
                    Group {
                        if isSending { ProgressView().tint(.white) } else { Text("发送").fontWeight(.semibold) }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 44)
                    .background(Color("AccentColor").opacity(canSend ? 1 : 0.4), in: Capsule())
                }
                .disabled(!canSend)
            }

            if !isLive {
                HStack(spacing: 8) {
                    ForEach(modes, id: \.1) { item in
                        Button { mode = item.1 } label: {
                            Text(item.0).font(.footnote.weight(.medium))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(mode == item.1 ? Color("AccentColor") : Color(.secondarySystemFill), in: Capsule())
                                .foregroundStyle(mode == item.1 ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Text("\(text.count)/\(limit)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(colors, id: \.self) { value in
                            Button { color = value } label: {
                                Circle().fill(Color(rgb: value))
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                    .overlay { if color == value { Circle().strokeBorder(Color("AccentColor"), lineWidth: 3).padding(-4) } }
                                    .padding(4)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("颜色")
                        }
                    }
                }
            }

            if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
            Spacer(minLength: 0)
        }
        .padding(18)
        // 合上的 Duo 系统会给状态栏那一侧让位；这个弹层矮，够不到那里，左右留得一样宽。
        .ignoresSafeArea(.container, edges: hasOneSidedInset ? .horizontal : [])
        .presentationDetents([.height((isLive ? 84 : 184) + (errorText == nil ? 0 : 30))])
        .presentationDragIndicator(.visible)
        .onAppear { if isLive { editor.focus() } else { focused = true } }
        .onDisappear { playback.isComposing = false }
    }

    private var liveField: some View {
        HStack(alignment: .center, spacing: 4) {
            ComposerTextView(text: $liveDraft.text, model: liveDraft, controller: editor, placeholder: "发一条友善的弹幕",
                             lines: 1...2, isEditable: true, onAt: {}, onImages: nil, onSubmit: send)
                .padding(.vertical, 8)
            // 字数放在框里，不另占一行。
            Text("\(draft.count)/\(limit)").font(.caption.monospacedDigit())
                .foregroundStyle(draft.count > limit ? Color.red : Color.secondary)
            Button(action: pickEmote) {
                Image(systemName: editor.showsEmotes ? "keyboard" : "face.smiling").font(.title3).foregroundStyle(.secondary)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(editor.showsEmotes ? "键盘" : "表情")
        }
        .padding(.leading, 14).padding(.trailing, 2)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// 小黄脸插进输入框；大表情点了就发。
    private func pickEmote() {
        guard let chat = danmaku.liveChat else { return }
        let model = liveDraft, editor = editor
        editor.toggleEmotes {
            EmotePanel(loader: { try await chat.emoticonPackages() }) { emote, _ in
                if let lock = emote.lock {
                    errorText = "这个表情\(lock)"
                } else if let unique = emote.unique {
                    perform { try await chat.sendEmoticon(unique) }
                } else {
                    model.noteEmote(emote.text, url: emote.url)
                    editor.insertEmote(emote.text, url: emote.url)
                }
            }
        }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending && (!isLive || draft.count <= limit)
    }

    private func send() {
        guard canSend else { return }
        let time = playback.currentTime, message = draft
        perform { try await danmaku.send(message, color: color, mode: mode, at: time) }
    }

    /// 发成功就收起面板。
    private func perform(_ action: @escaping () async throws -> Void) {
        guard !isSending else { return }
        isSending = true; errorText = nil
        Task {
            do {
                try await action()
                isSending = false
                dismiss()
            } catch {
                isSending = false
                errorText = error.localizedDescription
            }
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
