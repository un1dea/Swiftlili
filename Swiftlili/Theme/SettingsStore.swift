import SwiftUI
import SwiftliliKit
import Combine

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "跟随系统"; case .light: "浅色"; case .dark: "深色" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

/// 播放控制栏的样式。
enum PlayerControlStyle: String, CaseIterable, Identifiable {
    case glass, classic
    var id: String { rawValue }
    var title: String {
        switch self { case .glass: "玻璃"; case .classic: "传统" }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    @Published var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    @Published var lowPowerMode: Bool { didSet { defaults.set(lowPowerMode, forKey: "lowPowerMode") } }
    @Published var reduceAnimations: Bool { didSet { defaults.set(reduceAnimations, forKey: "reduceAnimations") } }
    @Published var disableCardHover: Bool { didSet { defaults.set(disableCardHover, forKey: "disableCardHover") } }
    /// 鼠标停在视频卡片上时翻帧预览（`CoverPreview`）。
    @Published var coverPreview: Bool { didSet { defaults.set(coverPreview, forKey: "coverPreview") } }
    @Published var disableBlur: Bool { didSet { defaults.set(disableBlur, forKey: GlassPreference.key); GlassPreference.notifyChanged() } }
    /// 设置里的「玻璃效果」。
    var glassEffects: Bool {
        get { !disableBlur }
        set { disableBlur = !newValue }
    }
    /// 液态玻璃按身后的画面自动调深浅。
    @Published var glassSampling: Bool { didSet { defaults.set(glassSampling, forKey: GlassPreference.samplingKey); GlassPreference.notifyChanged() } }
    @Published var playerControlStyle: PlayerControlStyle { didSet { defaults.set(playerControlStyle.rawValue, forKey: "playerControlStyle") } }
    @Published var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "autoplay") } }
    /// 一集播完后停下来，不自动接下一集。
    ///
    /// 默认 **false**（即默认连续播放），与 B 站网页端一致：合集/分P 一集播完
    /// 自动往下走。想要"看完这集就停"的用户把它打开。
    @Published var pauseAfterEnd: Bool { didSet { defaults.set(pauseAfterEnd, forKey: "pauseAfterEnd") } }
    /// 视频快结束时弹出「接下来播放」卡片。只管卡片，播完接不接下一个由 `pauseAfterEnd` 决定。
    @Published var showsUpNext: Bool { didSet { defaults.set(showsUpNext, forKey: "showsUpNext") } }
    @Published var rememberProgress: Bool { didSet { defaults.set(rememberProgress, forKey: "rememberProgress") } }
    @Published var defaultQuality: Int { didSet { defaults.set(defaultQuality, forKey: "defaultQuality") } }
    @Published var defaultSpeed: Double { didSet { defaults.set(defaultSpeed, forKey: "defaultSpeed") } }
    @Published var defaultDanmakuEnabled: Bool { didSet { defaults.set(defaultDanmakuEnabled, forKey: "defaultDanmakuEnabled") } }
    /// 弹幕显示形式：`true` = 简洁模式（只显示普通滚动弹幕）。
    ///
    /// 这是**全局默认**，在设置里一次配好即可。视频页控制栏里那个"弹幕形式"菜单
    /// 仍然可用，但它只改**本次会话**的显示（跟着控制器走，不写回这里）——
    /// 所以"全局默认 + 临时切换"两件事互不干扰。
    @Published var danmakuSimpleMode: Bool { didSet { defaults.set(danmakuSimpleMode, forKey: "danmakuSimpleMode") } }
    // MARK: - 弹幕显示（外观）

    /// 不透明度 0.2–1。
    @Published var danmakuOpacity: Double { didSet { defaults.set(danmakuOpacity, forKey: "danmakuOpacity") } }
    /// 显示区域：占画面高度的比例（0.25 / 0.5 / 0.75 / 1）。
    @Published var danmakuArea: Double { didSet { defaults.set(danmakuArea, forKey: "danmakuArea") } }
    /// 字号倍率（0.8 小 / 1 标准 / 1.25 大）。
    @Published var danmakuFontScale: Double { didSet { defaults.set(danmakuFontScale, forKey: "danmakuFontScale") } }
    /// 滚动速度倍率（0.75 慢 / 1 标准 / 1.5 快）。
    @Published var danmakuSpeed: Double { didSet { defaults.set(danmakuSpeed, forKey: "danmakuSpeed") } }
    /// 图片磁盘缓存上限（MB）。
    @Published var imageCacheLimitMB: Int { didSet { defaults.set(imageCacheLimitMB, forKey: "imageCacheLimitMB") } }
    /// 起播前先缓冲多少秒（默认 3 秒，0 = 尽快起播）。
    @Published var bufferSeconds: Double { didSet { defaults.set(bufferSeconds, forKey: "bufferSeconds") } }

    // MARK: - 弹幕过滤
    //
    // 存成 UserDefaults 里的原始类型（字符串 / 数组 / 整数），
    // 再拼成一个 `DanmakuFilterSettings` 供过滤管线使用。

    /// 屏蔽词。存成一行一个，方便 UI 编辑。
    @Published var danmakuBlockedKeywordsText: String {
        didSet { defaults.set(danmakuBlockedKeywordsText, forKey: "danmakuBlockedKeywords") }
    }
    /// 屏蔽的颜色（RGB 整数，如 0xFFFFFF）。空 = 不按颜色过滤。
    @Published var danmakuBlockedColors: [UInt32] {
        didSet { defaults.set(danmakuBlockedColors.map(Int.init), forKey: "danmakuBlockedColors") }
    }
    @Published var danmakuAllowsScroll: Bool { didSet { defaults.set(danmakuAllowsScroll, forKey: "danmakuAllowsScroll") } }
    @Published var danmakuAllowsTop: Bool { didSet { defaults.set(danmakuAllowsTop, forKey: "danmakuAllowsTop") } }
    @Published var danmakuAllowsBottom: Bool { didSet { defaults.set(danmakuAllowsBottom, forKey: "danmakuAllowsBottom") } }
    @Published var danmakuAllowsSubtitle: Bool { didSet { defaults.set(danmakuAllowsSubtitle, forKey: "danmakuAllowsSubtitle") } }
    @Published var danmakuAllowsSpecial: Bool { didSet { defaults.set(danmakuAllowsSpecial, forKey: "danmakuAllowsSpecial") } }
    /// 高级/代码/BAS 弹幕
    @Published var danmakuAllowsAdvanced: Bool { didSet { defaults.set(danmakuAllowsAdvanced, forKey: "danmakuAllowsAdvanced") } }
    /// 只显示高赞弹幕（实际可用的质量过滤）
    @Published var danmakuHighLikedOnly: Bool { didSet { defaults.set(danmakuHighLikedOnly, forKey: "danmakuHighLikedOnly") } }
    /// 保留"保护"位弹幕，不参与过滤
    @Published var danmakuProtectsShielded: Bool { didSet { defaults.set(danmakuProtectsShielded, forKey: "danmakuProtectsShielded") } }
    /// 智能过滤等级（0 = 关闭，语义 abs(weight) < level）
    @Published var danmakuSmartLevel: Int { didSet { defaults.set(danmakuSmartLevel, forKey: "danmakuSmartLevel") } }

    /// 把上面各项拼成过滤管线直接可用的值。
    var danmakuFilter: DanmakuFilterSettings {
        DanmakuFilterSettings(
            blockedKeywords: danmakuBlockedKeywordsText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty },
            blockedColors: Set(danmakuBlockedColors),
            allowsScroll: danmakuAllowsScroll,
            allowsTop: danmakuAllowsTop,
            allowsBottom: danmakuAllowsBottom,
            allowsAdvanced: danmakuAllowsAdvanced,
            allowsSubtitle: danmakuAllowsSubtitle,
            allowsSpecial: danmakuAllowsSpecial,
            highLikedOnly: danmakuHighLikedOnly,
            protectsShielded: danmakuProtectsShielded,
            smartLevel: danmakuSmartLevel,
            account: DanmakuBlockList.shared.activeRules
        )
    }

    /// 账号屏蔽列表变了也算过滤设置变了。
    private var blockListObserver: AnyCancellable?

    init() {
        defaults.register(defaults: ["appearance": AppearanceMode.system.rawValue,
                                     "rememberProgress": true, "showsUpNext": true, "defaultQuality": 80,
                                     "defaultSpeed": 1.0, "defaultDanmakuEnabled": true, "danmakuSimpleMode": false,
                                     "imageCacheLimitMB": 128, "bufferSeconds": 3.0,
                                     // 弹幕过滤：默认全开、不过滤，保持既有观感不变
                                     "danmakuAllowsScroll": true, "danmakuAllowsTop": true,
                                     "danmakuAllowsBottom": true, "danmakuAllowsSubtitle": true,
                                     "danmakuAllowsSpecial": true, "danmakuAllowsAdvanced": true,
                                     "danmakuProtectsShielded": true,
                                     "danmakuSmartLevel": 0,
                                     "danmakuHighLikedOnly": false,
                                     "danmakuOpacity": 0.9, "danmakuArea": 0.75, "danmakuFontScale": 1.0, "danmakuSpeed": 1.0])
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "system") ?? .system
        lowPowerMode = defaults.bool(forKey: "lowPowerMode")
        reduceAnimations = defaults.bool(forKey: "reduceAnimations")
        disableCardHover = defaults.bool(forKey: "disableCardHover")
        coverPreview = defaults.object(forKey: "coverPreview") == nil || defaults.bool(forKey: "coverPreview")
        disableBlur = defaults.bool(forKey: GlassPreference.key)
        glassSampling = GlassPreference.samples
        playerControlStyle = PlayerControlStyle(rawValue: defaults.string(forKey: "playerControlStyle") ?? "") ?? .glass
        // **缺省视为开启**：需求是"默认连续播放"。
        // `defaults.bool(forKey:)` 在键不存在时返回 `false`，直接用它会让
        // 首次启动的 App 打开视频就停着、自动连播到下一集也停着 —— 与需求相反。
        // 只有用户显式关过，才读到他设的 false。
        autoplay = (defaults.object(forKey: "autoplay") as? Bool) ?? true
        pauseAfterEnd = defaults.bool(forKey: "pauseAfterEnd")
        showsUpNext = defaults.bool(forKey: "showsUpNext")
        rememberProgress = defaults.bool(forKey: "rememberProgress")
        let savedQuality = defaults.integer(forKey: "defaultQuality")
        // 1080P+ (112) and 1080P60 (116) are alternative premium 1080P
        // tracks. Keep one preference and let the playurl API fall back from
        // 116 to 112 when a video has no high-frame-rate stream.
        defaultQuality = savedQuality == 112 ? 116 : savedQuality
        if savedQuality == 112 { defaults.set(116, forKey: "defaultQuality") }
        // 夹到当前上限：旧版本允许存 3.0，而现在上限是 2x（3x 会让 VLC 失声）。
        // 不夹的话，装过旧版的用户会带着一个"菜单里已不存在、却仍在生效"的倍速。
        defaultSpeed = min(Double(PlaybackController.maximumRate),
                           max(0.1, defaults.double(forKey: "defaultSpeed")))
        defaultDanmakuEnabled = defaults.bool(forKey: "defaultDanmakuEnabled")
        danmakuSimpleMode = defaults.bool(forKey: "danmakuSimpleMode")
        let limitMB = defaults.integer(forKey: "imageCacheLimitMB")
        imageCacheLimitMB = limitMB > 0 ? limitMB : 128
        let buffer = defaults.double(forKey: "bufferSeconds")
        bufferSeconds = [0, 1, 3, 5, 10, 20].contains(buffer) ? buffer : 3

        danmakuBlockedKeywordsText = defaults.string(forKey: "danmakuBlockedKeywords") ?? ""
        danmakuBlockedColors = (defaults.array(forKey: "danmakuBlockedColors") as? [Int] ?? [])
            .map { UInt32(truncatingIfNeeded: $0) }
        danmakuAllowsScroll = defaults.bool(forKey: "danmakuAllowsScroll")
        danmakuAllowsTop = defaults.bool(forKey: "danmakuAllowsTop")
        danmakuAllowsBottom = defaults.bool(forKey: "danmakuAllowsBottom")
        danmakuAllowsSubtitle = defaults.bool(forKey: "danmakuAllowsSubtitle")
        danmakuAllowsSpecial = defaults.bool(forKey: "danmakuAllowsSpecial")
        danmakuAllowsAdvanced = defaults.bool(forKey: "danmakuAllowsAdvanced")
        danmakuHighLikedOnly = defaults.bool(forKey: "danmakuHighLikedOnly")
        danmakuProtectsShielded = defaults.bool(forKey: "danmakuProtectsShielded")
        danmakuSmartLevel = [9, 10].contains(defaults.integer(forKey: "danmakuSmartLevel")) ? defaults.integer(forKey: "danmakuSmartLevel") : 0
        danmakuOpacity = min(1, max(0.2, defaults.double(forKey: "danmakuOpacity")))
        danmakuArea = [0.25, 0.5, 0.75, 1.0].contains(defaults.double(forKey: "danmakuArea")) ? defaults.double(forKey: "danmakuArea") : 0.75
        danmakuFontScale = min(1.5, max(0.7, defaults.double(forKey: "danmakuFontScale")))
        danmakuSpeed = min(2, max(0.5, defaults.double(forKey: "danmakuSpeed")))
        blockListObserver = DanmakuBlockList.shared.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
    }
}
