import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SwiftliliKit

/// 编辑个人资料（Mac 表单）：头像、昵称、签名、性别、生日。只提交改过的项。
struct EditProfileView: View {
    let avatarURL: URL?
    /// 保存成功（带上是否改过）或取消。
    let onFinish: (_ saved: Bool) -> Void

    @StateObject private var model = ProfileEditModel()
    @State private var avatarPreview: NSImage?
    @State private var hasBirthday = false
    @State private var birthdayDraft = Calendar.current.date(byAdding: .year, value: -18, to: Date()) ?? Date()

    private let labelWidth: CGFloat = 64

    /// 左侧右对齐标签 + 右侧控件，所有行共用同一列宽，控件左缘对齐。
    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary).frame(width: labelWidth, alignment: .trailing)
            content().frame(maxWidth: .infinity, alignment: .leading)
                .opacity(model.isLoading ? 0 : 1)
                .overlay {
                    if model.isLoading { SkeletonBar(radius: 8).frame(maxHeight: .infinity).skeletonShimmer() }
                }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 头像：左侧大头像，右侧按钮与说明。
            HStack(spacing: 16) {
                Group {
                    if let avatarPreview { Image(nsImage: avatarPreview).resizable().scaledToFill() }
                    else { CachedAsyncImage.avatar(url: avatarURL, pointSize: 72) }
                }
                .frame(width: 72, height: 72).clipShape(Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Button("更换头像…", action: pickAvatar).buttonStyle(.pill)
                    Text("会居中裁成正方形").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 20)

            VStack(alignment: .leading, spacing: 14) {
                row("昵称") {
                    VStack(alignment: .leading, spacing: 4) {
                        AppTextField(placeholder: "昵称", text: $model.name)
                        Text(model.nicknameIsFree ? "本次改名免费。" : "改名可能需要消耗硬币，且有次数限制，以 B 站提示为准。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                row("个性签名") {
                    AppTextField(placeholder: "介绍一下自己", text: $model.sign)
                }
                row("性别") {
                    FullWidthSegmented(options: ProfileSex.allCases.map { ($0.title, $0) }, selection: $model.sex)
                        .frame(width: 200, height: 28)
                        // 控件内部没有可对齐的文字基线，按垂直居中的 13pt 文字给一个。
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                }
                row("生日") {
                    HStack(spacing: 10) {
                        Toggle("设置生日", isOn: $hasBirthday).toggleStyle(.checkbox)
                        // 日期框始终在布局里，只切换可见：否则它出现时整行变高、位置跳动。
                        DatePicker("", selection: $birthdayDraft, in: ...Date(), displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.field)
                            .opacity(hasBirthday ? 1 : 0)
                            .allowsHitTesting(hasBirthday)
                            .accessibilityHidden(!hasBirthday)
                    }
                    .frame(height: 28)
                }
            }
            .padding(.horizontal, 24)
            .disabled(model.isLoading || model.isSaving)

            Spacer(minLength: 20)
            Divider()
            HStack {
                if let message = model.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
                Spacer()
                if model.isSaving { ProgressView().controlSize(.small) }
                Button("取消") { onFinish(false) }.buttonStyle(.pill).keyboardShortcut(.cancelAction)
                Button("保存") { Task { await save() } }
                    .buttonStyle(.pillProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.hasChanges || model.isLoading || model.isSaving)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 460, height: 400)
        .task {
            await model.load()
            if let b = model.birthday { hasBirthday = true; birthdayDraft = b }
        }
        .onChange(of: hasBirthday) { on in model.birthday = on ? birthdayDraft : nil }
        .onChange(of: birthdayDraft) { d in if hasBirthday { model.birthday = d } }
    }

    private func pickAvatar() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url),
              let rep = image.representations.first else { return }
        // 居中裁成正方形、最长边 512，再压成 JPEG。
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        let side = min(w, h), out = min(side, 512)
        let square = NSImage(size: NSSize(width: out, height: out))
        square.lockFocus()
        image.draw(in: NSRect(x: -(w - side) / 2 * out / side, y: -(h - side) / 2 * out / side, width: w * out / side, height: h * out / side),
                   from: .zero, operation: .copy, fraction: 1)
        square.unlockFocus()
        guard let tiff = square.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
        avatarPreview = square
        model.avatarJPEG = jpeg
    }

    private func save() async {
        if await model.save() { onFinish(true) }
    }
}
