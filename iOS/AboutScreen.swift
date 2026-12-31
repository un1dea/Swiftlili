import Photos
import SwiftUI
import UIKit

/// 「我的」更多菜单弹出的关于页。
struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AboutScreen()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
    }
}

/// 关于页：版本号、GitHub、Telegram 群组、微信赞助码。
struct AboutScreen: View {
    private static let repository = URL(string: "https://github.com/un1dea/Swiftlili")!
    private static let telegram = URL(string: "https://t.me/+VkeW6BCuUh5kNDQ5")!

    @State private var copiedLink = false
    /// 保存收款码的结果；按钮下面一行字。
    @State private var saveResult: String?

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    if let icon = Self.appIcon {
                        Image(uiImage: icon).resizable().frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                            .accessibilityHidden(true)
                    }
                    Text("Swiftlili").font(.title2.bold())
                    Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section {
                Link(destination: Self.repository) { external("GitHub") }
            } footer: { Text("非官方第三方哔哩哔哩客户端。") }

            Section {
                Link(destination: Self.telegram) { external("加入群组") }
                Button(copiedLink ? "已复制链接" : "复制链接") {
                    UIPasteboard.general.url = Self.telegram
                    copiedLink = true
                }
                qrCode("QRTelegram", label: "Telegram 群组二维码")
            } header: { Text("Telegram 群组") }

            Section {
                qrCode("QRWeChat", label: "微信赞助收款码")
                Button("保存收款码到相册") { save() }
            } header: { Text("赞助支持") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let saveResult { Text(saveResult).foregroundStyle(.primary) }
                    Text("保存后打开微信“扫一扫”，从相册里选这张图。赞助完全自愿，不影响任何功能。")
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func external(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// 二维码固定白底，深色模式下也能扫。
    private func qrCode(_ name: String, label: String) -> some View {
        Image(name).resizable().scaledToFit().frame(width: 200, height: 200)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityLabel(label)
    }

    private static var appIcon: UIImage? {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        return (primary?["CFBundleIconFiles"] as? [String])?.last.flatMap { UIImage(named: $0) }
    }

    private func save() {
        guard let image = UIImage(named: "QRWeChat") else { return }
        // 相册在自己的队列上执行这两个闭包：必须标 `@Sendable`，否则继承主线程隔离，一调用就崩。
        PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        } completionHandler: { @Sendable ok, _ in
            Task { @MainActor in
                let denied = PHPhotoLibrary.authorizationStatus(for: .addOnly) == .denied
                saveResult = ok ? "已保存到相册。" : (denied ? "没有相册权限，请到系统「设置」里允许。" : "保存失败。")
                UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
                if let saveResult { UIAccessibility.post(notification: .announcement, argument: saveResult) }
            }
        }
    }
}
