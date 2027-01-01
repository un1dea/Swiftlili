import SwiftUI
import SwiftliliKit

/// 首页列表最上面的新版本提示卡：跟着内容滚走，不弹窗、不遮内容；叉号关掉后这个版本不再出现。
struct UpdateBanner: View {
    let release: AppRelease
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    AppIconImage(size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("新版本 \(release.version) 来了").font(.subheadline.weight(.semibold))
                        Text("看看更新了什么").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("不再提醒这个版本")
        }
        // 内容层不用玻璃：主题色淡底，在一片封面上面够显眼。
        .background(Color("AccentColor").opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, VideoGridMetrics.margin)
        .padding(.top, 12)
    }
}

/// 点开提示卡后的弹层：更新说明、交流群、去下载。
struct UpdateSheet: View {
    let release: AppRelease
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if !release.noteLines.isEmpty { notes }
                }
                .padding(.vertical, 12)
                .sheetContentMargins()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .fixedSheetBackground()
            .navigationTitle("发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents(SafeInsets.hasSideStatusBar ? [.large] : [.medium, .large])   // Duo 合上时很矮，半高放不下
    }

    private var header: some View {
        HStack(spacing: 14) {
            AppIconImage(size: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text("Swiftlili \(release.version)").font(.title3.weight(.semibold))
                Text("当前版本 \(AppRelease.currentVersion) · \(ByteCountFormatter.string(fromByteCount: release.size, countStyle: .file))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(release.noteLines.enumerated()), id: \.offset) { index, line in
                switch line.kind {
                case .heading:
                    Text(line.text).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, index == 0 ? 0 : 10)
                        .accessibilityAddTraits(.isHeader)
                case .group:
                    Text(line.text).fontWeight(.semibold).padding(.top, 4)
                case .item:
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(line.text)
                    }
                case .text:
                    Text(line.text)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var telegram: some View {
        Button { openURL(AboutScreen.telegram) } label: {
            HStack(spacing: 12) {
                Image("IconTelegram").resizable().frame(width: 28, height: 28)
                Text("Swiftlili 交流群").font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).frame(minHeight: 52)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("加入 Swiftlili Telegram 交流群")
    }

    /// 固定在底部：说明再长，交流群和下载也一直看得到。
    private var actions: some View {
        VStack(spacing: 8) {
            telegram.padding(.bottom, 4)
            Button { openURL(release.page) } label: {
                Text("前往下载").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color("AccentColor"), in: Capsule())
            }
            .buttonStyle(.plain)
            Text("下载后用你平时的签名工具覆盖安装").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 10)
        .sheetContentMargins()
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

/// 圆角的 App 图标。
struct AppIconImage: View {
    let size: CGFloat

    var body: some View {
        if let icon = AboutScreen.appIcon {
            Image(uiImage: icon).resizable().frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}
