import SwiftUI

/// 设置窗口（⌘,）。标准的分组表单：一组相关的选项一个分区，说明文字放在分区脚注里，
/// 开关就是开关，不再有"启用"按钮。按主题分成几页，窗口不用滚很长。
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        TabView {
            general.tabItem { Label("通用", systemImage: "gearshape") }
            playback.tabItem { Label("播放", systemImage: "play.rectangle") }
            danmaku.tabItem { Label("弹幕", systemImage: "text.bubble") }
            account.tabItem { Label("账号与缓存", systemImage: "person.crop.circle") }
        }
        .frame(width: 520, height: 520)
        .task { cacheBytes = ImageRepository.shared.diskCacheSize() }
    }

    // MARK: 通用

    private var general: some View {
        Form {
            Section {
                Picker("外观", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("默认跟随系统的浅色 / 深色。")
            }
            Section {
                Toggle("关闭视频卡片悬停效果", isOn: $settings.disableCardHover)
            } footer: {
                Text("鼠标经过视频卡片时不再放大封面、不再高亮标题。")
            }
        }
        .groupedForm()
    }

    // MARK: 播放

    private var playback: some View {
        Form {
            Section {
                Picker("默认清晰度", selection: $settings.defaultQuality) {
                    Text("自动").tag(0); Text("4K").tag(120)
                    Text("1080P+ / 60帧").tag(116); Text("1080P").tag(80)
                    Text("720P").tag(64); Text("480P").tag(32)
                }
                Picker("默认倍速", selection: $settings.defaultSpeed) {
                    Text("0.5x").tag(0.5); Text("1.0x").tag(1.0); Text("1.25x").tag(1.25)
                    Text("1.5x").tag(1.5); Text("2.0x").tag(2.0)
                }
            } footer: {
                Text("新打开视频时优先请求的清晰度，以及开始播放时应用的倍速。")
            }
            Section {
                Toggle("打开视频后自动播放", isOn: $settings.autoplay)
                Toggle("记住播放进度", isOn: $settings.rememberProgress)
                Toggle("播完后暂停", isOn: $settings.pauseAfterEnd)
            } footer: {
                Text("“播完后暂停”：合集或分 P 播完当前这一集就停下，不自动接下一集。")
            }
        }
        .groupedForm()
    }

    // MARK: 弹幕

    private var danmaku: some View {
        Form {
            Section {
                Toggle("默认开启弹幕", isOn: $settings.defaultDanmakuEnabled)
                Toggle("简洁模式", isOn: $settings.danmakuSimpleMode)
            } footer: {
                Text("简洁模式只显示普通的滚动弹幕；视频页里仍可临时切换。")
            }
            Section {
                Picker("密度", selection: $settings.danmakuDensityPercent) {
                    ForEach(DanmakuFilterSettings.densityChoices, id: \.self) { choice in
                        Text(choice == 100 ? "全部" : "\(choice)%").tag(choice)
                    }
                }
                Toggle("屏蔽顶部弹幕", isOn: inverted($settings.danmakuAllowsTop))
                Toggle("屏蔽底部弹幕", isOn: inverted($settings.danmakuAllowsBottom))
                Toggle("屏蔽高级弹幕", isOn: inverted($settings.danmakuAllowsAdvanced))
                Toggle("只显示高赞弹幕", isOn: $settings.danmakuHighLikedOnly)
            } header: {
                Text("过滤")
            } footer: {
                Text("密度按时间均匀抽稀，不是只砍后半段。高级弹幕指代码 / BAS / 特效弹幕。只显示高赞弹幕过滤很强，实测只剩约 1%。")
            }
            Section {
                Picker("智能过滤等级", selection: $settings.danmakuSmartLevel) {
                    ForEach(0...10, id: \.self) { Text($0 == 0 ? "关闭" : "\($0)").tag($0) }
                }
                Toggle("保留受保护的弹幕", isOn: $settings.danmakuProtectsShielded)
            } footer: {
                Text("按 B 站权重屏蔽。实测权重集中在 8–11，因此只有 9 和 10 两档有实际效果。带保护属性的弹幕不参与任何过滤。")
            }
            Section {
                TextEditor(text: $settings.danmakuBlockedKeywordsText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 76)
            } header: {
                Text("屏蔽词")
            } footer: {
                Text("一行一个，不区分大小写，命中即整条不显示。")
            }
        }
        .groupedForm()
    }

    // MARK: 账号与缓存

    private var account: some View {
        Form {
            Section {
                if let user = appState.user {
                    HStack(spacing: 12) {
                        CachedAsyncImage.avatar(url: user.avatarURL, pointSize: 44)
                            .frame(width: 44, height: 44).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.name).font(.headline)
                            Text("UID \(user.id) · \(user.vipTitle)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("退出登录", role: .destructive) { Task { await appState.logout() } }
                } else {
                    Text("当前未登录").foregroundStyle(.secondary)
                    Button("扫码登录…") { appState.isShowingLogin = true }
                }
            } header: {
                Text("账号")
            } footer: {
                Text("登录凭据只保存在这台 Mac 上，通过哔哩哔哩的二维码流程登录，不会要求输入密码。")
            }
            Section {
                HStack {
                    Text("图片缓存")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)).foregroundStyle(.secondary)
                }
                Toggle("限制图片缓存大小", isOn: $settings.limitImageCache)
                Button("清除图片缓存") {
                    ImageRepository.shared.clearDiskCache()
                    cacheBytes = 0
                }
                .disabled(cacheBytes == 0)
            } header: {
                Text("缓存")
            } footer: {
                Text("缓存的封面和头像可以随时清除，之后会按需重新下载。")
            }
        }
        .groupedForm()
    }

    /// "屏蔽某类弹幕"与存储的"允许某类弹幕"语义相反，直接绑会让界面与行为反着来。
    private func inverted(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { !value.wrappedValue }, set: { value.wrappedValue = !$0 })
    }
}

private extension View {
    /// macOS 13+ 用系统的 grouped 表单样式；macOS 12 没有这个样式，保持默认表单。
    @ViewBuilder func groupedForm() -> some View {
        if #available(macOS 13.0, *) { self.formStyle(.grouped) } else { self.padding(20) }
    }
}
