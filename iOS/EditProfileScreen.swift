import SwiftUI
import PhotosUI
import SwiftliliKit

/// 编辑个人资料：头像、昵称、签名、性别、生日。只提交改过的项；昵称改名受 B 站限制（可能要硬币）。
struct EditProfileScreen: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ProfileEditModel()
    @State private var photo: PhotosPickerItem?
    @State private var avatarPreview: UIImage?
    @State private var hasBirthday = false
    @State private var birthdayDraft = Calendar.current.date(byAdding: .year, value: -18, to: Date()) ?? Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        PhotosPicker(selection: $photo, matching: .images) {
                            VStack(spacing: 8) {
                                avatar.frame(width: 84, height: 84).clipShape(Circle())
                                Text("更换头像").font(.footnote).foregroundStyle(Color("AccentColor"))
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    if model.isLoading { SkeletonLine(.body, width: 120).skeleton() }
                    else { TextField("昵称", text: $model.name).textInputAutocapitalization(.never).autocorrectionDisabled() }
                } header: { Text("昵称") } footer: {
                    Text(model.nicknameIsFree ? "本次改名免费。" : "改名可能需要消耗硬币，且有次数限制，以 B 站提示为准。")
                }
                Section("个性签名") {
                    if model.isLoading {
                        VStack(alignment: .leading, spacing: 0) { SkeletonLine(.body); SkeletonLine(.body, width: 160) }.skeleton()
                    } else {
                        TextField("介绍一下自己", text: $model.sign, axis: .vertical).lineLimit(2...5)
                    }
                }
                Section {
                    if model.isLoading {
                        HStack { Text("性别"); Spacer(); SkeletonLine(.body, width: 44).skeleton() }
                    } else {
                        Picker("性别", selection: $model.sex) {
                            ForEach(ProfileSex.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    Toggle("设置生日", isOn: $hasBirthday)
                    if hasBirthday {
                        DatePicker("生日", selection: $birthdayDraft, in: ...Date(), displayedComponents: .date)
                    }
                }
            }
            .disabled(model.isLoading || model.isSaving)
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving { ProgressView() }
                    else { Button("保存") { Task { await save() } }.disabled(!model.hasChanges || model.isLoading) }
                }
            }
            .alert("无法保存", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("好") {}
            } message: { Text(model.errorMessage ?? "") }
        }
        .task {
            await model.load()
            if let b = model.birthday { hasBirthday = true; birthdayDraft = b }
        }
        .onChange(of: hasBirthday) { on in model.birthday = on ? birthdayDraft : nil }
        .onChange(of: birthdayDraft) { d in if hasBirthday { model.birthday = d } }
        .onChange(of: photo) { item in Task { await loadPhoto(item) } }
    }

    @ViewBuilder private var avatar: some View {
        if let avatarPreview { Image(uiImage: avatarPreview).resizable().scaledToFill() }
        else { CachedImage(url: session.user?.avatarURL) }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
        // 居中裁成正方形、最长边 512，再压成 JPEG：头像接口要的就是小方图。
        let side = min(image.size.width, image.size.height)
        let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
        let target = CGSize(width: min(side, 512), height: min(side, 512))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let square = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(x: -crop.minX * target.width / side, y: -crop.minY * target.height / side,
                                  width: image.size.width * target.width / side, height: image.size.height * target.height / side))
        }
        avatarPreview = square
        model.avatarJPEG = square.jpegData(compressionQuality: 0.85)
    }

    private func save() async {
        guard await model.save() else { return }
        if let user = try? await AuthService.shared.currentUser() { session.user = user }
        dismiss()
    }
}
