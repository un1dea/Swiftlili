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
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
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
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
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
                        if let last = chat.items.last?.id {
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
                        }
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
                if !hovering, unread > 0, let last = chat.items.last?.id {
                    unread = 0
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
            .onChange(of: chat.items.last?.id) { lastID in
                guard let lastID else { return }
                if isReading {
                    unread += chat.items.reversed().prefix { $0.id > seenID }.count
                } else {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
                seenID = lastID
            }
        }
    }
}

// MARK: - 单条消息

private struct LiveChatRow: View {
    let item: LiveChatModel.Item
    let giftIcons: [Int: URL]

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .danmaku(let message): danmaku(message).padding(.vertical, 5).padding(.horizontal, 4)
        case .gift(let gift): giftRow(gift).padding(.vertical, 4)
        case .superChat(let sc): superChat(sc).padding(.vertical, 5)
        case .enter(let name):
            // 进场 / 关注是背景噪音：单行、更小、更淡。
            HStack(spacing: 5) {
                Image(systemName: "arrow.right.circle").font(.system(size: 9.5))
                Text("\(name) 进入直播间").lineLimit(1)
            }
            .font(.system(size: 11))
            .foregroundStyle(AppTheme.secondaryText.opacity(0.65))
            .padding(.vertical, 2).padding(.horizontal, 4)
        case .follow(let name):
            HStack(spacing: 5) {
                Image(systemName: "heart.fill").font(.system(size: 9.5))
                Text("\(name) 关注了主播").lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.biliPink)
            .padding(.vertical, 3).padding(.horizontal, 4)
        case .guardBuy(let name, let gift):
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                Text("\(name) 开通了\(gift)").lineLimit(2)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(red: 0.2, green: 0.45, blue: 0.9))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 0.2, green: 0.45, blue: 0.9).opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.vertical, 4)
        case .system(let text):
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(AppTheme.hover, in: Capsule())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
    }

    // 弹幕：第一行徽章 + 昵称，第二行内容；行距收紧，一屏能看到更多。
    private func danmaku(_ message: LiveDanmakuMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if let medal = message.medal { LiveMedalPill(medal: medal) }
                Text(message.userName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
                if message.userLevel > 0 { LiveLevelPill(level: message.userLevel) }
            }
            if message.stickerURL == nil || !message.text.isEmpty {
                LiveInlineText(text: message.text, emotes: message.emotes)
            }
            if let sticker = message.stickerURL {
                CachedAsyncImage(url: sticker, contentMode: .fit, maximumPixelSize: 240)
                    .frame(width: 72, height: 72, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func giftRow(_ gift: LiveGiftMessage) -> some View {
        HStack(spacing: 9) {
            CachedAsyncImage.avatar(url: gift.faceURL, pointSize: 26)
                .frame(width: 26, height: 26)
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
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [Color.biliPink.opacity(0.14), Color.biliPink.opacity(0.05)],
                startPoint: .leading, endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.biliPink.opacity(0.2), lineWidth: 0.5)
        )
    }

    private func superChat(_ sc: LiveSuperChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "yensign.circle.fill").font(.system(size: 12))
                Text(sc.userName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let medal = sc.medal { LiveMedalPill(medal: medal) }
                Spacer(minLength: 4)
                Text("¥\(sc.price)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .fixedSize()
            }
            Text(sc.text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.22, green: 0.47, blue: 0.85), Color(red: 0.27, green: 0.38, blue: 0.58)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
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

