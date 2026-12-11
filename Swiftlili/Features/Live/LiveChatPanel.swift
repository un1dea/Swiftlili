import SwiftUI

/// 直播消息面板的状态（消息数据 + 是否固定展开）。
///
/// 为什么是单例：面板要**盖在浮动播放器上面**，而播放器是 `RootView` 顶层的一块浮层，
/// 页面里的任何视图都在它下面。所以面板由 `RootView` 在更高一层画出来，
/// 而直播间页面要读它的"是否固定"来给播放器让位 —— 两边共用这一份状态。
@MainActor
final class LiveChatCenter: ObservableObject {
    static let shared = LiveChatCenter()

    let chat = LiveChatModel()
    /// 固定展开：播放器让出右侧位置。关闭后面板躲到窗口右边缘，鼠标移上去才滑出来。
    /// 默认固定展开；用户收起后记在本机，重启 App 依然生效。
    /// 与视频播放页的卡片（`AppState.isCommentsCollapsed`）分开记，两个页面各自一份。
    @Published var isPinned = UserDefaults.standard.object(forKey: "liveChatPinned") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isPinned, forKey: "liveChatPinned") }
    }

    private init() {}
}

// MARK: - 滑出 / 躲藏的容器

/// 直播间右侧的消息卡片。滑出 / 躲藏的行为在 `SlidingSideDock` 里，与视频页的右侧卡片共用。
struct LiveChatDock: View {
    @ObservedObject var center: LiveChatCenter
    @ObservedObject private var chat: LiveChatModel

    static let width: CGFloat = 300
    static let trailingMargin: CGFloat = 12

    init(center: LiveChatCenter) {
        self.center = center
        self.chat = center.chat
    }

    var body: some View {
        SlidingSideDock(isPinned: center.isPinned, width: Self.width, trailingMargin: Self.trailingMargin) {
            LiveChatCard(
                chat: chat,
                isPinned: center.isPinned,
                onTogglePin: { center.isPinned.toggle() }
            )
        }
    }
}

// MARK: - 卡片

struct LiveChatCard: View {
    @ObservedObject var chat: LiveChatModel
    let isPinned: Bool
    let onTogglePin: () -> Void
    /// 放进窗口右侧栏时为 false：不要自己的标题栏 / 圆角（右侧栏本身就是容器，标签在窗口工具栏里）。
    var showsChrome = true
    /// 鼠标停在消息列表上时不自动滚到底，免得正在看的内容被顶走。
    @State private var isReading = false

    var body: some View {
        VStack(spacing: 0) {
            if showsChrome { header } else { statusLine }
            messageList
        }
        .clipShape(RoundedRectangle(cornerRadius: showsChrome ? 24 : 0, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(Color.biliPink).frame(width: 6, height: 6)
                    Text("直播消息")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "arrow.right.to.line" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 28, height: 28)
                    .background(AppTheme.hover, in: Circle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help(isPinned ? "收起到窗口边缘" : "固定在右侧")
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.separator.opacity(0.5)).frame(height: 0.5)
        }
    }

    /// 右侧栏里的状态行：连接状态 / 观看人数。
    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle().fill(chat.state == .connected ? Color.green : Color.orange).frame(width: 6, height: 6)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// 标题下面那行小字：连接状态优先，其次观看人数。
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
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(chat.items) { item in
                        LiveChatRow(item: item, giftIcons: chat.giftIcons)
                            .id(item.id)
                    }
                    if chat.items.isEmpty {
                        Text("等待弹幕…")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
            // 上下边缘淡出，消息滑进滑出时不会被硬切一刀。
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.05),
                        .init(color: .black, location: 0.95),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .onHover { isReading = $0 }
            .onChange(of: chat.items.last?.id) { lastID in
                guard !isReading, let lastID else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }
}

// MARK: - 单条消息

private struct LiveChatRow: View {
    let item: LiveChatModel.Item
    let giftIcons: [Int: URL]

    var body: some View {
        switch item.kind {
        case .danmaku(let message): danmaku(message)
        case .gift(let gift): giftRow(gift)
        case .superChat(let sc): superChat(sc)
        case .enter(let name):
            Text("\(name) 进入直播间")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText.opacity(0.8))
                .lineLimit(1)
        case .follow(let name):
            Text("\(name) 关注了主播")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.biliPink)
                .lineLimit(1)
        case .guardBuy(let name, let gift):
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                Text("\(name) 开通了\(gift)")
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(red: 0.2, green: 0.45, blue: 0.9))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.2, green: 0.45, blue: 0.9).opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .system(let text):
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(AppTheme.hover, in: Capsule())
                .frame(maxWidth: .infinity)
        }
    }

    // 弹幕：第一行是徽章和昵称，第二行是内容 —— 窄栏里这样比挤在一行更好读。
    private func danmaku(_ message: LiveDanmakuMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let medal = message.medal { LiveMedalPill(medal: medal) }
                if message.userLevel > 0 { LiveLevelPill(level: message.userLevel) }
                Text(message.userName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
            LiveInlineText(text: message.text, emotes: message.emotes)
            if let sticker = message.stickerURL {
                CachedAsyncImage(url: sticker, contentMode: .fit, maximumPixelSize: 240)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 2)
            }
        }
    }

    private func giftRow(_ gift: LiveGiftMessage) -> some View {
        HStack(spacing: 9) {
            CachedAsyncImage.avatar(url: gift.faceURL, pointSize: 24)
                .frame(width: 24, height: 24)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(gift.userName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text("送出 \(gift.giftName)")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let url = giftIcons[gift.giftID] {
                CachedAsyncImage(url: url, contentMode: .fit, maximumPixelSize: 96)
                    .frame(width: 28, height: 28)
            }
            Text("×\(gift.count)")
                .font(.system(size: 13, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.biliPink)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            LinearGradient(
                colors: [Color.biliPink.opacity(0.12), Color.biliPink.opacity(0.04)],
                startPoint: .leading, endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.biliPink.opacity(0.18), lineWidth: 0.5)
        )
    }

    private func superChat(_ sc: LiveSuperChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(sc.userName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let medal = sc.medal { LiveMedalPill(medal: medal) }
                Spacer(minLength: 4)
                Text("¥\(sc.price)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
            }
            Text(sc.text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.22, green: 0.47, blue: 0.85), Color(red: 0.27, green: 0.38, blue: 0.58)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}

// MARK: - 小部件

/// 用户等级：很淡的小标签，不跟粉丝牌抢眼。
private struct LiveLevelPill: View {
    let level: Int
    var body: some View {
        Text("UL\(level)")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(AppTheme.secondaryText)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// 粉丝牌："牌子名 等级"，底色取自牌子的颜色。
private struct LiveMedalPill: View {
    let medal: LiveMedal

    private var color: Color {
        let value = medal.color
        let base = Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
        return base
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(medal.name)
                .padding(.horizontal, 4)
            Text("\(medal.level)")
                .padding(.horizontal, 3)
                .frame(height: 15)
                .background(.white.opacity(0.9))
                .foregroundStyle(color)
        }
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(.white)
        .frame(height: 15)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(color, lineWidth: 1))
    }
}

/// 弹幕内容，里面的 `[表情]` 换成图片（图片取到之前先显示原文）。
private struct LiveInlineText: View {
    let text: String
    let emotes: [String: URL]
    @State private var images: [String: NSImage] = [:]

    private static let placeholder = try? NSRegularExpression(pattern: "\\[[^\\[\\]]+\\]")

    var body: some View {
        composed
            .font(.system(size: 13.5))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: emotes.keys.sorted()) { await loadImages() }
    }

    private var composed: Text {
        guard !emotes.isEmpty, let regex = Self.placeholder else {
            return Text(text).foregroundColor(AppTheme.primaryText)
        }
        var result = Text("")
        let ns = text as NSString
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            guard let image = images[token] else { continue }
            if match.range.location > cursor {
                result = result + Text(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
                    .foregroundColor(AppTheme.primaryText)
            }
            result = result + Text(Image(nsImage: image)).baselineOffset(-4)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result = result + Text(ns.substring(from: cursor)).foregroundColor(AppTheme.primaryText)
        }
        return result
    }

    private func loadImages() async {
        for (token, url) in emotes where images[token] == nil {
            guard let loaded = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 72) else { continue }
            let sized = (loaded.copy() as? NSImage) ?? loaded
            sized.size = NSSize(width: 20, height: 20)
            images[token] = sized
        }
    }
}

