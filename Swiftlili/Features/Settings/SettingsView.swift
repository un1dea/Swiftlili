import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("设置").font(.system(size: 26, weight: .semibold))
                settingsCard("播放", symbol: "play.rectangle") {
                    settingRow("默认清晰度", detail: "新打开视频时优先请求") {
                        Picker("", selection: $settings.defaultQuality) {
                            Text("自动").tag(0); Text("4K").tag(120)
                            Text("1080P+ / 60帧").tag(116)
                            Text("1080P").tag(80)
                            Text("720P").tag(64)
                            Text("480P").tag(32)
                        }.labelsHidden().frame(width: 130)
                    }
                    Divider()
                    settingRow("默认倍速", detail: "播放器开始播放时应用") {
                        Picker("", selection: $settings.defaultSpeed) {
                            Text("0.5x").tag(0.5); Text("1.0x").tag(1.0)
                            Text("1.25x").tag(1.25); Text("1.5x").tag(1.5)
                            Text("2.0x").tag(2.0)
                        }.labelsHidden().frame(width: 110)
                    }
                    Divider()
                    toggleRow("自动播放", detail: "进入视频页后立即播放", value: $settings.autoplay)
                    Divider()
                    toggleRow("播完暂停", detail: "合集 / 分P 播完这一集就停下，不自动接下一集", value: $settings.pauseAfterEnd)
                    Divider()
                    toggleRow("记忆播放进度", detail: "保留观看进度设置", value: $settings.rememberProgress)
                    Divider()
                    toggleRow("默认开启弹幕", detail: "进入视频页时自动打开弹幕", value: $settings.defaultDanmakuEnabled)
                    Divider()
                    toggleRow("简洁弹幕模式", detail: "全局默认只显示普通滚动弹幕；视频页仍可临时切换", value: $settings.danmakuSimpleMode)
                }
                settingsCard("弹幕过滤", symbol: "text.bubble") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("屏蔽词")
                        Text("一行一个；大小写不敏感，命中即整条不显示")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextEditor(text: $settings.danmakuBlockedKeywordsText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 76)
                        .padding(6)
                        .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.separator))

                    Divider()
                    settingRow("密度档位", detail: "按时间均匀抽稀，不是只砍后半段") {
                        Picker("", selection: $settings.danmakuDensityPercent) {
                            ForEach(DanmakuFilterSettings.densityChoices, id: \.self) { choice in
                                Text(choice == 100 ? "全部" : "\(choice)%").tag(choice)
                            }
                        }.labelsHidden().frame(width: 110)
                    }
                    Divider()
                    toggleRow("屏蔽顶部弹幕", detail: "固定悬停在画面上方的弹幕", value: $settings.danmakuAllowsTop, inverted: true)
                    Divider()
                    toggleRow("屏蔽底部弹幕", detail: "固定悬停在画面下方的弹幕", value: $settings.danmakuAllowsBottom, inverted: true)
                    Divider()
                    toggleRow("只显示高赞弹幕", detail: "过滤极强，实测只剩约 1%", value: $settings.danmakuHighLikedOnly)
                    Divider()
                    toggleRow("屏蔽高级弹幕", detail: "代码 / BAS / 特效弹幕", value: $settings.danmakuAllowsAdvanced, inverted: true)
                    Divider()
                    settingRow("智能过滤等级", detail: "按 B 站权重屏蔽；实测权重集中在 8~11，因此只有 9 / 10 档有效") {
                        Picker("", selection: $settings.danmakuSmartLevel) {
                            ForEach(0...10, id: \.self) { level in
                                Text(level == 0 ? "关闭" : "\(level)").tag(level)
                            }
                        }.labelsHidden().frame(width: 110)
                    }
                    Divider()
                    toggleRow("保留保护弹幕", detail: "带保护属性的弹幕不参与任何过滤", value: $settings.danmakuProtectsShielded)
                }
                settingsCard("外观", symbol: "paintbrush") {
                    Picker("主题切换", selection: Binding(get: { settings.appearance }, set: { settings.appearance = $0 })) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }
                settingsCard("性能", symbol: "speedometer") {
                    toggleRow("低功耗模式（待开发）", detail: "降低动画及后台活动", value: $settings.lowPowerMode, enabled: false)
                    Divider()
                    toggleRow("减少动画（待开发）", detail: "减少界面动态效果", value: $settings.reduceAnimations, enabled: false)
                    Divider()
                    toggleRow("关闭视频卡片 Hover（待开发）", detail: "鼠标经过时不显示动画", value: $settings.disableCardHover, enabled: false)
                    Divider()
                    toggleRow("限制图片缓存", detail: "使用内存与磁盘缓存上限", value: $settings.limitImageCache)
                }
                settingsCard("账号", symbol: "person.crop.circle") {
                    if let user = appState.user {
                        HStack(spacing: 12) {
                            CachedAsyncImage(url: user.avatarURL, placeholderSymbol: "person.crop.circle")
                                .frame(width: 44, height: 44).clipShape(Circle())
                            VStack(alignment: .leading) { Text(user.name).font(.headline); Text("UID \(user.id)").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Button("退出登录") { Task { await appState.logout() } }
                        }
                    } else {
                        HStack { Text("当前未登录").foregroundStyle(.secondary); Spacer(); Button("扫码登录") { appState.isShowingLogin = true } }
                    }
                }
                settingsCard("缓存", symbol: "internaldrive") {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) { Text("图片缓存"); Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("清除缓存") { ImageRepository.shared.clearDiskCache(); cacheBytes = 0 }.disabled(cacheBytes == 0)
                    }
                }
            }
            .padding(Metrics.pagePadding)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppTheme.background)
        .task { cacheBytes = ImageRepository.shared.diskCacheSize() }
    }

    private func settingsCard<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol).font(.headline).foregroundStyle(Color.accentColor)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.separator))
    }

    private func settingRow<Control: View>(_ title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack { VStack(alignment: .leading, spacing: 3) { Text(title); Text(detail).font(.caption).foregroundStyle(.secondary) }; Spacer(); control() }
    }

    private func toggleRow(
        _ title: String,
        detail: String,
        value: Binding<Bool>,
        enabled: Bool = true,
        inverted: Bool = false
    ) -> some View {
        // `inverted` 用于"屏蔽某类弹幕"这类开关：它和存储的"允许某类弹幕"
        // 语义正好相反，直接绑会让界面与行为反着来。
        let binding = inverted
            ? Binding(get: { !value.wrappedValue }, set: { value.wrappedValue = !$0 })
            : value
        return settingRow(title, detail: detail) { Toggle("", isOn: binding).labelsHidden().toggleStyle(.switch) }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
    }
}
