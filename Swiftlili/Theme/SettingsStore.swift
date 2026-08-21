import SwiftUI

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

@MainActor
final class SettingsStore: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    @Published var lowPowerMode: Bool { didSet { defaults.set(lowPowerMode, forKey: "lowPowerMode") } }
    @Published var reduceAnimations: Bool { didSet { defaults.set(reduceAnimations, forKey: "reduceAnimations") } }
    @Published var disableCardHover: Bool { didSet { defaults.set(disableCardHover, forKey: "disableCardHover") } }
    @Published var autoplay: Bool { didSet { defaults.set(autoplay, forKey: "autoplay") } }
    @Published var rememberProgress: Bool { didSet { defaults.set(rememberProgress, forKey: "rememberProgress") } }
    @Published var defaultQuality: Int { didSet { defaults.set(defaultQuality, forKey: "defaultQuality") } }
    @Published var defaultSpeed: Double { didSet { defaults.set(defaultSpeed, forKey: "defaultSpeed") } }
    @Published var defaultDanmakuEnabled: Bool { didSet { defaults.set(defaultDanmakuEnabled, forKey: "defaultDanmakuEnabled") } }
    @Published var limitImageCache: Bool { didSet { defaults.set(limitImageCache, forKey: "limitImageCache") } }

    init() {
        defaults.register(defaults: ["appearance": AppearanceMode.system.rawValue,
                                     "rememberProgress": true, "defaultQuality": 80,
                                     "defaultSpeed": 1.0, "defaultDanmakuEnabled": true,
                                     "limitImageCache": true])
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "system") ?? .system
        lowPowerMode = defaults.bool(forKey: "lowPowerMode")
        reduceAnimations = defaults.bool(forKey: "reduceAnimations")
        disableCardHover = defaults.bool(forKey: "disableCardHover")
        autoplay = defaults.bool(forKey: "autoplay")
        rememberProgress = defaults.bool(forKey: "rememberProgress")
        let savedQuality = defaults.integer(forKey: "defaultQuality")
        // 1080P+ (112) and 1080P60 (116) are alternative premium 1080P
        // tracks. Keep one preference and let the playurl API fall back from
        // 116 to 112 when a video has no high-frame-rate stream.
        defaultQuality = savedQuality == 112 ? 116 : savedQuality
        if savedQuality == 112 { defaults.set(116, forKey: "defaultQuality") }
        defaultSpeed = defaults.double(forKey: "defaultSpeed")
        defaultDanmakuEnabled = defaults.bool(forKey: "defaultDanmakuEnabled")
        limitImageCache = defaults.bool(forKey: "limitImageCache")
    }
}
