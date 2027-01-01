import SwiftUI
import SwiftliliKit

/// 侧栏底部的更新入口：有新版本时才出现，点开看更新内容和下载。
struct SidebarUpdateButton: View {
    @ObservedObject private var updater = AppUpdater.shared
    @State private var hovering = false
    @State private var showsDetail = false

    var body: some View {
        if let release = updater.release {
            Button { showsDetail.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").frame(width: 20)
                    Text("新版本 \(release.version)").lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.horizontal, 10).padding(.top, 8)
            .popover(isPresented: $showsDetail, arrowEdge: .trailing) {
                UpdatePopover(release: release).glassPopover()
            }
            #if DEBUG
            // 调试：`-debugUpdateOpen YES` 直接弹出详情。
            .onAppear { if UserDefaults.standard.bool(forKey: "debugUpdateOpen") { showsDetail = true } }
            #endif
        }
    }
}

private struct UpdatePopover: View {
    let release: AppUpdater.Release
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !release.noteLines.isEmpty {
                // 高度跟着内容走，超过上限才滚动。
                ScrollView { noteList }
                    .frame(maxHeight: 240)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TelegramRow()
            footer
        }
        .padding(16)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                .padding(-4)   // 图标自带一圈透明边，抵掉后和下面的文字左对齐
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Swiftlili \(release.version)").font(.system(size: 15, weight: .semibold))
                Text("当前版本 \(AppRelease.currentVersion) · \(ByteCountFormatter.string(fromByteCount: release.size, countStyle: .file))")
                    .font(.system(size: 12)).foregroundStyle(Color.glassSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var noteList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(release.noteLines.enumerated()), id: \.offset) { index, line in
                switch line.kind {
                case .heading:
                    Text(line.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.glassSecondary)
                        .padding(.top, index == 0 ? 0 : 8)
                case .group:
                    Text(line.text).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                case .item:
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(Color.glassSecondary).frame(width: 4, height: 4)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2.5 }
                            .accessibilityHidden(true)
                        noteText(line.text)
                    }
                case .text:
                    noteText(line.text)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func noteText(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var footer: some View {
        switch updater.phase {
        case .idle:
            HStack {
                Button("跳过此版本") { updater.skip() }.buttonStyle(.pill)
                Spacer()
                Button("下载更新") { updater.download() }.buttonStyle(.pillProminent)
            }
        case .downloading(let fraction):
            HStack(spacing: 10) {
                ProgressView(value: min(max(fraction, 0), 1)).accessibilityLabel("正在下载")
                // 宽度固定，数字变长时进度条不跟着缩。
                Text("\(Int(fraction * 100))%").font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.glassSecondary).frame(width: 36, alignment: .trailing)
                Button("取消") { updater.cancel() }.buttonStyle(.pill)
            }
        case .downloaded:
            VStack(alignment: .leading, spacing: 12) {
                message("下载完成。退出后把新版本拖到「应用程序」覆盖旧版本。", icon: "checkmark.circle.fill", color: .green)
                HStack {
                    Spacer()
                    Button("打开安装包并退出") { updater.install() }.buttonStyle(.pillProminent)
                }
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 12) {
                message(reason, icon: "exclamationmark.triangle.fill", color: .orange)
                HStack {
                    Button("在浏览器中查看") { NSWorkspace.shared.open(release.page) }.buttonStyle(.pill)
                    Spacer()
                    Button("重试") { updater.download() }.buttonStyle(.pillProminent)
                }
            }
        }
    }

    private func message(_ text: String, icon: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }
}

/// 交流群入口：整行可点，在浏览器 / Telegram 里打开邀请链接。
private struct TelegramRow: View {
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button { NSWorkspace.shared.open(SettingsView.telegram) } label: {
            HStack(spacing: 10) {
                Image("IconTelegram").resizable().frame(width: 22, height: 22)
                Text("Swiftlili 交流群").font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.glassSecondary)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(hovering ? Color.glassHover : .clear, in: shape)
            .background(Color.glassFill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("加入 Swiftlili Telegram 交流群")
    }
}
