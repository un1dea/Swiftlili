import AppKit
import SwiftUI
import SwiftliliKit

/// 把一个 SwiftUI 面板作为主窗口的表单弹出。卡片右键菜单（AppKit）和视频页共用。
@MainActor
enum SheetPresenter {
    static func present<Content: View>(@ViewBuilder _ content: (@escaping () -> Void) -> Content) {
        guard let parent = MainWindowController.shared?.window.contentViewController else { return }
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        let close: () -> Void = { [weak parent, weak host] in
            guard let parent, let host, host.presentingViewController != nil else { return }
            parent.dismiss(host)
        }
        host.rootView = AnyView(content(close))
        parent.presentAsSheet(host)
    }
}

@MainActor
enum FavoriteSheets {
    /// 「收藏到」。`completion(原来收藏过, 现在收藏着)` 只在提交成功后调。
    static func pick(bvid: String, aid: Int64? = nil, completion: @escaping (Bool, Bool) -> Void = { _, _ in }) {
        guard let user = AppState.shared.user else { AppState.shared.isShowingLogin = true; return }
        let model = FavoritePickerModel(bvid: bvid, aid: aid, mid: user.id)
        SheetPresenter.present { close in
            FavoritePickerSheet(model: model, close: close, completion: completion)
        }
    }

    /// 新建（`folder` 为 nil）或编辑收藏夹。
    static func edit(_ folder: FavoriteFolder?, created: @escaping (FavoriteFolder) -> Void = { _ in }) {
        SheetPresenter.present { close in FavoriteFolderEditor(folder: folder, close: close, created: created) }
    }

    static func confirmDelete(_ folder: FavoriteFolder, failed: @escaping (String) -> Void) {
        guard let window = MainWindowController.shared?.window else { return }
        let alert = NSAlert()
        alert.messageText = "删除收藏夹「\(folder.title)」？"
        alert.informativeText = folder.mediaCount > 0 ? "其中的 \(folder.mediaCount) 个收藏会一并取消，无法恢复。" : "删除后无法恢复。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        if #available(macOS 11.0, *) { alert.buttons[0].hasDestructiveAction = true }
        // 破坏性操作不做默认按钮。
        alert.buttons[0].keyEquivalent = ""
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                do { try await FavoriteService.deleteFolder(folder.id) }
                catch { failed(error.localizedDescription) }
            }
        }
    }
}

private struct FavoritePickerSheet: View {
    @StateObject var model: FavoritePickerModel
    let close: () -> Void
    let completion: (Bool, Bool) -> Void
    @State private var isCreating = false
    @State private var name = ""
    @State private var isPrivate = false

    var body: some View {
        VStack(spacing: 0) {
            Text("收藏到").font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    if model.isLoading {
                        ProgressView().controlSize(.small).padding(.top, 40)
                    } else {
                        ForEach(model.folders) { row($0) }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(height: 280)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if let error = model.errorMessage {
                    Text(error).font(.system(size: 12)).foregroundStyle(.red)
                }
                if isCreating {
                    HStack(spacing: 8) {
                        AppTextField(placeholder: "收藏夹名称", text: $name, onSubmit: create)
                        Toggle("私密", isOn: $isPrivate).toggleStyle(.checkbox).fixedSize()
                        Button("创建", action: create).buttonStyle(.pill).disabled(trimmed.isEmpty || model.isSaving)
                    }
                }
                HStack {
                    if !isCreating {
                        Button("新建收藏夹") { isCreating = true }.buttonStyle(.pill).disabled(model.isLoading)
                    }
                    Spacer()
                    Button("取消", action: close).buttonStyle(.pill).keyboardShortcut(.cancelAction)
                    Button("确定") {
                        Task {
                            let was = model.wasFavorited
                            guard await model.commit() else { return }
                            completion(was, model.isFavorited)
                            close()
                        }
                    }
                    .buttonStyle(.pillProminent)
                    // 正在起名时回车归「创建」，不能顺带提交整张表单。
                    .modifier(DefaultAction(enabled: !isCreating))
                    .disabled(!model.hasChanges || model.isSaving)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 380)
        .task { await model.load() }
        .onChange(of: name) { value in
            if value.count > FavoriteService.titleLimit { name = String(value.prefix(FavoriteService.titleLimit)) }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create() {
        guard !trimmed.isEmpty, !model.isSaving else { return }
        Task {
            if await model.create(title: trimmed, isPrivate: isPrivate) {
                name = ""
                isCreating = false
            }
        }
    }

    private func row(_ folder: FavoriteFolder) -> some View {
        Toggle(isOn: Binding(get: { model.selected.contains(folder.id) }, set: { _ in model.toggle(folder.id) })) {
            HStack(spacing: 6) {
                Text(folder.title).font(.system(size: 13)).lineLimit(1)
                if folder.isPrivate {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary).accessibilityLabel("私密")
                }
                Spacer(minLength: 8)
                Text("\(folder.mediaCount)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.leading, 4)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 20)
        .frame(height: 30)
        .disabled(model.isSaving)
    }
}

/// `keyboardShortcut(nil)` 要 macOS 12.3，这里按条件套。
private struct DefaultAction: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.keyboardShortcut(.defaultAction) } else { content }
    }
}

private struct FavoriteFolderEditor: View {
    let folder: FavoriteFolder?
    let close: () -> Void
    let created: (FavoriteFolder) -> Void
    @State private var name = ""
    @State private var isPrivate = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(folder == nil ? "新建收藏夹" : "编辑收藏夹").font(.system(size: 15, weight: .semibold))
            AppTextField(placeholder: "收藏夹名称（最多 \(FavoriteService.titleLimit) 字）", text: $name, onSubmit: save)
            Toggle("设为私密（只有自己能看）", isOn: $isPrivate).toggleStyle(.checkbox)
            if let errorMessage { Text(errorMessage).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", action: close).buttonStyle(.pill).keyboardShortcut(.cancelAction)
                Button(folder == nil ? "创建" : "保存", action: save)
                    .buttonStyle(.pillProminent).keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || isSaving)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            name = folder?.title ?? ""
            isPrivate = folder?.isPrivate ?? false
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
                if let folder {
                    try await FavoriteService.editFolder(folder.id, title: trimmed, isPrivate: isPrivate)
                } else {
                    created(try await FavoriteService.createFolder(title: trimmed, isPrivate: isPrivate))
                }
                close()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}
