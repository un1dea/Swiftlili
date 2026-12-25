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
                var icon: URL?
                if case .gift(let gift) = item.kind { icon = chat.giftIcons[gift.giftID] }
                return LiveChatRow(item: item, giftIcon: icon)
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
