import AppKit
import SwiftUI
import SwiftliliKit

/// 表情包按业务名缓存，整个运行期间只取一次。
@MainActor
private enum EmoteStore {
    static var cache: [String: [EmotePackage]] = [:]
}

/// 表情面板：上面是当前表情包的格子，下面一排切换表情包。
struct EmotePicker: View {
    /// 按它缓存取到的表情包；nil = 由 `loader` 自己缓存。
    let business: String?
    let loader: () async throws -> [EmotePackage]
    /// 第二个参数：是不是图片表情（颜文字只是文字）。
    let choose: (EmotePackage.Emote, Bool) -> Void

    @State private var packages: [EmotePackage] = []
    @State private var selection = 0
    @State private var errorMessage: String?

    init(business: String, choose: @escaping (EmotePackage.Emote, Bool) -> Void) {
        self.business = business; self.choose = choose
        loader = { try await ComposeService.emotePackages(business: business) }
    }

    init(loader: @escaping () async throws -> [EmotePackage], choose: @escaping (EmotePackage.Emote, Bool) -> Void) {
        business = nil; self.loader = loader; self.choose = choose
    }

    var body: some View {
        VStack(spacing: 0) {
            if packages.indices.contains(selection) {
                EmoteGrid(package: packages[selection]) { choose($0, !packages[selection].isTextOnly) }
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(packages.enumerated()), id: \.element.id) { index, package in
                            Button { selection = index } label: {
                                CachedAsyncImage(url: secureImageURL(package.iconURL), contentMode: .fit, maximumPixelSize: 48)
                                    .frame(width: 22, height: 22)
                                    .padding(5)
                                    .background(index == selection ? Color.glassFill : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).pointerCursor()
                            .help(package.name).accessibilityLabel(package.name)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                }
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Text(errorMessage).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") { Task { await load() } }.buttonStyle(.pill)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 340, height: 300)
        .task { await load() }
    }

    private func load() async {
        if let business, let cached = EmoteStore.cache[business] { packages = cached; return }
        errorMessage = nil
        do {
            packages = try await loader()
            if let business { EmoteStore.cache[business] = packages }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private func secureImageURL(_ value: String) -> URL? {
    URL(string: value.replacingOccurrences(of: "http://", with: "https://"))
}

/// 一个表情包有两百多个，用复用格子的原生列表。
private struct EmoteGrid: NSViewRepresentable {
    let package: EmotePackage
    let choose: (EmotePackage.Emote) -> Void

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var package: EmotePackage
        var choose: (EmotePackage.Emote) -> Void
        init(_ parent: EmoteGrid) { package = parent.package; choose = parent.choose }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { package.emotes.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: EmoteItem.identifier, for: indexPath) as! EmoteItem
            item.show(package.emotes[indexPath.item], textOnly: package.isTextOnly)
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            if let index = indexPaths.first?.item { choose(package.emotes[index]) }
            collectionView.deselectAll(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private var itemSize: NSSize {
        package.isTextOnly ? NSSize(width: 101, height: 32) : package.isWide ? NSSize(width: 101, height: 40) : package.isLarge ? NSSize(width: 60, height: 60) : NSSize(width: 38, height: 38)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = itemSize
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.sectionInset = NSEdgeInsets(top: 8, left: 9, bottom: 8, right: 9)
        let collection = NSCollectionView()
        collection.collectionViewLayout = layout
        collection.register(EmoteItem.self, forItemWithIdentifier: EmoteItem.identifier)
        collection.dataSource = context.coordinator
        collection.delegate = context.coordinator
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = collection
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.choose = choose
        guard let collection = scroll.documentView as? NSCollectionView else { return }
        let changed = context.coordinator.package.id != package.id
        context.coordinator.package = package
        (collection.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize = itemSize
        collection.reloadData()
        if changed { collection.scroll(.zero) }
    }
}

private final class EmoteItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("emote")
    private let picture = CALayer()
    private let label = NSTextField(labelWithString: "")
    private var loading: Task<Void, Never>?

    private final class HoverView: NSView {
        var onLayout: () -> Void = {}
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 8
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }
        override func mouseEntered(with event: NSEvent) {
            effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor.glassHover.cgColor }
        }
        override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
        override func layout() { super.layout(); onLayout() }
    }

    override func loadView() {
        let root = HoverView(frame: .zero)
        picture.contentsGravity = .resizeAspect
        root.layer?.addSublayer(picture)
        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        root.addSubview(label)
        root.onLayout = { [weak self, weak root] in
            guard let self, let root else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.picture.frame = root.bounds.insetBy(dx: 5, dy: 5)
            CATransaction.commit()
            self.label.frame = NSRect(x: 4, y: (root.bounds.height - 16) / 2, width: root.bounds.width - 8, height: 16)
        }
        view = root
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        picture.contents = nil
        view.layer?.backgroundColor = nil
    }

    func show(_ emote: EmotePackage.Emote, textOnly: Bool) {
        loading?.cancel()
        label.isHidden = !textOnly
        label.stringValue = textOnly ? emote.text : ""
        let name = emote.text.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        view.toolTip = emote.lock.map { "\(name)（\($0)）" } ?? name
        picture.opacity = emote.lock == nil ? 1 : 0.35
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(view.toolTip)
        picture.contents = nil
        guard !textOnly, let url = secureImageURL(emote.url) else { return }
        loading = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 120), !Task.isCancelled else { return }
            self?.picture.contents = image
        }
    }
}

/// @ 人：默认列出关注的人，输入名字搜索。↩ 选第一位。
struct MentionPicker: View {
    let choose: (MentionUser) -> Void

    @State private var keyword = ""
    @State private var users: [MentionUser] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            TextField("搜索用户昵称", text: $keyword)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit { if let first = users.first { choose(first) } }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.glassFill, in: ControlShape())
                .padding([.horizontal, .top], 10)
            // 最多几十行，不分页。
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(users) { user in MentionRow(user: user) { choose(user) } }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
            .overlay {
                if users.isEmpty {
                    if isLoading { ProgressView().controlSize(.small) }
                    else { Text(errorMessage ?? "没有找到用户").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
        }
        .frame(width: 260, height: 300)
        .onAppear { DispatchQueue.main.async { focused = true } }
        .task(id: keyword) {
            if !keyword.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            isLoading = true
            do {
                let found = try await ComposeService.mentions(keyword)
                guard !Task.isCancelled else { return }
                users = found; errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                users = []; errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

private struct MentionRow: View {
    let user: MentionUser
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                CachedAsyncImage.avatar(url: secureImageURL(user.face), pointSize: 28)
                    .frame(width: 28, height: 28).clipShape(Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(user.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text("\(Formatters.count(user.fans)) 粉丝").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(hovering ? Color.glassHover : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerCursor()
        .onHover { hovering = $0 }
    }
}
