import SwiftUI
import SwiftliliKit

/// 设置页（「我的」里进入；未登录也能进）。分区与 macOS 版一致：通用 / 播放 / 弹幕 / 缓存 / 关于。
struct MobileSettingsScreen: View {
    var showsAbout = false
    @EnvironmentObject private var settings: MobileSettings
    @Environment(\.dismiss) private var dismiss
    @State private var cacheBytes = 0
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BiliSegmentedPicker(items: Array(MobileAppearance.allCases), title: { $0.title }, selection: $settings.appearance, fillsWidth: true)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .accessibilityLabel("外观")
                } footer: { Text("默认跟随系统的浅色 / 深色。") }

                Section {
                    Picker("封面比例", selection: $settings.coverAspect) {
                        ForEach(MobileCoverAspect.allCases) { Text($0.title).tag($0) }
                    }
                } footer: { Text("影响首页、热门、搜索、我的等视频列表；4:3 的封面更高，会裁掉画面左右两边。") }

                Section {
                    Picker("默认清晰度", selection: $settings.defaultQuality) {
                        ForEach(MobileSettings.qualities, id: \.value) { Text($0.title).tag($0.value) }
                    }
                    Picker("默认倍速", selection: $settings.defaultSpeed) {
                        ForEach(MobileSettings.speeds, id: \.self) { Text(String(format: "%gx", $0)).tag($0) }
                    }
                    Picker("起播缓冲", selection: $settings.bufferSeconds) {
                        ForEach(MobileSettings.bufferOptions, id: \.self) { Text($0 == 0 ? "尽快起播" : "\(Int($0)) 秒").tag($0) }
                    }
                } header: { Text("播放") } footer: { Text("新打开视频时优先请求的清晰度，以及开始播放时应用的倍速。播放时换了清晰度，这里会跟着改；换到 HDR、杜比视界或 8K 时记为“最佳画质”。起播缓冲是开始播放前先攒够多少秒画面：越短起播越快，网络差时更容易卡顿。") }

                Section {
                    BiliSegmentedPicker(items: Array(PlayerControlStyle.allCases), title: { $0.title }, selection: $settings.playerControlStyle, fillsWidth: true)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .accessibilityLabel("播放界面")
                } header: { Text("播放界面") } footer: { Text("传统版照 B 站客户端：没有玻璃按钮，细进度条，播放键在左下角。") }

                Section {
                    Toggle("打开视频后自动播放", isOn: $settings.autoplay)
                    Toggle("记住播放进度", isOn: $settings.rememberProgress)
                    Toggle("播完后暂停", isOn: $settings.pauseAfterEnd)
                    Toggle("快结束时提示接下来播放", isOn: $settings.showsUpNext)
                } footer: { Text("“播完后暂停”：播完当前视频就停下，不自动接下一集或相关推荐。“快结束时提示接下来播放”：视频最后 30 秒弹出卡片；关闭后不弹，播完仍会自动接着播。“记住播放进度”：从历史记录进入的视频会接着上次位置播放，并持续上报播放进度。关闭后只在开始播放时上报一次（历史里有这条记录），之后不再上报进度。") }

                Section {
                    Toggle("微光效果", isOn: $settings.ambientGlow)
                } footer: { Text("让画面的光色晕染到视频上下方。关闭后不再取色，更省电。竖屏、HDR 和杜比视界视频不显示微光。") }

                Section {
                    Toggle("默认开启弹幕", isOn: $settings.defaultDanmakuEnabled)
                    Toggle("简洁模式", isOn: $settings.danmakuSimpleMode)
                } header: { Text("弹幕") } footer: { Text("播放时开关弹幕，“默认开启弹幕”会跟着改。简洁模式只显示普通的滚动弹幕。") }

                Section {
                    Picker("显示区域", selection: $settings.danmakuArea) {
                        Text("1/4").tag(0.25); Text("半屏").tag(0.5); Text("3/4").tag(0.75); Text("全屏").tag(1.0)
                    }
                    Toggle("屏蔽顶部弹幕", isOn: inverted($settings.danmakuAllowsTop))
                    Toggle("屏蔽底部弹幕", isOn: inverted($settings.danmakuAllowsBottom))
                    Toggle("屏蔽高级弹幕", isOn: inverted($settings.danmakuAllowsAdvanced))
                    Toggle("只显示高赞弹幕", isOn: $settings.danmakuHighLikedOnly)
                    Picker("智能过滤", selection: $settings.danmakuSmartLevel) {
                        Text("关闭").tag(0); Text("宽松").tag(9); Text("严格").tag(10)
                    }
                    Toggle("保留受保护的弹幕", isOn: $settings.danmakuProtectsShielded)
                } header: { Text("弹幕过滤") } footer: {
                    Text("高级弹幕指定位、渐隐、旋转的特效弹幕；只显示高赞会过滤掉约 99%。智能过滤按 B 站权重屏蔽，严格比宽松多屏蔽一档。受保护的弹幕不参与任何过滤。")
                }

                Section {
                    NavigationLink("屏蔽词") { DanmakuBlockScreen() }
                } footer: { Text("命中的弹幕不显示。可以同步哔哩哔哩账号里的屏蔽列表。") }

                Section {
                    HStack {
                        Text("图片缓存")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64(cacheBytes), countStyle: .file)).foregroundStyle(.secondary)
                    }
                    Picker("缓存上限", selection: $settings.imageCacheLimitMB) {
                        ForEach(ImageCache.limitOptions, id: \.self) { Text($0 >= 1024 ? "\($0 / 1024) GB" : "\($0) MB").tag($0) }
                    }
                    Button("清除图片缓存", role: .destructive) { confirmClear = true }
                        .disabled(cacheBytes == 0)
                } header: { Text("缓存") } footer: {
                    Text("缓存的封面和头像可以随时清除，之后会按需重新下载。")
                }

                if showsAbout {
                    Section {
                        NavigationLink("关于") { AboutScreen() }
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("清除图片缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除", role: .destructive) { ImageCache.shared.clear(); cacheBytes = ImageCache.shared.diskUsage }
            }
            .onAppear { cacheBytes = ImageCache.shared.diskUsage }
        }
    }

    /// 「屏蔽某类」与存储的「允许某类」语义相反。
    private func inverted(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { !value.wrappedValue }, set: { value.wrappedValue = !$0 })
    }
}
