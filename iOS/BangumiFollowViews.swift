import SwiftUI
import UIKit
import SwiftliliKit

/// 详情页 / 播放页的「追番」按钮：没追时点一下追上，追了以后点开改状态或取消。
struct BangumiFollowButton<Face: View>: View {
    let seasonID: Int64
    let seasonType: Int
    var onMessage: (String) -> Void = { Toast.show($0) }
    /// 按钮长什么样：`(文字, 追了没有)`。
    @ViewBuilder let face: (String, Bool) -> Face

    @EnvironmentObject private var session: SessionModel
    @StateObject private var state = BangumiFollowState()

    private var name: String { BangumiFollowKind(seasonType: seasonType).title }

    var body: some View {
        Group {
            if let current = state.status {
                Menu {
                    Picker("状态", selection: Binding(get: { current }, set: { perform(.status($0)) })) {
                        ForEach(BangumiFollowStatus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button("取消\(name)", role: .destructive) { perform(.unfollow) }
                } label: { face("已\(name)", true) }
            } else {
                Button {
                    guard session.user != nil else { onMessage("请先登录后再\(name)"); return }
                    perform(.follow)
                } label: { face(name, false) }
                .buttonStyle(.plain)
            }
        }
        .disabled(state.isBusy)
        .accessibilityLabel(state.status.map { "已\(name)，\($0.title)" } ?? name)
        .task(id: "\(seasonID)-\(session.user?.id ?? 0)") {
            await state.load(seasonID: session.user == nil ? nil : seasonID)
        }
    }

    private func perform(_ action: BangumiFollowActionEndpoint.Action) {
        Task {
            do {
                let message = try await state.perform(action)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if !message.isEmpty { onMessage(message) }
            } catch {
                onMessage(error.localizedDescription)
            }
        }
    }
}

/// 「我的」各标签列表头的高度。
enum ProfileListHeader {
    static let height: CGFloat = 29
}

/// 「我的」里的追番标签：追番 / 追剧 + 状态筛选。
struct BangumiFollowList: View {
    @ObservedObject private var model = BangumiFollowListModel.shared
    let topInset: CGFloat
    let frostedBottom: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiCollection(
            // 手机上三列很窄，副标题只放观看进度（状态看右上的筛选）。
            cards: model.items.map(\.card),
            topInset: topInset,
            frostedBottom: frostedBottom,
            footer: footer,
            skeletonCount: model.isLoading ? (model.items.isEmpty ? 12 : 3) : 0,
            onNearEnd: { Task { await model.loadMore() } },
            onSelect: { openBangumi($0.seasonID) },
            onRefresh: { await model.reload() },
            menu: menu,
            header: AnyView(filters),
            headerHeight: ProfileListHeader.height)
        .ignoresSafeArea()
    }

    private var footer: AnyView? {
        guard model.items.isEmpty, !model.isLoading else { return nil }
        let text = model.errorMessage
            ?? model.filter.map { "没有标记为「\($0.title)」的内容" }
            ?? "还没有\(model.kind.title)"
        return AnyView(VStack(spacing: 12) {
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.errorMessage != nil {
                Button("重试") { Task { await model.reload() } }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80).padding(.horizontal, 24))
    }

    private var filters: some View {
        HStack(spacing: 18) {
            // 上面已经有一条切换器了，这里用文字按钮（和评论排序一样），不叠第二个胶囊。
            ForEach(BangumiFollowKind.allCases, id: \.self) { kind in
                let selected = model.kind == kind
                Button { model.kind = kind } label: {
                    Text(kind.title)
                        .font(.subheadline.weight(selected ? .bold : .medium))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(minWidth: 32, minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 8)
            Menu {
                Picker(selection: $model.filter) {
                    Text("全部状态").tag(BangumiFollowStatus?.none)
                    ForEach(BangumiFollowStatus.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                } label: { EmptyView() }
            } label: {
                HStack(spacing: 4) {
                    Text(model.filter?.title ?? "全部状态").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("状态筛选")
        }
        .padding(.horizontal, 14)
        .frame(height: ProfileListHeader.height, alignment: .top)
    }

    private func menu(_ card: BangumiCard) -> UIMenu? {
        guard let item = model.items.first(where: { $0.id == card.seasonID }) else { return nil }
        let states = BangumiFollowStatus.allCases.map { status in
            UIAction(title: "标记为\(status.title)", state: item.status == status ? .on : .off) { _ in
                perform(.status(status), item.id)
            }
        }
        let cancel = UIAction(title: "取消\(model.kind.title)", image: UIImage(systemName: "heart.slash"), attributes: .destructive) { _ in
            perform(.unfollow, item.id)
        }
        let copy = UIAction(title: "复制链接", image: UIImage(systemName: "link")) { _ in
            UIPasteboard.general.string = "https://www.bilibili.com/bangumi/play/ss\(item.id)"
            Toast.show("链接已复制")
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: states),
                                 UIMenu(options: .displayInline, children: [cancel, copy])])
    }

    private func perform(_ action: BangumiFollowActionEndpoint.Action, _ seasonID: Int64) {
        Task {
            do {
                let message = try await model.perform(action, seasonID: seasonID)
                if !message.isEmpty { Toast.show(message) }
            } catch {
                Toast.show(error.localizedDescription)
            }
        }
    }
}
