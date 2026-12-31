import Foundation

/// 一条弹幕。除了渲染要用的字段，还保留**过滤**需要的元信息。
///
/// 这些字段一直存在于 B 站的分段响应里（`mode` / `pool` / `weight` / `attr`），
/// 只是旧解析器把它们直接 skip 掉了，于是客户端**没有任何可过滤的维度**、
/// 只能对文字做文章。
public struct DanmakuMessage: Identifiable, Sendable, Equatable {
    public let id: UInt64
    public let time: TimeInterval
    public let text: String
    public let color: UInt32
    /// 字段 3：类型。1/2/3 滚动，4 底部，5 顶部，6 逆向，7 高级，8 代码，9 BAS。
    public let mode: Int
    /// 字段 11：所属池。0 普通池，1 字幕池，2 特殊池（代码/BAS/互动）。
    public let pool: Int
    /// 字段 9：权重，文档区间 [1,10]，注释是「用于屏蔽等级」。
    ///
    /// ⚠️ 实测（2026-10，4 个视频共 1684 条）这个字段**几乎只有 8~11 这几个值**，
    /// 所以 B 站文档里"等级 1–10"那套在这份数据上几乎没有区分度
    /// （`abs(weight) < 3` 等于一条都不筛）。本客户端因此**不把等级档位当作主过滤手段**。
    public let weight: Int
    /// 字段 13：属性位。bit0 = 保护（永不屏蔽），bit1 = 直播，bit2 = 高赞。
    public let attr: Int
    /// 发送者 mid 的 CRC32（十六进制）。
    public let midHash: String

    /// 字段 4：字号（像素），常用 18 / 25 / 36，高级弹幕可以任意大。
    public let fontSize: Int

    /// 直播间弹幕里的小表情：`[doge]` → 图片地址。
    public var emotes: [String: URL] = [:]
    /// 自己在直播间发的（服务器原样推回来的那条），画面上加框并优先显示。
    public var isOwn = false

    public var isProtected: Bool { attr & 1 != 0 }
    public var isHighLiked: Bool { attr & 4 != 0 }
    public var isAdvanced: Bool { mode == 7 || mode == 8 || mode == 9 }
    public init(id: UInt64, time: TimeInterval, text: String, color: UInt32, mode: Int, pool: Int, weight: Int, attr: Int, fontSize: Int = 25, midHash: String = "") { self.midHash = midHash; self.id = id; self.time = time; self.text = text; self.color = color; self.mode = mode; self.pool = pool; self.weight = weight; self.attr = attr; self.fontSize = fontSize }
}

/// B 站的弹幕类型判定。
public enum DanmakuMode {
    public static func isScroll(_ mode: Int) -> Bool { [1, 2, 3, 6].contains(mode) }
    public static func isTop(_ mode: Int) -> Bool { mode == 5 }
    public static func isBottom(_ mode: Int) -> Bool { mode == 4 }
    /// 高级/代码/BAS 弹幕（B 站网页端把它们统一归到"屏蔽高级弹幕"）。
    public static func isAdvanced(_ mode: Int) -> Bool { [7, 8, 9].contains(mode) }
}

public enum DanmakuPool: Int {
    case normal = 0
    case subtitle = 1
    case special = 2
}

/// 本地弹幕过滤设置。做成值类型，便于快照比较（覆层靠它判断要不要重建画面）。
public struct DanmakuFilterSettings: Equatable, Sendable {
    public var blockedKeywords: [String] = []
    /// B 站账号的弹幕屏蔽列表（`DanmakuBlockList`），和本机屏蔽词叠加生效。
    public var account = DanmakuBlockRules()
    public var blockedColors: Set<UInt32> = []
    public var allowsScroll = true
    public var allowsTop = true
    public var allowsBottom = true
    /// 高级/代码/BAS 弹幕
    public var allowsAdvanced = true
    /// 字幕池
    public var allowsSubtitle = true
    /// 特殊池
    public var allowsSpecial = true
    /// 高赞弹幕优先：勾上后只显示带"高赞"属性位的弹幕。
    /// 这是本客户端**实际可用**的质量过滤手段 —— 比 `weight` 档位靠谱得多。
    public var highLikedOnly = false
    /// 保留 `attr` bit0 的"保护"弹幕，不参与任何过滤（B 站播放器同样如此）。
    public var protectsShielded = true
    /// 智能过滤等级（0 = 关闭）。语义与 B 站播放器一致：`abs(weight) < level` 即屏蔽。
    /// 实测数据里 weight 集中在 8~11，所以有效档位基本只有 9 和 10。
    public var smartLevel = 0

    /// 只看屏蔽词和账号屏蔽列表。直播弹幕没有权重、类型可筛，只过这一层。
    public func isBlocked(_ message: DanmakuMessage) -> Bool {
        // 大小写不敏感的子串匹配，与网页端一致。
        for keyword in blockedKeywords where !keyword.isEmpty {
            if message.text.localizedCaseInsensitiveContains(keyword) { return true }
        }
        return account.blocks(message)
    }

    /// 过滤一条弹幕。顺序对齐 B 站播放器的管线：
    /// 保护位 → 关键词 → 智能等级 → 类型 → 池 → 颜色。
    public func allows(_ message: DanmakuMessage) -> Bool {
        // 1) 保护弹幕永不屏蔽
        if protectsShielded, message.isProtected { return true }
        if message.isOwn { return true }

        // 2) 屏蔽词、账号屏蔽列表
        if isBlocked(message) { return false }

        // 3) 高赞优先
        if highLikedOnly, !message.isHighLiked { return false }

        // 4) 智能过滤等级
        if smartLevel > 0, abs(message.weight) < smartLevel { return false }

        // 5) 类型
        if DanmakuMode.isAdvanced(message.mode) {
            if !allowsAdvanced { return false }
        } else {
            if DanmakuMode.isTop(message.mode), !allowsTop { return false }
            if DanmakuMode.isBottom(message.mode), !allowsBottom { return false }
            if DanmakuMode.isScroll(message.mode), !allowsScroll { return false }
        }

        // 6) 池
        if message.pool == DanmakuPool.subtitle.rawValue, !allowsSubtitle { return false }
        if message.pool == DanmakuPool.special.rawValue, !allowsSpecial { return false }

        // 7) 指定颜色
        if !blockedColors.isEmpty, blockedColors.contains(message.color) { return false }

        return true
    }
    public init(blockedKeywords: [String] = [], blockedColors: Set<UInt32> = [], allowsScroll: Bool = true, allowsTop: Bool = true, allowsBottom: Bool = true, allowsAdvanced: Bool = true, allowsSubtitle: Bool = true, allowsSpecial: Bool = true, highLikedOnly: Bool = false, protectsShielded: Bool = true, smartLevel: Int = 0, account: DanmakuBlockRules = DanmakuBlockRules()) { self.account = account; self.blockedKeywords = blockedKeywords; self.blockedColors = blockedColors; self.allowsScroll = allowsScroll; self.allowsTop = allowsTop; self.allowsBottom = allowsBottom; self.allowsAdvanced = allowsAdvanced; self.allowsSubtitle = allowsSubtitle; self.allowsSpecial = allowsSpecial; self.highLikedOnly = highLikedOnly; self.protectsShielded = protectsShielded; self.smartLevel = smartLevel }
}

public enum DanmakuFilter {
    /// 应用过滤。弹幕多不多由「显示区域」控制（轨道数），这里不做密度抽稀。
    public static func apply(_ settings: DanmakuFilterSettings, to messages: [DanmakuMessage]) -> [DanmakuMessage] {
        messages.filter(settings.allows)
    }
}
