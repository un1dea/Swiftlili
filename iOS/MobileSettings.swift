import UIKit
import Combine
import SwiftUI
import SwiftliliKit

enum MobileAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "跟随系统"; case .light: "浅色"; case .dark: "深色" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

/// iOS 端设置（与 macOS 版同名同义，键名一致）。存 `UserDefaults`，各处读取当前值。
@MainActor
final class MobileSettings: ObservableObject {
    static let shared = MobileSettings()
    private let defaults = UserDefaults.standard

    // 通用
    /// 直接给所有窗口（含已弹出的设置页所在窗口）设外观，立即生效。
    static func applyWindowStyle(_ mode: MobileAppearance) {
        let style: UIUserInterfaceStyle = switch mode { case .system: .unspecified; case .light: .light; case .dark: .dark }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }

    @Published var appearance: MobileAppearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance"); Self.applyWindowStyle(appearance) } }
    // 播放
    @Published var defaultQuality: Int { didSet { defaults.set(defaultQuality, forKey: "defaultQuality") } }
    @Published var defaultSpeed: Double { didSet { defaults.set(defaultSpeed, forKey: "defaultSpeed") } }
    @Published var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "autoplay") } }
    @Published var rememberProgress: Bool { didSet { defaults.set(rememberProgress, forKey: "rememberProgress") } }
    // 弹幕
    @Published var defaultDanmakuEnabled: Bool { didSet { defaults.set(defaultDanmakuEnabled, forKey: "defaultDanmakuEnabled") } }
    @Published var danmakuSimpleMode: Bool { didSet { defaults.set(danmakuSimpleMode, forKey: "danmakuSimpleMode") } }
    @Published var danmakuArea: Double { didSet { defaults.set(danmakuArea, forKey: "danmakuArea") } }
    @Published var danmakuAllowsTop: Bool { didSet { defaults.set(danmakuAllowsTop, forKey: "danmakuAllowsTop") } }
    @Published var danmakuAllowsBottom: Bool { didSet { defaults.set(danmakuAllowsBottom, forKey: "danmakuAllowsBottom") } }
    @Published var danmakuAllowsAdvanced: Bool { didSet { defaults.set(danmakuAllowsAdvanced, forKey: "danmakuAllowsAdvanced") } }
    @Published var danmakuHighLikedOnly: Bool { didSet { defaults.set(danmakuHighLikedOnly, forKey: "danmakuHighLikedOnly") } }
    @Published var danmakuSmartLevel: Int { didSet { defaults.set(danmakuSmartLevel, forKey: "danmakuSmartLevel") } }
    @Published var danmakuProtectsShielded: Bool { didSet { defaults.set(danmakuProtectsShielded, forKey: "danmakuProtectsShielded") } }
    @Published var danmakuBlockedKeywordsText: String { didSet { defaults.set(danmakuBlockedKeywordsText, forKey: "danmakuBlockedKeywords") } }
    // 缓存
    @Published var limitImageCache: Bool { didSet { defaults.set(limitImageCache, forKey: "limitImageCache") } }

    static let speeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    static let qualities: [(title: String, value: Int)] = [
        ("自动", 0), ("4K", 120), ("1080P+ / 60帧", 116), ("1080P", 80), ("720P", 64), ("480P", 32)
    ]

    init() {
        defaults.register(defaults: [
            "appearance": MobileAppearance.system.rawValue, "defaultQuality": 80, "defaultSpeed": 1.0,
            "autoplay": true, "rememberProgress": true, "defaultDanmakuEnabled": true, "danmakuSimpleMode": false,
            "danmakuArea": 0.75, "danmakuAllowsTop": true, "danmakuAllowsBottom": true, "danmakuAllowsAdvanced": true,
            "danmakuHighLikedOnly": false, "danmakuSmartLevel": 0, "danmakuProtectsShielded": true,
            "limitImageCache": true,
        ])
        appearance = MobileAppearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        let quality = defaults.integer(forKey: "defaultQuality")
        defaultQuality = quality == 112 ? 116 : quality
        defaultSpeed = Self.speeds.contains(defaults.double(forKey: "defaultSpeed")) ? defaults.double(forKey: "defaultSpeed") : 1.0
        autoplay = defaults.bool(forKey: "autoplay")
        rememberProgress = defaults.bool(forKey: "rememberProgress")
        defaultDanmakuEnabled = defaults.bool(forKey: "defaultDanmakuEnabled")
        danmakuSimpleMode = defaults.bool(forKey: "danmakuSimpleMode")
        let area = defaults.double(forKey: "danmakuArea")
        danmakuArea = [0.25, 0.5, 0.75, 1.0].contains(area) ? area : 0.75
        danmakuAllowsTop = defaults.bool(forKey: "danmakuAllowsTop")
        danmakuAllowsBottom = defaults.bool(forKey: "danmakuAllowsBottom")
        danmakuAllowsAdvanced = defaults.bool(forKey: "danmakuAllowsAdvanced")
        danmakuHighLikedOnly = defaults.bool(forKey: "danmakuHighLikedOnly")
        let smart = defaults.integer(forKey: "danmakuSmartLevel")
        danmakuSmartLevel = [9, 10].contains(smart) ? smart : 0
        danmakuProtectsShielded = defaults.bool(forKey: "danmakuProtectsShielded")
        danmakuBlockedKeywordsText = defaults.string(forKey: "danmakuBlockedKeywords") ?? ""
        limitImageCache = defaults.bool(forKey: "limitImageCache")
    }

    /// 拼成弹幕过滤管线直接可用的值。简洁模式 = 只留普通滚动弹幕。
    var danmakuFilter: DanmakuFilterSettings {
        var filter = DanmakuFilterSettings(
            blockedKeywords: danmakuBlockedKeywordsText.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            allowsTop: danmakuAllowsTop, allowsBottom: danmakuAllowsBottom,
            allowsAdvanced: danmakuAllowsAdvanced, allowsSubtitle: false, allowsSpecial: danmakuAllowsAdvanced,
            highLikedOnly: danmakuHighLikedOnly, protectsShielded: danmakuProtectsShielded, smartLevel: danmakuSmartLevel)
        if danmakuSimpleMode {
            filter.allowsTop = false; filter.allowsBottom = false
            filter.allowsAdvanced = false; filter.allowsSpecial = false
        }
        return filter
    }
}
