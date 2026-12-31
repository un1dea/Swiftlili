import SwiftUI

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
        VStack(alignment: .leading, spacing: 12) {
            Text("Swiftlili \(release.version)").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(noteLines.enumerated()), id: \.offset) { _, line in
                        Text(line.text)
                            .font(.system(size: 12, weight: line.isHeading ? .semibold : .regular))
                            .padding(.top, line.isHeading ? 6 : 0)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            footer
        }
        .padding(16)
        .frame(width: 340)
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
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100))%").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                Button("取消") { updater.cancel() }.buttonStyle(.pill)
            }
        case .downloaded:
            VStack(alignment: .leading, spacing: 8) {
                Text("下载完成。退出后把新版本拖到「应用程序」覆盖旧版本。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("打开安装包并退出") { updater.install() }.buttonStyle(.pillProminent)
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("在浏览器中查看") { NSWorkspace.shared.open(release.page) }.buttonStyle(.pill)
                    Spacer()
                    Button("重试") { updater.download() }.buttonStyle(.pillProminent)
                }
            }
        }
    }

    /// Release 说明是 Markdown：只取标题和条目，到「下载」一节为止。
    private var noteLines: [(text: String, isHeading: Bool)] {
        var lines: [(String, Bool)] = []
        for raw in release.notes.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            if line.hasPrefix("## 下载") { break }
            if line.isEmpty || line.hasPrefix("|") { continue }
            let isHeading = line.hasPrefix("#")
            if isHeading { line = String(line.drop { $0 == "#" || $0 == " " }) }
            else if line.hasPrefix("- ") { line = "• " + line.dropFirst(2) }
            lines.append((line, isHeading))
        }
        return lines
    }
}
