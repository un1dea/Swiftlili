import SwiftUI
import AppKit
import SwiftliliKit

/// 账号的弹幕屏蔽列表：添加、删除都是改账号本身，网页和手机客户端同步生效。
struct DanmakuBlockSheet: View {
    @ObservedObject private var list = DanmakuBlockList.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isPattern = false
    @State private var isAdding = false
    @State private var deleting: DanmakuBlockRule?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("账号屏蔽列表").font(.headline)
            HStack(spacing: 8) {
                TextField(isPattern ? "正则表达式" : "屏蔽词", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Toggle("正则", isOn: $isPattern)
                Button("添加", action: add).buttonStyle(.pill)
                    .disabled(isAdding || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let message = errorMessage ?? list.errorMessage {
                Text(message).font(.system(size: 12)).foregroundStyle(.red)
            }
            ZStack {
                RowList<BlockRuleCell>(items: list.rules.map { rule in
                    BlockRuleItem(rule: rule, onDelete: { deleting = rule })
                })
                if list.rules.isEmpty {
                    Text(list.isLoading ? "正在读取…" : "还没有屏蔽规则").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 320)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Button("刷新") { Task { await list.refresh() } }.buttonStyle(.pill).disabled(list.isLoading)
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.pillProminent).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task { await list.refresh() }
        .alert("从账号里删除这条规则？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { rule in
            Button("删除", role: .destructive) { remove(rule) }
            Button("取消", role: .cancel) {}
        } message: { rule in
            Text(rule.kind == .user ? "屏蔽的用户 \(rule.filter)" : rule.filter)
        }
    }

    private func add() {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !isAdding else { return }
        isAdding = true
        errorMessage = nil
        Task {
            do {
                try await list.add(value, kind: isPattern ? .pattern : .keyword)
                text = ""
            } catch { errorMessage = error.localizedDescription }
            isAdding = false
        }
    }

    private func remove(_ rule: DanmakuBlockRule) {
        errorMessage = nil
        Task {
            do { try await list.remove(rule) } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct BlockRuleItem: Identifiable, Equatable {
    let rule: DanmakuBlockRule
    let onDelete: () -> Void
    var id: DanmakuBlockRule.ID { rule.id }
    static func == (a: BlockRuleItem, b: BlockRuleItem) -> Bool { a.rule == b.rule }
}

final class BlockRuleCell: RowCellView, RowListCell {
    private let kind = NSTextField(labelWithString: "")
    private let filter = NSTextField(labelWithString: "")
    private let delete = NSButton()
    private var onDelete: () -> Void = {}

    required init(frame: NSRect) {
        super.init(frame: frame)
        kind.font = .systemFont(ofSize: 11)
        kind.textColor = .secondaryLabelColor
        filter.font = .systemFont(ofSize: 13)
        filter.lineBreakMode = .byTruncatingTail
        delete.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "删除")
        delete.isBordered = false
        delete.contentTintColor = .secondaryLabelColor
        delete.toolTip = "删除"
        delete.target = self
        delete.action = #selector(tapDelete)
        for view in [kind, filter, delete] as [NSView] { addSubview(view) }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func height(of item: BlockRuleItem, width: CGFloat) -> CGFloat { 32 }

    func configure(_ item: BlockRuleItem) {
        onDelete = item.onDelete
        switch item.rule.kind {
        case .keyword: kind.stringValue = "关键词"
        case .pattern: kind.stringValue = "正则"
        case .user: kind.stringValue = "用户"
        }
        filter.stringValue = item.rule.filter
        filter.toolTip = item.rule.filter
    }

    override func layout() {
        super.layout()
        kind.frame = NSRect(x: 12, y: 9, width: 44, height: 15)
        filter.frame = NSRect(x: 60, y: 7, width: max(bounds.width - 104, 40), height: 18)
        delete.frame = NSRect(x: bounds.width - 36, y: 4, width: 24, height: 24)
    }

    @objc private func tapDelete() { onDelete() }
}
