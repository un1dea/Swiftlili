import SwiftUI
import UIKit
import SwiftliliKit

/// 从任意位置（UIKit 长按菜单、SwiftUI 页面）弹出收藏相关的表单。
@MainActor
enum FavoriteSheets {
    /// 「收藏到」。`completion(原来收藏过, 现在收藏着)` 只在提交成功后调。
    static func pick(bvid: String, aid: Int64? = nil, completion: @escaping (Bool, Bool) -> Void = { _, _ in }) {
        guard let user = SessionModel.current?.user else { Toast.show("请先登录后再收藏"); return }
        let model = FavoritePickerModel(bvid: bvid, aid: aid, mid: user.id)
        present { close in FavoritePickerView(model: model, close: close, completion: completion) }
    }

    /// 新建（`folder` 为 nil）或编辑收藏夹。
    static func edit(_ folder: FavoriteFolder?, created: @escaping (FavoriteFolder) -> Void = { _ in }) {
        present { close in
            NavigationStack {
                FavoriteFolderForm(folder: folder, onDone: close, created: created)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消", action: close) } }
            }
        }
    }

    static func confirmDelete(_ folder: FavoriteFolder) {
        let message = folder.mediaCount > 0 ? "其中的 \(folder.mediaCount) 个收藏会一并取消，无法恢复。" : "删除后无法恢复。"
        let alert = UIAlertController(title: "删除收藏夹「\(folder.title)」？", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
            Task { @MainActor in
                do { try await FavoriteService.deleteFolder(folder.id) }
                catch { Toast.show(error.localizedDescription) }
            }
        })
        topController()?.present(alert, animated: true)
    }

    private static func present<Content: View>(@ViewBuilder _ content: (@escaping () -> Void) -> Content) {
        guard let parent = topController() else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        let close: () -> Void = { [weak host] in host?.dismiss(animated: true) }
        host.rootView = AnyView(content(close).tint(Color("AccentColor")))
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        parent.present(host, animated: true)
    }

    private static func topController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

private struct FavoritePickerView: View {
    @StateObject var model: FavoritePickerModel
    let close: () -> Void
    let completion: (Bool, Bool) -> Void
    @State private var isCreating = false

    var body: some View {
        NavigationStack {
            // 收藏夹最多一百个、一次取全，不分页，用系统列表。
            List {
                if let error = model.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Section {
                        Button { isCreating = true } label: { Label("新建收藏夹", systemImage: "folder.badge.plus") }
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                    Section {
                        ForEach(model.folders) { row($0) }
                    }
                    .listRowBackground(Color(.secondarySystemGroupedBackground))
                }
            }
            .fixedGroupedBackground()
            .navigationTitle("收藏到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        Task {
                            let was = model.wasFavorited
                            guard await model.commit() else { return }
                            completion(was, model.isFavorited)
                            close()
                            if was != model.isFavorited || model.isFavorited {
                                Toast.show(model.isFavorited ? "已收藏" : "已取消收藏")
                            }
                        }
                    }
                    .disabled(!model.hasChanges || model.isSaving)
                }
            }
            .navigationDestination(isPresented: $isCreating) {
                FavoriteFolderForm(folder: nil, onDone: { isCreating = false }, create: model)
            }
        }
        .task { await model.load() }
    }

    private func row(_ folder: FavoriteFolder) -> some View {
        let selected = model.selected.contains(folder.id)
        return Button { model.toggle(folder.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color("AccentColor") : Color.secondary)
                Text(folder.title).foregroundStyle(Color.primary).lineLimit(1)
                if folder.isPrivate {
                    Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Color.secondary).accessibilityLabel("私密")
                }
                Spacer(minLength: 8)
                Text("\(folder.mediaCount)").font(.subheadline.monospacedDigit()).foregroundStyle(Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .disabled(model.isSaving)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 名称 + 私密。`create` 给了「收藏到」的数据时，新建完顺手勾上。
private struct FavoriteFolderForm: View {
    let folder: FavoriteFolder?
    let onDone: () -> Void
    var created: (FavoriteFolder) -> Void = { _ in }
    var create: FavoritePickerModel?
    @State private var name = ""
    @State private var isPrivate = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("收藏夹名称（最多 \(FavoriteService.titleLimit) 字）", text: $name)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Toggle("设为私密", isOn: $isPrivate)
            } footer: {
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                else { Text("私密收藏夹只有自己能看。") }
            }
            .listRowBackground(Color(.secondarySystemGroupedBackground))
        }
        .fixedGroupedBackground()
        .navigationTitle(folder == nil ? "新建收藏夹" : "编辑收藏夹")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(folder == nil ? "创建" : "保存", action: save).disabled(trimmed.isEmpty || isSaving)
            }
        }
        .onAppear {
            name = folder?.title ?? ""
            isPrivate = folder?.isPrivate ?? false
            focused = true
        }
        .onChange(of: name) { value in
            if value.count > FavoriteService.titleLimit { name = String(value.prefix(FavoriteService.titleLimit)) }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                if let create {
                    guard await create.create(title: trimmed, isPrivate: isPrivate) else {
                        errorMessage = create.errorMessage
                        isSaving = false
                        return
                    }
                } else if let folder {
                    try await FavoriteService.editFolder(folder.id, title: trimmed, isPrivate: isPrivate)
                } else {
                    created(try await FavoriteService.createFolder(title: trimmed, isPrivate: isPrivate))
                }
                onDone()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

extension View {
    /// 可拖动高度的弹层里，系统的分组列表会按高度换两套配色（iOS 26 起半高时白底灰行），拖的时候来回跳：底色固定下来。
    func fixedGroupedBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    /// 同样是固定底色，给能在半高和全高间拖动的非分组页面。
    func fixedSheetBackground() -> some View {
        background(Color(.systemBackground).ignoresSafeArea())
    }
}
