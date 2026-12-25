import Foundation
import SwiftliliKit

/// 直播间的实时消息：连 WebSocket、解析、合并成一条条可以显示的消息。
///
/// 热门直播间一秒钟能来几十条消息（尤其是进场和点赞），所以**不是来一条刷新一次界面**：
/// 先攒在缓冲里，每 0.25 秒集中处理一次，进场这类低价值消息在洪峰时直接丢掉一部分。
@MainActor
public final class LiveChatModel: ObservableObject {
    public enum Kind: Equatable {
        case danmaku(LiveDanmakuMessage)
        case gift(LiveGiftMessage)
        case superChat(LiveSuperChatMessage)
        case enter(String)
        case follow(String)
        case guardBuy(String, String)
        case system(String)
    }

    public struct Item: Identifiable, Equatable {
        public let id: Int
        public let kind: Kind
    }

    public enum ConnectionState: Equatable {
        case idle, connecting, connected, reconnecting
    }

    @Published public private(set) var items: [Item] = []
    @Published public private(set) var watchedText: String?
    @Published public private(set) var onlineCount: Int?
    @Published public private(set) var state: ConnectionState = .idle
    @Published public private(set) var giftIcons: [Int: URL] = [:]
    /// 服务端通知"开播 / 下播"时回调。
    public var onRoomStatusChange: ((Bool) -> Void)?
    /// 每个刷新周期里到达的弹幕文字（纯文字弹幕），用来在画面上滚动显示。
    public var onDanmakuTexts: (([String]) -> Void)?

    public init() {}

    private static let maximumItems = 200
    /// 一次刷新里最多保留多少条进场 / 关注，超出的丢掉。
    private static let maximumLowPriorityPerFlush = 6

    private var nextID = 0
    private var pending: [LiveChatEvent] = []
    private var flushTimer: Timer?
    private var connectionTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var heartbeatTask: Task<Void, Never>?
    private let session = URLSession(configuration: .default)

    // MARK: - 生命周期

    public func start(roomID: Int64, uid: Int64) {
        stop()
        state = .connecting
        startFlushTimer()
        Task { await loadGiftIcons(roomID: roomID) }
        connectionTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.runOnce(roomID: roomID, uid: uid)
                    attempt = 0
                } catch is CancellationError {
                    return
                } catch {
                    attempt += 1
                    _ = attempt
                }
                if Task.isCancelled { return }
                self.state = .reconnecting
                // 指数退避，封顶 30 秒。
                let seconds = min(30, 1 << min(attempt, 5))
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
        }
    }

    public func stop() {
        connectionTask?.cancel()
        connectionTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        flushTimer?.invalidate()
        flushTimer = nil
        pending.removeAll()
        state = .idle
    }

    // MARK: - 连接

    private func runOnce(roomID: Int64, uid: Int64) async throws {
        state = .connecting
        let buvid = await ensureBuvid()
        let response = try await APIClient.shared.send(LiveDanmuInfoEndpoint(roomID: roomID))
        guard response.code == 0, let info = response.data, let host = info.hostList.first else {
            throw APIError.server(code: response.code, message: response.message)
        }
        guard let url = URL(string: "wss://\(host.host):\(host.wssPort)/sub") else { throw APIError.invalidURL }

        let task = session.webSocketTask(with: url)
        socket = task
        task.resume()

        let auth: [String: Any] = [
            "uid": uid, "roomid": roomID, "protover": 2,
            "buvid": buvid, "platform": "web", "type": 2, "key": info.token
        ]
        let authData = try JSONSerialization.data(withJSONObject: auth)
        try await task.send(.data(LiveChatPacket.encode(op: 7, body: authData)))

        startHeartbeat(task)
        defer { heartbeatTask?.cancel() }

        while !Task.isCancelled {
            let message = try await task.receive()
            guard case .data(let data) = message else { continue }
            let unpacked = LiveChatPacket.unpack(data)
            if let reply = unpacked.authReply {
                let code = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["code"] as? Int
                guard code == 0 else {
                    throw APIError.server(code: code ?? -1, message: "进入直播间失败")
                }
                state = .connected
            }
            if let popularity = unpacked.popularity, popularity > 1 {
                // 心跳回复里的人气值。留作"观看人数"的兜底。
                if watchedText == nil { onlineCount = onlineCount ?? popularity }
            }
            for body in unpacked.messages {
                if let event = LiveChatParser.parse(body) { pending.append(event) }
            }
        }
        throw CancellationError()
    }

    private func startHeartbeat(_ task: URLSessionWebSocketTask) {
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            let heartbeat = LiveChatPacket.encode(op: 2, body: Data("[object Object]".utf8))
            while !Task.isCancelled {
                try? await task.send(.data(heartbeat))
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    /// 匿名访客也要带一个设备标识（`buvid3`），否则认证容易被拒。优先用浏览器 Cookie 里已有的。
    private func ensureBuvid() async -> String {
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        if let existing = cookies.first(where: { $0.name == "buvid3" && $0.domain.hasSuffix("bilibili.com") }) {
            return existing.value
        }
        guard let response = try? await APIClient.shared.send(FingerSPIEndpoint()),
              response.code == 0, let b3 = response.data?.b3 else { return "" }
        if let cookie = HTTPCookie(properties: [
            .name: "buvid3", .value: b3, .domain: ".bilibili.com", .path: "/"
        ]) {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
        return b3
    }

    private func loadGiftIcons(roomID: Int64) async {
        guard giftIcons.isEmpty,
              let response = try? await APIClient.shared.send(LiveGiftConfigEndpoint(roomID: roomID)),
              response.code == 0, let payload = response.data else { return }
        var icons: [Int: URL] = [:]
        for gift in payload.list { if let url = gift.imageURL { icons[gift.id] = url } }
        giftIcons = icons
    }

    // MARK: - 缓冲与刷新

    private func startFlushTimer() {
        flushTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        RunLoop.main.add(timer, forMode: .common)
        flushTimer = timer
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let events = pending
        pending.removeAll(keepingCapacity: true)

        var appended: [Item] = []
        var lowPriority = 0
        var overlayTexts: [String] = []
        for event in events {
            switch event {
            case .danmaku(let message):
                appended.append(make(.danmaku(message)))
                if message.stickerURL == nil, !message.text.isEmpty { overlayTexts.append(message.text) }
            case .gift(let gift): appended.append(make(.gift(gift)))
            case .superChat(let sc): appended.append(make(.superChat(sc)))
            case .guardBuy(let name, let gift): appended.append(make(.guardBuy(name, gift)))
            case .enter(let name):
                lowPriority += 1
                if lowPriority <= Self.maximumLowPriorityPerFlush { appended.append(make(.enter(name))) }
            case .follow(let name):
                lowPriority += 1
                if lowPriority <= Self.maximumLowPriorityPerFlush { appended.append(make(.follow(name))) }
            case .watched(let count): watchedText = "\(Formatters.count(count)) 人看过"
            case .onlineRank(let count): onlineCount = count
            case .liveStarted:
                appended.append(make(.system("主播开播了")))
                onRoomStatusChange?(true)
            case .liveEnded:
                appended.append(make(.system("主播已下播")))
                onRoomStatusChange?(false)
            }
        }
        if !overlayTexts.isEmpty { onDanmakuTexts?(overlayTexts) }
        guard !appended.isEmpty else { return }
        var next = items + appended
        if next.count > Self.maximumItems { next.removeFirst(next.count - Self.maximumItems) }
        items = next
    }

    #if DEBUG
    /// 调试：灌一批各种类型的假消息，看列表的排版、裁剪和跟随。只在本机显示，不会发出去。
    public func debugFlood(_ count: Int) {
        for n in 0..<count {
            switch n % 8 {
            case 1: pending.append(.gift(.init(userName: "测试用户\(n)", faceURL: nil, giftID: giftIcons.keys.sorted().first ?? 1, giftName: "小花花", count: n)))
            case 3: pending.append(.superChat(.init(userName: "测试用户\(n)", text: "这是一条比较长的醒目留言，用来看换行之后卡片高度对不对，第 \(n) 条", price: 30, medal: .init(name: "测试牌", level: 12, color: 0x5D7B9E))))
            case 5: pending.append(.enter(userName: "测试用户\(n)"))
            case 6: pending.append(.guardBuy(userName: "测试用户\(n)", giftName: "舰长"))
            default: pending.append(.danmaku(.init(userID: 1, userName: "测试用户\(n)", text: n % 3 == 0 ? "第 \(n) 条，长一点的弹幕文字，看两行的时候行高和行距有没有问题，会不会被截断" : "第 \(n) 条", userLevel: n % 40, medal: n % 2 == 0 ? .init(name: "测试牌", level: 7, color: 0xC85DC4) : nil, stickerURL: nil, emotes: [:])))
            }
        }
    }
    #endif

    private func make(_ kind: Kind) -> Item {
        nextID += 1
        return Item(id: nextID, kind: kind)
    }
}
