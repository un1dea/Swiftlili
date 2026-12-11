import Foundation

/// 一条弹幕。除了渲染要用的字段，还保留**过滤**需要的元信息。
///
/// 这些字段一直存在于 B 站的分段响应里（`mode` / `pool` / `weight` / `attr`），
/// 只是旧解析器把它们直接 skip 掉了，于是客户端**没有任何可过滤的维度**、
/// 只能对文字做文章。
struct DanmakuMessage: Identifiable, Sendable, Equatable {
    let id: UInt64
    let time: TimeInterval
    let text: String
    let color: UInt32
    /// 字段 3：类型。1/2/3 滚动，4 底部，5 顶部，6 逆向，7 高级，8 代码，9 BAS。
    let mode: Int
    /// 字段 11：所属池。0 普通池，1 字幕池，2 特殊池（代码/BAS/互动）。
    let pool: Int
    /// 字段 9：权重，文档区间 [1,10]，注释是「用于屏蔽等级」。
    ///
    /// ⚠️ 实测（2026-10，4 个视频共 1684 条）这个字段**几乎只有 8~11 这几个值**，
    /// 所以 B 站文档里"等级 1–10"那套在这份数据上几乎没有区分度
    /// （`abs(weight) < 3` 等于一条都不筛）。本客户端因此**不把等级档位当作主过滤手段**。
    let weight: Int
    /// 字段 13：属性位。bit0 = 保护（永不屏蔽），bit1 = 直播，bit2 = 高赞。
    let attr: Int

    var isProtected: Bool { attr & 1 != 0 }
    var isHighLiked: Bool { attr & 4 != 0 }
    var isAdvanced: Bool { mode == 7 || mode == 8 || mode == 9 }
}

/// B 站的弹幕类型判定。
enum DanmakuMode {
    static func isScroll(_ mode: Int) -> Bool { [1, 2, 3, 6].contains(mode) }
    static func isTop(_ mode: Int) -> Bool { mode == 5 }
    static func isBottom(_ mode: Int) -> Bool { mode == 4 }
    /// 高级/代码/BAS 弹幕（B 站网页端把它们统一归到"屏蔽高级弹幕"）。
    static func isAdvanced(_ mode: Int) -> Bool { [7, 8, 9].contains(mode) }
}

enum DanmakuPool: Int {
    case normal = 0
    case subtitle = 1
    case special = 2
}

/// 本地弹幕过滤设置。做成值类型，便于快照比较（覆层靠它判断要不要重建画面）。
struct DanmakuFilterSettings: Equatable, Sendable {
    var blockedKeywords: [String] = []
    var blockedColors: Set<UInt32> = []
    var allowsScroll = true
    var allowsTop = true
    var allowsBottom = true
    /// 高级/代码/BAS 弹幕
    var allowsAdvanced = true
    /// 字幕池
    var allowsSubtitle = true
    /// 特殊池
    var allowsSpecial = true
    /// 高赞弹幕优先：勾上后只显示带"高赞"属性位的弹幕。
    /// 这是本客户端**实际可用**的质量过滤手段 —— 比 `weight` 档位靠谱得多。
    var highLikedOnly = false
    /// 保留 `attr` bit0 的"保护"弹幕，不参与任何过滤（B 站播放器同样如此）。
    var protectsShielded = true
    /// 密度：按顺序保留前 N% 的弹幕（100 = 全显示）。
    /// 这是"精选/精简"在客户端的可行近似。
    var densityPercent = 100
    /// 智能过滤等级（0 = 关闭）。语义与 B 站播放器一致：`abs(weight) < level` 即屏蔽。
    /// 实测数据里 weight 集中在 8~11，所以有效档位基本只有 9 和 10。
    var smartLevel = 0

    static let smartLevelTitles = ["关闭", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10"]
    static let densityChoices = [100, 75, 50, 25]

    /// 过滤一条弹幕。顺序对齐 B 站播放器的管线：
    /// 保护位 → 关键词 → 智能等级 → 类型 → 池 → 颜色。
    func allows(_ message: DanmakuMessage) -> Bool {
        // 1) 保护弹幕永不屏蔽
        if protectsShielded, message.isProtected { return true }

        // 2) 关键词（大小写不敏感的子串匹配，与网页端一致）
        if !blockedKeywords.isEmpty {
            for keyword in blockedKeywords where !keyword.isEmpty {
                if message.text.localizedCaseInsensitiveContains(keyword) { return false }
            }
        }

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
}

enum DanmakuFilter {
    /// 应用过滤，并按密度档位抽样。
    ///
    /// 密度是"按时间顺序等间隔取样"，而不是"取前 N%"：后者会让弹幕只出现在
    /// 视频前半段，观感上像是后半段没弹幕了。
    static func apply(_ settings: DanmakuFilterSettings, to messages: [DanmakuMessage]) -> [DanmakuMessage] {
        let kept = messages.filter(settings.allows)
        let percent = max(1, min(100, settings.densityPercent))
        guard percent < 100, kept.count > 1 else { return kept }

        let target = max(1, kept.count * percent / 100)
        guard target < kept.count else { return kept }
        // 均匀抽稀：按比例取整，保证恰好 target 条且时间上铺开。
        return (0..<target).map { index in
            kept[min(kept.count - 1, index * kept.count / target)]
        }
    }
}
