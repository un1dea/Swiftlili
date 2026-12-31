import SwiftUI
import SwiftliliKit

/// 弹幕屏蔽词：B 站账号的屏蔽列表（开着同步时）加上只存在本机的词。从设置页推入。
#if DEBUG
struct BlockListRoute: Hashable {}
#endif

struct DanmakuBlockScreen: View {
    @EnvironmentObject private var settings: MobileSettings
    @ObservedObject private var list = DanmakuBlockList.shared
    @State private var text = ""
    @State private var isPattern = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var pendingDelete: DanmakuBlockRule?
    @FocusState private var focused: Bool

    private enum Row: Identifiable {
        case title(String)
        case account(DanmakuBlockRule)
        case local(String)
        case note(String)
        var id: String {
            switch self {
            case .title(let text): "title:" + text
            case .account(let rule): "rule:\(rule.id)"
            case .local(let word): "local:" + word
            case .note(let text): "note:" + text
            }
        }
    }

    /// 新增的词写到账号还是只留在本机。
    private var writesAccount: Bool { list.isSyncEnabled && list.isLoggedIn }

    private var localWords: [String] {
        settings.danmakuBlockedKeywordsText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        if writesAccount {
            rows.append(.title("账号屏蔽列表（\(list.rules.count)）"))
            if list.rules.isEmpty {
                rows.append(.note(list.isLoading ? "正在同步…" : list.errorMessage ?? "账号里还没有屏蔽词"))
            } else if let error = list.errorMessage {
                rows.append(.note("同步失败，显示的是上次的内容：\(error)"))
            }
            rows += list.rules.map { .account($0) }
        }
        var seen = Set<String>()
        let local = localWords.filter { seen.insert($0).inserted }
        if !local.isEmpty {
            rows.append(.title("只在本机（\(local.count)）"))
            rows += local.map { .local($0) }
        }
        return rows
    }

    var body: some View {
        RowCollection(
            items: rows,
            maxWidth: 700, estimatedHeight: 48,
            bottomInset: 30,
            header: AnyView(header),
            onRefresh: { await list.refresh() }
        ) { row in
            rowView(row)
        }
        .ignoresSafeArea(edges: .bottom)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("弹幕屏蔽词")
        .navigationBarTitleDisplayMode(.inline)
        .task { await list.refresh() }
        .alert("没有完成", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
        .confirmationDialog("从账号里删除这条屏蔽？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let rule = pendingDelete { perform { try await list.remove(rule) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("在哔哩哔哩其它客户端上也会一起取消。") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("同步账号屏蔽列表", isOn: $list.isSyncEnabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(list.isLoggedIn ? "使用哔哩哔哩账号里的屏蔽列表，在这里增删会同时改账号。" : "登录后可以使用账号里的屏蔽列表。")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 14)

            HStack(spacing: 8) {
                TextField(isPattern && writesAccount ? "正则表达式" : "要屏蔽的词", text: $text)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                if isWorking {
                    ProgressView()
                } else {
                    Button("添加", action: add).font(.body.weight(.semibold))
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 46)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.top, 6)
            if writesAccount {
                Toggle("按正则表达式匹配", isOn: $isPattern).font(.footnote).padding(.horizontal, 14)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    @ViewBuilder private func rowView(_ row: Row) -> some View {
        switch row {
        case .title(let title):
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30).padding(.top, 20).padding(.bottom, 8)
        case .note(let note):
            Text(note).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30).padding(.vertical, 6)
        case .account(let rule):
            entry(rule.kind == .user ? "用户 \(rule.filter)" : rule.filter,
                  tag: rule.kind == .pattern ? "正则" : rule.kind == .user ? "按发送者" : nil) { pendingDelete = rule }
        case .local(let word):
            entry(word, tag: nil) {
                settings.danmakuBlockedKeywordsText = localWords.filter { $0 != word }.joined(separator: "\n")
            }
        }
    }

    private func entry(_ title: String, tag: String?, delete: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(2)
            if let tag {
                Text(tag).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
            Spacer(minLength: 8)
            Button(action: delete) {
                Image(systemName: "minus.circle.fill").font(.system(size: 20)).foregroundStyle(.red)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除 \(title)")
        }
        .padding(.leading, 14).padding(.trailing, 4)
        .frame(minHeight: 46)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16).padding(.vertical, 3)
    }

    private func add() {
        let word = text.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return }
        if writesAccount {
            let kind: DanmakuBlockRule.Kind = isPattern ? .pattern : .keyword
            if isPattern, (try? NSRegularExpression(pattern: word)) == nil {
                message = "正则表达式写法有误"
                return
            }
            perform { try await list.add(word, kind: kind); text = "" }
        } else {
            if !localWords.contains(word) {
                settings.danmakuBlockedKeywordsText = (localWords + [word]).joined(separator: "\n")
            }
            text = ""
        }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            do { try await work() } catch { message = error.localizedDescription }
            isWorking = false
        }
    }
}
