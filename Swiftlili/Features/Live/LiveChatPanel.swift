import SwiftUI
import SwiftliliKit

/// 直播消息的数据（单例：直播间页面和右侧栏共用同一份）。
@MainActor
final class LiveChatCenter: ObservableObject {
    static let shared = LiveChatCenter()
    let chat = LiveChatModel()
    private init() {}
}

// MARK: - 卡片

struct LiveChatCard: View {
    @ObservedObject var chat: LiveChatModel
    /// 鼠标停在消息列表上时不自动滚到底，免得正在看的内容被顶走。
    @State private var isReading = false
    /// 暂停滚动期间累计的新消息数，用来显示"n 条新消息"。
    @State private var unread = 0
    @State private var seenID = 0
    /// 加一就滚到最新一条。
    @State private var jump = 0

    var body: some View {
        VStack(spacing: 0) {
            statusLine
            Divider().opacity(0.5)
            messageList
            Divider().opacity(0.5)
            LiveChatComposer(chat: chat)
        }
    }

    /// 顶部状态：标题 + 连接状态 / 观看人数。
    private var statusLine: some View {
        HStack(spacing: 8) {
            Text("直播消息").font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Circle().fill(chat.state == .connected ? Color.green : Color.orange).frame(width: 6, height: 6)
            Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    /// 连接状态优先，其次观看人数。
    private var subtitle: String {
        switch chat.state {
        case .connecting: return "正在连接…"
        case .reconnecting: return "连接中断，正在重连…"
        default:
            if let watched = chat.watchedText { return watched }
            if let online = chat.onlineCount { return "\(Formatters.count(online)) 人在线" }
            return "实时弹幕与礼物"
        }
    }

    private var messageList: some View {
        RowList<LiveChatRowView>(
            items: chat.items.map { item in
                var icon: URL?, wealth: URL?
                if case .gift(let gift) = item.kind { icon = gift.imageURL ?? chat.giftIcons[gift.giftID] }
                if case .danmaku(let m) = item.kind { wealth = chat.wealthIcons[m.wealthLevel] }
                return LiveChatRow(item: item, giftIcon: icon, wealthIcon: wealth)
            },
            horizontalPadding: 12,
            header: AnyView(Color.clear.frame(height: 10)),
            footer: chat.items.isEmpty
                ? AnyView(Text("等待弹幕…").font(.system(size: 12)).foregroundStyle(AppTheme.secondaryText)
                    .frame(maxWidth: .infinity).padding(.top, 40))
                : nil,
            tail: RowListTail(pinned: !isReading, jump: jump),
            showsScroller: false)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.03),
                    .init(color: .black, location: 0.97),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
        )
        .overlay(alignment: .bottom) {
            if unread > 0 {
                Button {
                    unread = 0
                    jump += 1
                } label: {
                    Label("\(unread) 条新消息", systemImage: "arrow.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Color.accentColor, in: Capsule())
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: unread > 0)
        .onHover { hovering in
            isReading = hovering
            if !hovering { unread = 0 }
        }
        .onChange(of: chat.items.last?.id) { lastID in
            guard let lastID else { return }
            if isReading { unread += chat.items.reversed().prefix { $0.id > seenID }.count }
            seenID = lastID
        }
    }
}

/// 消息列表下面的发送框。发出去的弹幕由消息连接推回来，出现在列表和画面上。
private struct LiveChatComposer: View {
    @ObservedObject var chat: LiveChatModel
    @EnvironmentObject private var appState: AppState
    @StateObject private var draft = ComposerModel()
    @StateObject private var editor = ComposerEditorController()
    @State private var showsEmotes = false
    @State private var isSending = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if appState.user == nil {
                Button("登录后发弹幕") { appState.isShowingLogin = true }
                    .buttonStyle(.pill)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 8) {
                    field
                    Button("发送", action: send)
                        .buttonStyle(.pillProminent)
                        .disabled(!canSend)
                }
                if let error {
                    Text(error).font(.system(size: 11.5)).foregroundStyle(.red)
                } else if draft.text.count > chat.danmakuLimit {
                    Text("\(draft.text.count)/\(chat.danmakuLimit)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .onChange(of: draft.text) { _ in error = nil }
        .onChange(of: showsEmotes) { editor.isPicking = $0 }
    }

    /// 外形同 `AppTextField`，右端是表情。
    private var field: some View {
        HStack(spacing: 0) {
            ComposerTextEditor(text: $draft.text, model: draft, controller: editor, placeholder: "发个弹幕…",
                               label: "弹幕", isEditable: chat.canSend, onSubmit: send)
            Button { showsEmotes.toggle() } label: {
                Image(systemName: "face.smiling")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 30, height: AppTextField.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointerCursor()
            .disabled(!chat.canSend)
            .help("表情").accessibilityLabel("表情")
            .popover(isPresented: $showsEmotes, arrowEdge: .top) {
                EmotePicker(loader: { try await chat.emoticonPackages() }, choose: pick).glassPopover()
            }
        }
        .frame(height: AppTextField.height)
        .background(Color.glassFill, in: ControlShape())
        .overlay(ControlShape().strokeBorder(Color.glassHighlight, lineWidth: 1.5).opacity(editor.isFocused ? 1 : 0))
        .clipShape(ControlShape())
    }

    /// 小黄脸插进输入框；大表情点了就发。
    private func pick(_ emote: EmotePackage.Emote, isImage: Bool) {
        if let lock = emote.lock {
            showsEmotes = false
            error = "这个表情\(lock)"
        } else if let unique = emote.unique {
            showsEmotes = false
            perform { try await chat.sendEmoticon(unique) }
        } else {
            draft.noteEmote(emote.text, url: emote.url)
            editor.insertEmote(emote.text, url: emote.url)
        }
    }

    private var message: String {
        draft.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private var canSend: Bool {
        chat.canSend && !isSending && !message.isEmpty && message.count <= chat.danmakuLimit
    }

    private func send() {
        guard canSend else { return }
        let text = message, sent = draft.text
        perform {
            try await chat.send(text)
            if draft.text == sent { draft.text = "" }
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !isSending else { return }
        isSending = true
        error = nil
        Task {
            do { try await action() } catch { self.error = error.localizedDescription }
            isSending = false
        }
    }
}
