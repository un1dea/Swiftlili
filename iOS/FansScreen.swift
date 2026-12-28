import SwiftUI
import UIKit
import SwiftliliKit

/// 「我的粉丝」：版式与「我的关注」一致的半屏列表；列表是 `UICollectionView`（见 AGENTS.md 的列表规范）。
struct FansScreen: View {
    @StateObject private var model: FansModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openUser) private var openUser

    /// 第一次请求发出之前也算加载中，不能先显示「还没有粉丝」。
    @State private var started = false
    private var isPending: Bool { !started || model.isLoading }

    init(mid: Int64) { _model = StateObject(wrappedValue: FansModel(mid: mid)) }

    var body: some View {
        NavigationStack {
            FansCollection(fans: model.fans, skeletons: model.fans.isEmpty ? (isPending ? 14 : 0) : (model.isLoading ? 2 : 0), following: model.following, busy: model.busy,
                           open: { mid in
                               dismiss()
                               DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openUser(mid) }
                           },
                           setFollow: { mid, on in Task { await model.setFollow(mid, on) } },
                           onNearEnd: { Task { await model.loadMore() } })
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if model.fans.isEmpty, !isPending {
                        if let error = model.error {
                            VStack(spacing: 10) {
                                Text(error).font(.callout).foregroundStyle(.secondary)
                                Button("重试") { Task { await model.loadMore() } }
                            }
                        } else {
                            Text("还没有粉丝").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle(model.total > 0 ? "我的粉丝 \(model.total)" : "我的粉丝")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .task {
                    if model.fans.isEmpty { started = true; await model.loadMore() }
                }
                .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                    Button("好") {}
                }
        }
    }
}

private struct FansCollection: UIViewRepresentable {
    let fans: [FanUser]
    /// 末尾的骨架行数（首次加载、翻页）。
    let skeletons: Int
    let following: Set<Int64>
    let busy: Set<Int64>
    let open: (Int64) -> Void
    let setFollow: (Int64, Bool) -> Void
    let onNearEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout.list(using: .init(appearance: .plain))
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.delegate = context.coordinator
        context.coordinator.configure(view)
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(self)
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        private var parent: FansCollection
        private var dataSource: UICollectionViewDiffableDataSource<Int, Int64>!
        private var byID: [Int64: FanUser] = [:]

        init(_ parent: FansCollection) { self.parent = parent }

        func configure(_ view: UICollectionView) {
            let cell = UICollectionView.CellRegistration<FanCell, Int64> { [weak self] cell, _, id in
                guard let self, let fan = self.byID[id] else { return }
                cell.apply(fan, following: self.parent.following.contains(id), busy: self.parent.busy.contains(id),
                           setFollow: { [weak self] on in self?.parent.setFollow(id, on) })
            }
            let skeleton = UICollectionView.CellRegistration<UICollectionViewListCell, Int64> { cell, _, _ in
                cell.contentConfiguration = UIHostingConfiguration { MemberRowSkeleton() }
                    .margins(.horizontal, 16).margins(.vertical, 10)
            }
            // 负数编号是骨架行。
            dataSource = UICollectionViewDiffableDataSource(collectionView: view) { view, path, id in
                id < 0 ? view.dequeueConfiguredReusableCell(using: skeleton, for: path, item: id)
                       : view.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
            }
        }

        func update(_ new: FansCollection) {
            let changed = new.following.symmetricDifference(parent.following).union(new.busy.symmetricDifference(parent.busy))
            parent = new
            byID = Dictionary(new.fans.map { ($0.mid, $0) }, uniquingKeysWith: { a, _ in a })
            var seen = Set<Int64>()
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
            snapshot.appendSections([0])
            snapshot.appendItems(new.fans.map(\.mid).filter { seen.insert($0).inserted })
            snapshot.appendItems((0..<new.skeletons).map { -1 - Int64($0) })
            let shown = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems(changed.filter { shown.contains($0) && seen.contains($0) })
            dataSource.apply(snapshot, animatingDifferences: false)
        }

        func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            view.deselectItem(at: indexPath, animated: true)
            if let id = dataSource.itemIdentifier(for: indexPath), id > 0 { parent.open(id) }
        }

        func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            guard !parent.fans.isEmpty, indexPath.item >= dataSource.snapshot().numberOfItems - 8 else { return }
            let load = parent.onNearEnd
            DispatchQueue.main.async { load() }
        }
    }
}

private final class FanCell: UICollectionViewListCell {
    private let avatar = UIImageView()
    private let name = UILabel()
    private let sign = UILabel()
    private let button = UIButton(type: .system)
    private var imageURL: URL?
    private var loadTask: Task<Void, Never>?
    private var toggle: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 24
        avatar.backgroundColor = .secondarySystemFill
        name.font = .preferredFont(forTextStyle: .body)
        sign.font = .preferredFont(forTextStyle: .caption1)
        sign.textColor = .secondaryLabel
        for label in [name, sign] { label.adjustsFontForContentSizeCategory = true }
        button.addAction(UIAction { [weak self] _ in self?.toggle?() }, for: .touchUpInside)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        let texts = UIStackView(arrangedSubviews: [name, sign])
        texts.axis = .vertical
        texts.spacing = 3
        let row = UIStackView(arrangedSubviews: [avatar, texts, button])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 48), avatar.heightAnchor.constraint(equalToConstant: 48),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10), bottom,
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ fan: FanUser, following: Bool, busy: Bool, setFollow: @escaping (Bool) -> Void) {
        name.text = fan.uname
        sign.text = fan.sign
        sign.isHidden = fan.sign.isEmpty

        var config = following ? UIButton.Configuration.gray() : .tinted()
        config.title = following ? "已互粉" : "回关"
        config.cornerStyle = .capsule
        config.buttonSize = .small
        button.configuration = config
        button.isEnabled = !busy
        // 取消关注放在下拉菜单里，避免误触。
        button.menu = following ? UIMenu(children: [UIAction(title: "取消关注", attributes: .destructive) { _ in setFollow(false) }]) : nil
        button.showsMenuAsPrimaryAction = following
        toggle = following ? nil : { setFollow(true) }

        let url = URL(string: fan.face.replacingOccurrences(of: "http://", with: "https://") + "@96w_96h_1c.webp")
        guard url != imageURL else { return }
        imageURL = url
        loadTask?.cancel()
        avatar.image = url.flatMap { ImageCache.shared.cachedImage(for: $0) }
        guard avatar.image == nil, let url else { return }
        loadTask = Task { [weak self] in
            let image = await ImageCache.shared.load(url)
            guard !Task.isCancelled, let self, self.imageURL == url else { return }
            self.avatar.image = image
        }
    }
}
