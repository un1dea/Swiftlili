import SwiftUI
import SwiftliliKit

/// 设置窗口（⌘,）。标准的分组表单：一组相关的选项一个分区，说明文字放在分区脚注里，
/// 开关就是开关，不再有"启用"按钮。按主题分成几页，窗口不用滚很长。
/// 设置窗口里的五个页面。窗口本身是 AppKit 的工具栏式标签（`SettingsWindowController`），
/// 每个标签是一个独立的表单；这样没有 SwiftUI `TabView` 那种灰色标签盒子，
/// 窗口也能按每页的内容高度调整。
enum SettingsPane: CaseIterable {
    case general, playback, danmaku, account, about

    var title: String {
        switch self {
        case .general: "通用"
        case .playback: "播放"
        case .danmaku: "弹幕"
        case .account: "账号与缓存"
        case .about: "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .playback: "play.rectangle"
        case .danmaku: "text.bubble"
        case .account: "person.crop.circle"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let pane: SettingsPane
    /// 量内容高度用：表单按内容撑开、不滚动。
    var measuring = false
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState
    @State private var cacheBytes: Int64 = 0
    @ObservedObject private var blockList = DanmakuBlockList.shared
    @State private var showsBlockList = false
    @State private var copiedLink = false

    var body: some View {
        Group {
            switch pane {
            case .general: general
            case .playback: playback
            case .danmaku: danmaku
            case .account: account
            case .about: about
            }
        }
        .environment(\.isMeasuringSettings, measuring)
        .frame(width: 520)
        .frame(minHeight: 200)
        .task { cacheBytes = ImageRepository.shared.diskCacheSize() }
    }

    // MARK: 通用

    private var general: some View {
        SettingsForm {
            SettingsGroup {
                FullWidthSegmented(
                    options: AppearanceMode.allCases.map { ($0.title, $0) },
                    selection: $settings.appearance)
            } footer: {
                Text("默认跟随系统的浅色 / 深色。")
            }
            SettingsGroup {
                Toggle("关闭视频卡片悬停效果", isOn: $settings.disableCardHover)
            } footer: {
                Text("鼠标经过视频卡片时不再放大封面、不再高亮标题。")
            }
            SettingsGroup {
                Toggle("封面悬停预览", isOn: $settings.coverPreview)
                    .disabled(settings.disableCardHover)
            } footer: {
                Text("鼠标停在视频卡片上时自动翻看视频画面。关闭悬停效果时不预览。")
            }
            SettingsGroup {
                HStack {
                    Text("播放控制栏")
                    Spacer()
                    FullWidthSegmented(
                        options: PlayerControlStyle.allCases.map { ($0.title, $0) },
                        selection: $settings.playerControlStyle, height: 18, fontSize: 12, fitsContent: true)
                        .fixedSize()
                }
            } footer: {
                Text("玻璃：浮在画面上的玻璃按钮。传统：通栏细进度条和无底色图标，像 B 站网页版。视频和直播都生效。")
            }
            SettingsGroup {
                Toggle("玻璃效果", isOn: $settings.glassEffects)
            } footer: {
                Text("关闭后，播放器控件、菜单、提示条和封面角标改用浅色或深色的半透明背景，可减轻显卡负担。侧边栏和工具栏由系统绘制，不受影响。")
            }
            if GlassAdaptation.isSupported {
                SettingsGroup {
                    Toggle("玻璃适应画面", isOn: $settings.glassSampling)
                        .disabled(!settings.glassEffects)
                } footer: {
                    Text("根据身后的视频画面和封面自动调整玻璃深浅。关闭后不再取样，玻璃跟随 App 的浅色 / 深色。")
                }
            }
        }
    }

    // MARK: 播放

    private var playback: some View {
        SettingsForm {
            SettingsGroup {
                Picker("默认清晰度", selection: $settings.defaultQuality) {
                    Text("最佳画质").tag(0); Text("4K").tag(120)
                    Text("1080P+ / 60帧").tag(116); Text("1080P").tag(80)
                    Text("720P / 60帧").tag(74); Text("720P").tag(64)
                    Text("480P").tag(32); Text("360P").tag(16)
                }
                Picker("默认倍速", selection: $settings.defaultSpeed) {
                    Text("0.5x").tag(0.5); Text("1.0x").tag(1.0); Text("1.25x").tag(1.25)
                    Text("1.5x").tag(1.5); Text("2.0x").tag(2.0)
                }
                Picker("起播缓冲", selection: $settings.bufferSeconds) {
                    Text("尽快起播").tag(0.0)
                    ForEach([1.0, 3.0, 5.0, 10.0, 20.0], id: \.self) { Text("\(Int($0)) 秒").tag($0) }
                }
            } footer: {
                Text("新打开视频时优先请求的清晰度，以及开始播放时应用的倍速。播放时换了清晰度，这里会跟着改；换到 HDR、杜比视界或 8K 时记为“最佳画质”。起播缓冲是开始播放前先攒够多少秒画面：越短起播越快，网络差时更容易卡顿。")
            }
            SettingsGroup {
                Toggle("打开视频后自动播放", isOn: $settings.autoplay)
                Toggle("记住播放进度", isOn: $settings.rememberProgress)
                Toggle("播完后暂停", isOn: $settings.pauseAfterEnd)
                Toggle("快结束时提示接下来播放", isOn: $settings.showsUpNext)
            } footer: {
                Text("“记住播放进度”：看过的视频接着上次位置播放，并持续上报进度；关闭后只在开始播放时上报一次，之后不再上报。“播完后暂停”：合集或分 P 播完当前这一集就停下，不自动接下一集。“快结束时提示接下来播放”：视频最后 30 秒弹出卡片；关闭后不弹，播完仍会自动接着播。")
            }
        }
    }

    // MARK: 弹幕

    private var danmaku: some View {
        SettingsForm {
            SettingsGroup {
                Toggle("默认开启弹幕", isOn: $settings.defaultDanmakuEnabled)
                Toggle("简洁模式", isOn: $settings.danmakuSimpleMode)
            } footer: {
                Text("播放时开关弹幕，“默认开启弹幕”会跟着改。简洁模式只显示普通的滚动弹幕；视频页里仍可临时切换。")
            }
            SettingsGroup {
                Picker("显示区域", selection: $settings.danmakuArea) {
                    Text("1/4").tag(0.25)
                    Text("半屏").tag(0.5)
                    Text("3/4").tag(0.75)
                    Text("全屏").tag(1.0)
                }
                Toggle("屏蔽顶部弹幕", isOn: inverted($settings.danmakuAllowsTop))
                Toggle("屏蔽底部弹幕", isOn: inverted($settings.danmakuAllowsBottom))
                Toggle("屏蔽高级弹幕", isOn: inverted($settings.danmakuAllowsAdvanced))
                Toggle("只显示高赞弹幕", isOn: $settings.danmakuHighLikedOnly)
                Picker("智能过滤", selection: $settings.danmakuSmartLevel) {
                    Text("关闭").tag(0)
                    Text("宽松").tag(9)
                    Text("严格").tag(10)
                }
                Toggle("保留受保护的弹幕", isOn: $settings.danmakuProtectsShielded)
            } header: {
                Text("过滤")
            } footer: {
                Text("“显示区域”与视频里的弹幕设置是同一项，两边互相同步，决定弹幕的疏密。高级弹幕指定位、渐隐、旋转的特效弹幕；只显示高赞会过滤掉约 99%。智能过滤按 B 站权重屏蔽，严格比宽松多屏蔽一档。受保护的弹幕不参与任何过滤。")
            }
            SettingsGroup {
                TextEditor(text: $settings.danmakuBlockedKeywordsText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 76)
            } header: {
                Text("屏蔽词")
            } footer: {
                Text("一行一个，不区分大小写，命中即整条不显示。只保存在这台电脑上。")
            }
            SettingsGroup {
                Toggle("同步哔哩哔哩账号屏蔽列表", isOn: $blockList.isSyncEnabled)
                HStack {
                    Text(blockList.isLoggedIn ? "账号里有 \(blockList.rules.count) 条屏蔽规则" : "登录后可用")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("管理…") { showsBlockList = true }.buttonStyle(.pill).disabled(!blockList.isLoggedIn)
                }
            } footer: {
                Text("开启后，账号里屏蔽的关键词、正则和用户在这里同样生效。")
            }
            .task { blockList.refreshIfStale() }
            .sheet(isPresented: $showsBlockList) { DanmakuBlockSheet() }
        }
    }

    // MARK: 账号与缓存

    private var account: some View {
        SettingsForm {
            SettingsGroup {
                if let user = appState.user {
                    HStack(spacing: 12) {
                        CachedAsyncImage.avatar(url: user.avatarURL, pointSize: 44)
                            .frame(width: 44, height: 44).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.name).font(.headline)
                            Text("UID \(user.id) · \(user.vipTitle)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("退出登录", role: .destructive) { Task { await appState.logout() } }.buttonStyle(.pillDestructive)
                } else {
                    Text("当前未登录").foregroundStyle(.secondary)
                    Button("扫码登录…") { appState.isShowingLogin = true }.buttonStyle(.pillProminent)
                }
            } header: {
                Text("账号")
            } footer: {
                Text("登录凭据只保存在这台 Mac 上，通过哔哩哔哩的二维码流程登录，不会要求输入密码。")
            }
            SettingsGroup {
                HStack {
                    Text("图片缓存")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file)).foregroundStyle(.secondary)
                }
                Picker("缓存上限", selection: $settings.imageCacheLimitMB) {
                    ForEach([64, 128, 256, 512, 1024, 2048, 4096], id: \.self) { Text($0 >= 1024 ? "\($0 / 1024) GB" : "\($0) MB").tag($0) }
                }
                Button("清除图片缓存") {
                    ImageRepository.shared.clearDiskCache()
                    cacheBytes = 0
                }
                .buttonStyle(.pill)
                .disabled(cacheBytes == 0)
            } header: {
                Text("缓存")
            } footer: {
                Text("缓存的封面和头像可以随时清除，之后会按需重新下载。")
            }
        }
    }

    // MARK: 关于

    private static let repository = URL(string: "https://github.com/un1dea/Swiftlili")!
    static let telegram = URL(string: "https://t.me/+VkeW6BCuUh5kNDQ5")!

    private var about: some View {
        SettingsForm {
            SettingsGroup {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Swiftlili").font(.headline)
                        Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("GitHub") { NSWorkspace.shared.open(Self.repository) }.buttonStyle(.pill)
                }
            } footer: {
                Text("非官方第三方哔哩哔哩客户端。")
            }
            SettingsGroup {
                HStack(alignment: .top, spacing: 0) {
                    qrCode("QRTelegram", title: "Telegram 群组") {
                        HStack(spacing: 8) {
                            Button("加入群组") { NSWorkspace.shared.open(Self.telegram) }.buttonStyle(.pillProminent)
                            Button(copiedLink ? "已复制" : "复制链接") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Self.telegram.absoluteString, forType: .string)
                                copiedLink = true
                            }
                            .buttonStyle(.pill)
                        }
                    }
                    qrCode("QRWeChat", title: "赞助支持") {
                        Text("用微信扫一扫").font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 28)
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                Text("赞助完全自愿，不影响任何功能。")
            }
        }
    }

    private func qrCode<Actions: View>(_ image: String, title: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            // 二维码固定白底，深色模式下也能扫。
            Image(image).resizable().scaledToFit().frame(width: 168, height: 168)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .accessibilityLabel(title + "二维码")
            actions()
        }
        .frame(maxWidth: .infinity)
    }

    /// "屏蔽某类弹幕"与存储的"允许某类弹幕"语义相反，直接绑会让界面与行为反着来。
    private func inverted(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { !value.wrappedValue }, set: { value.wrappedValue = !$0 })
    }
}

/// 设置页的表单容器。macOS 13+ 用系统的 grouped 表单；macOS 12 没有这个样式，
/// 默认 `Form` 会把内容在窗口里垂直居中、分区挤在一起，所以改成自己排：顶对齐、分区之间留间距、每组一张圆角卡片。
private struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isMeasuringSettings) private var measuring

    var body: some View {
        if #available(macOS 13.0, *) {
            Form { content }.formStyle(.grouped).fixedSize(horizontal: false, vertical: measuring)
        } else if measuring {
            stack
        } else {
            ScrollView { stack }
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 20) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct MeasuringSettingsKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var isMeasuringSettings: Bool {
        get { self[MeasuringSettingsKey.self] }
        set { self[MeasuringSettingsKey.self] = newValue }
    }
}

/// 设置页里的一个分区：标题（可选）+ 一组控件 + 脚注。用法与 `Section` 相同。
private struct SettingsGroup<Content: View, Header: View, Footer: View>: View {
    let content: Content
    let header: Header
    let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content(); self.header = header(); self.footer = footer()
    }

    var body: some View {
        if #available(macOS 13.0, *) {
            Section { content } header: { header } footer: { footer }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                header.font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
                VStack(alignment: .leading, spacing: 12) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                footer.font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }
}

extension SettingsGroup where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}
