import PhotosUI
import SwiftUI
import SwiftliliKit
import UniformTypeIdentifiers

// 评论、发动态、转发共用的编辑区。macOS 端同名组件在 `Swiftlili/Components/Composer/`。

/// 从外面操作输入框：插入表情和 @、放光标，并记下焦点。
@MainActor
final class ComposerEditorController: ObservableObject {
    @Published var isFocused = false
    /// 正开着选图面板：输入栏保持展开。
    @Published var isPicking = false
    /// 表情面板正顶替着键盘。
    @Published private(set) var showsEmotes = false
    weak var textView: UITextView?
    /// 正在 @ 人时那个「@」的位置。
    private var mentionStart: Int?
    private var mentionSearch: MentionSearch?
    private var wantsFocus = false

    func focus() {
        if let textView, textView.window != nil { textView.becomeFirstResponder() } else { wantsFocus = true }
    }

    func resign() { textView?.resignFirstResponder() }

    /// 输入框上屏前要过焦点的，上屏后补给。
    func attach(_ view: UITextView) {
        textView = view
        guard wantsFocus else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            if view?.window != nil, view?.becomeFirstResponder() == true { self?.wantsFocus = false }
        }
    }

    // MARK: 表情和 @
    // 两者都不另弹面板（会盖住输入框）：表情顶替键盘，@ 的候选贴在键盘上沿，系统把输入框让到它们上面。

    func toggleEmotes(@ViewBuilder panel: () -> some View) {
        guard !showsEmotes else { showKeyboard(); return }
        guard let textView else { return }
        endMention()
        textView.inputView = ComposerInputPanel(height: { $0 ? 200 : 300 }, content: panel().tint(Color("AccentColor")))
        showsEmotes = true
        if textView.isFirstResponder { textView.reloadInputViews() } else { textView.becomeFirstResponder() }
    }

    func showKeyboard() {
        guard let textView else { return }
        if showsEmotes {
            textView.inputView = nil
            showsEmotes = false
            textView.reloadInputViews()
        }
        textView.becomeFirstResponder()
    }

    /// `typed`：「@」是刚敲进去的；点按钮的话在这里补一个。
    func beginMention(typed: Bool, choose: @escaping (MentionUser) -> Void) {
        guard let textView else { return }
        showKeyboard()
        if !typed {
            textView.unmarkText()
            insert("@")
        }
        let at = textView.selectedRange.location - 1
        let text = textView.textStorage.string as NSString
        guard at >= 0, at < text.length, text.substring(with: NSRange(location: at, length: 1)) == "@" else { return }
        mentionStart = at
        let search = MentionSearch()
        search.choose = { [weak self] user in
            choose(user)
            self?.completeMention(user.name)
        }
        mentionSearch = search
        textView.inputAccessoryView = ComposerInputPanel(height: { $0 ? 58 : 86 }, content: MentionStrip(search: search))
        textView.reloadInputViews()
        search.find("")
    }

    /// 正文或光标变了：「@」后面到光标的字就是搜索词；打了空格、删掉「@」、光标挪开就结束。
    func updateMention() {
        guard let start = mentionStart, let textView, textView.markedTextRange == nil else { return }
        let text = textView.textStorage.string as NSString
        let cursor = textView.selectedRange.location
        guard cursor > start, cursor <= text.length, textView.selectedRange.length == 0,
              text.substring(with: NSRange(location: start, length: 1)) == "@" else { endMention(); return }
        let query = text.substring(with: NSRange(location: start + 1, length: cursor - start - 1))
        let breaks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "@\u{FFFC}"))
        guard query.count <= 20, query.rangeOfCharacter(from: breaks) == nil else { endMention(); return }
        mentionSearch?.find(query)
    }

    private func completeMention(_ name: String) {
        guard let textView, let start = mentionStart else { return }
        textView.unmarkText()
        let range = NSRange(location: start, length: max(1, textView.selectedRange.location - start))
        endMention()
        insert(ComposerRichText.mention("@\(name) ", font: ComposerTextStyle.font,
                                        attributes: ComposerTextStyle.attributes(textView)), replacing: range)
    }

    private func endMention() {
        guard mentionStart != nil else { return }
        mentionStart = nil
        mentionSearch?.cancel()
        mentionSearch = nil
        textView?.inputAccessoryView = nil
        textView?.reloadInputViews()
    }

    /// 输入结束：下次进来还是普通键盘。
    func resetPanels() {
        endMention()
        textView?.inputView = nil
        showsEmotes = false
    }

    /// 插到光标处。
    func insert(_ string: String) {
        guard let textView else { return }
        insert(NSAttributedString(string: string, attributes: ComposerTextStyle.attributes(textView)))
    }

    func insertEmote(_ text: String, url: String) {
        guard let textView else { return }
        insert(ComposerRichText.emote(text, url: url, font: ComposerTextStyle.font,
                                      attributes: ComposerTextStyle.attributes(textView)))
    }

    private func insert(_ string: NSAttributedString, replacing: NSRange? = nil) {
        guard let textView else { return }
        textView.unmarkText()
        let range = replacing ?? textView.selectedRange
        textView.textStorage.replaceCharacters(in: range, with: string)
        textView.selectedRange = NSRange(location: range.location + string.length, length: 0)
        textView.typingAttributes = ComposerTextStyle.attributes(textView)
        textView.delegate?.textViewDidChange?(textView)
        ComposerRichText.loadImages(in: textView.textStorage)
    }
}

@MainActor
private enum ComposerTextStyle {
    static var font: UIFont { .preferredFont(forTextStyle: .subheadline) }
    static func attributes(_ view: UITextView) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: UIColor.label]
    }
}

/// 随内容长高的输入框，能知道光标在哪。
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    /// 只读它记下的 @ 和表情，用来还原内容。
    let model: ComposerModel
    let controller: ComposerEditorController
    let placeholder: String
    let lines: ClosedRange<Int>
    let isEditable: Bool
    let onAt: () -> Void
    let onImages: (([Data]) -> Void)?
    /// 有它时回车就是发送，不换行。
    var onSubmit: (() -> Void)?

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ComposerTextView
        init(_ parent: ComposerTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            (textView as? PlaceholderTextView)?.updatePlaceholder()
            parent.text = ComposerRichText.plain(textView.textStorage)
            textView.invalidateIntrinsicContentSize()
            parent.controller.updateMention()
        }

        func textViewDidChangeSelection(_ textView: UITextView) { parent.controller.updateMention() }
        func textViewDidBeginEditing(_ textView: UITextView) { setFocused(true) }
        func textViewDidEndEditing(_ textView: UITextView) {
            setFocused(false)
            // 可能正在 SwiftUI 更新途中。
            DispatchQueue.main.async { [weak textView, weak controller = parent.controller] in
                if textView?.isFirstResponder != true { controller?.resetPanels() }
            }
        }

        /// 表情面板开着时点正文：换回键盘。
        @objc func tappedText() {
            if parent.controller.showsEmotes { parent.controller.showKeyboard() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        private func setFocused(_ value: Bool) {
            // 可能正在 SwiftUI 更新途中，晚一拍再改状态。
            DispatchQueue.main.async { [weak controller = parent.controller] in
                guard let controller, controller.isFocused != value else { return }
                // 输入栏跟着展开 / 收起：内容和外层格子一起动。
                UnshiftedHostingCell.animatesResizeUntil = CACurrentMediaTime() + 0.3
                withAnimation(.easeOut(duration: 0.25)) { controller.isFocused = value }
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
            if string == "\n", let submit = parent.onSubmit {
                submit()
                return false
            }
            // 敲邮箱（字母数字后面的 @）不弹。
            if string == "@", textView.markedTextRange == nil {
                let before = range.location > 0
                    ? (textView.text as NSString).substring(with: NSRange(location: range.location - 1, length: 1)) : ""
                if before.range(of: "[A-Za-z0-9]", options: .regularExpression) == nil {
                    DispatchQueue.main.async { [weak self] in self?.parent.onAt() }
                }
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PlaceholderTextView {
        ComposerRichText.cachedImage = { ImageCache.shared.cachedImage(for: $0) }
        ComposerRichText.loadImage = { await ImageCache.shared.load($0) }
        let view = PlaceholderTextView()
        view.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tappedText))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        view.backgroundColor = .clear
        view.font = ComposerTextStyle.font
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: PlaceholderTextView, context: Context) {
        context.coordinator.parent = self
        view.onImages = onImages
        view.isEditable = isEditable
        view.returnKeyType = onSubmit == nil ? .default : .send
        view.placeholder.text = placeholder
        view.placeholder.font = view.font
        view.accessibilityLabel = placeholder
        view.model = model
        // 清空、还原草稿这类从外面改的内容才整段重排；正在打字（含输入法选字）时两边本来就一致。
        if ComposerRichText.plain(view.textStorage) != text {
            view.attributedText = ComposerRichText.attributed(
                text, mentions: model.mentions, emoteURLs: model.emoteURLs,
                font: ComposerTextStyle.font, attributes: ComposerTextStyle.attributes(view))
            view.typingAttributes = ComposerTextStyle.attributes(view)
            view.invalidateIntrinsicContentSize()
            ComposerRichText.loadImages(in: view.textStorage)
        }
        view.updatePlaceholder()
        controller.attach(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlaceholderTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let line = uiView.font?.lineHeight ?? 18
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(fitted, ceil(line * CGFloat(lines.lowerBound))), ceil(line * CGFloat(lines.upperBound)))
        return CGSize(width: width, height: height)
    }
}

final class PlaceholderTextView: UITextView {
    let placeholder = UILabel()
    var onImages: (([Data]) -> Void)?
    var model: ComposerModel?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholder.textColor = .placeholderText
        placeholder.numberOfLines = 1
        addSubview(placeholder)
    }
    required init?(coder: NSCoder) { fatalError() }

    func updatePlaceholder() { placeholder.isHidden = !text.isEmpty }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ceil(font?.lineHeight ?? 18))
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), onImages != nil, UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // 有文字时按文字粘贴。
        if let onImages, !UIPasteboard.general.hasStrings, let images = UIPasteboard.general.images, !images.isEmpty {
            onImages(images.compactMap { $0.pngData() })
            return
        }
        guard let string = UIPasteboard.general.string, let model else { super.paste(sender); return }
        // 剪切、拷贝出去的表情和 @ 贴回来仍是原样。
        let rich = ComposerRichText.attributed(string, mentions: model.mentions, emoteURLs: model.emoteURLs,
                                               font: ComposerTextStyle.font, attributes: ComposerTextStyle.attributes(self))
        let range = selectedRange
        textStorage.replaceCharacters(in: range, with: rich)
        selectedRange = NSRange(location: range.location + rich.length, length: 0)
        delegate?.textViewDidChange?(self)
        ComposerRichText.loadImages(in: textStorage)
    }

    /// 表情和 @ 是附件，拷出去时换回文字。
    override func copy(_ sender: Any?) {
        UIPasteboard.general.string = ComposerRichText.plain(textStorage, range: selectedRange)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        if let range = selectedTextRange { replace(range, withText: "") }
    }
}

/// 输入框、配图缩略图、表情 / 图片 / @ 三个按钮。提交按钮由使用方放进 `trailing`。
struct RichComposer<Trailing: View>: View {
    @ObservedObject var model: ComposerModel
    @ObservedObject var editor: ComposerEditorController
    let kind: ComposerKind
    let placeholder: String
    var lines: ClosedRange<Int> = 1...5
    /// false 时只有输入框。
    var isExpanded = true
    @ViewBuilder var trailing: () -> Trailing

    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComposerTextView(text: $model.text, model: model, controller: editor, placeholder: placeholder, lines: lines,
                             isEditable: !model.isSubmitting, onAt: { pickMention(typed: true) },
                             onImages: kind.allowsImages ? { add($0) } : nil)
            if isExpanded {
                if !model.images.isEmpty { attachments }
                tools
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 4) {
            toolButton(editor.showsEmotes ? "keyboard" : "face.smiling",
                       editor.showsEmotes ? "键盘" : "表情", action: pickEmote)
            if kind.allowsImages {
                toolButton("photo", "添加图片", action: pickImages)
                    .disabled(model.images.count >= ComposerModel.maxImages)
            }
            toolButton("at", "@ 人") { pickMention(typed: false) }
            Spacer(minLength: 8)
            if model.text.count > kind.characterLimit - 100 {
                Text("\(model.text.count)/\(kind.characterLimit)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(model.text.count > kind.characterLimit ? Color.red : Color.secondary)
                    .padding(.trailing, 6)
            }
            trailing()
        }
        .disabled(model.isSubmitting)
    }

    private func toolButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(.secondary)
                .frame(width: 40, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.images) { image in
                    Image(decorative: image.thumbnail, scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { model.removeImage(image.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(Color.white, Color.black.opacity(0.55))
                                    .frame(width: 30, height: 30, alignment: .topTrailing)
                                    .padding(2).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isSubmitting)
                            .accessibilityLabel("移除图片")
                        }
                }
            }
        }
        .frame(height: 68)
    }

    // MARK: 面板

    private func pickEmote() {
        let business = kind.emoteBusiness, model = model, editor = editor
        editor.toggleEmotes {
            EmotePanel(business: business) { emote, isImage in
                if isImage {
                    model.noteEmote(emote.text, url: emote.url)
                    editor.insertEmote(emote.text, url: emote.url)
                } else {
                    editor.insert(emote.text)
                }
            }
        }
    }

    private func pickMention(typed: Bool) {
        let model = model
        editor.beginMention(typed: typed) { model.noteMention($0) }
    }

    private func pickImages() {
        ComposerPresenter.photos(editor: editor, limit: ComposerModel.maxImages - model.images.count) { add($0) }
    }

    private func add(_ sources: [Data]) {
        Task { problem = await model.addImages(sources) }
    }
}

/// 从最上层控制器弹出选图面板（输入栏可能在列表格子里，SwiftUI 的弹层在那里不可靠），关掉后光标回到输入框。
@MainActor
enum ComposerPresenter {
    private static var topController: UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private static func finish(_ editor: ComposerEditorController) {
        editor.focus()
        editor.isPicking = false
    }

    private final class PhotoPicker: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
        var onFinish: ([PHPickerResult]) -> Void = { _ in }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            onFinish(results)
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onFinish([]) }
    }

    private static var photoDelegate: PhotoPicker?

    static func photos(editor: ComposerEditorController, limit: Int, completion: @escaping ([Data]) -> Void) {
        guard limit > 0, let parent = topController else { return }
        editor.isPicking = true
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = limit
        configuration.selection = .ordered
        let picker = PHPickerViewController(configuration: configuration)
        let delegate = PhotoPicker()
        delegate.onFinish = { results in
            photoDelegate = nil
            Task { @MainActor in
                var images: [Data] = []
                for result in results {
                    let data = await withCheckedContinuation { continuation in
                        _ = result.itemProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                            continuation.resume(returning: data)
                        }
                    }
                    if let data { images.append(data) }
                }
                if !images.isEmpty { completion(images) }
                finish(editor)
            }
        }
        photoDelegate = delegate
        picker.delegate = delegate
        picker.presentationController?.delegate = delegate
        parent.present(picker, animated: true)
    }
}

extension View {
    /// 带导航栏的输入弹层左右的留白。合上的 Duo 右侧本来就让开了状态栏，导航栏按钮贴着那条安全区边缘，
    /// 内容再加边距就和右上角的按钮对不齐。
    @MainActor func sheetContentMargins() -> some View {
        padding(.leading, 16).padding(.trailing, SafeInsets.hasSideStatusBar ? 0 : 16)
    }
}

// MARK: - 表情

@MainActor
private enum EmoteStore {
    static var cache: [String: [EmotePackage]] = [:]
}

private func secureImageURL(_ value: String) -> URL? {
    URL(string: value.replacingOccurrences(of: "http://", with: "https://"))
}

/// 顶替键盘的表情面板：上面是表情，下面是表情包。
struct EmotePanel: View {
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
                EmoteGrid(package: packages[selection]) { emote in
                    choose(emote, !packages[selection].isTextOnly)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(packages.enumerated()), id: \.element.id) { index, package in
                            Button { selection = index } label: {
                                CachedImage(url: secureImageURL(package.iconURL), placeholder: .clear)
                                    .frame(width: 28, height: 28)
                                    .padding(8)
                                    .background(index == selection ? Color.secondary.opacity(0.18) : .clear,
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(package.name)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 4)
                }
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Text(errorMessage).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") { Task { await load() } }.buttonStyle(.bordered)
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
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

private struct EmoteGrid: UIViewRepresentable {
    let package: EmotePackage
    let choose: (EmotePackage.Emote) -> Void

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var package: EmotePackage
        var choose: (EmotePackage.Emote) -> Void
        init(_ parent: EmoteGrid) { package = parent.package; choose = parent.choose }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { package.emotes.count }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "emote", for: indexPath) as! EmoteCell
            cell.show(package.emotes[indexPath.item], textOnly: package.isTextOnly)
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                            sizeForItemAt indexPath: IndexPath) -> CGSize {
            // 按列数均分宽度。
            let target: CGFloat = package.isTextOnly || package.isWide ? 110 : package.isLarge ? 72 : 46
            let width = collectionView.bounds.width - 16
            let columns = max(1, floor(width / target))
            let side = floor(width / columns)
            return CGSize(width: side, height: package.isTextOnly ? 40 : package.isWide ? 46 : side)
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            choose(package.emotes[indexPath.item])
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.register(EmoteCell.self, forCellWithReuseIdentifier: "emote")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.choose = choose
        let changed = context.coordinator.package.id != package.id
        context.coordinator.package = package
        view.reloadData()
        if changed { view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false) }
    }
}

private final class EmoteCell: UICollectionViewCell {
    private let picture = UIImageView()
    private let label = UILabel()
    private var loading: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.contentMode = .scaleAspectFit
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        contentView.addSubview(picture)
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.4 : 1 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = contentView.bounds.insetBy(dx: 6, dy: 6)
        label.frame = contentView.bounds.insetBy(dx: 3, dy: 0)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        picture.image = nil
    }

    func show(_ emote: EmotePackage.Emote, textOnly: Bool) {
        loading?.cancel()
        label.isHidden = !textOnly
        label.text = textOnly ? emote.text : nil
        let name = emote.text.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        accessibilityLabel = emote.lock.map { "\(name)，\($0)" } ?? name
        picture.alpha = emote.lock == nil ? 1 : 0.35
        picture.image = nil
        guard !textOnly, let url = secureImageURL(emote.url) else { return }
        if let cached = ImageCache.shared.cachedImage(for: url) { picture.image = cached; return }
        loading = Task { [weak self] in
            guard let image = await ImageCache.shared.load(url), !Task.isCancelled else { return }
            self?.picture.image = image
        }
    }
}

// MARK: - @ 人

@MainActor
private final class MentionSearch: ObservableObject {
    @Published private(set) var users: [MentionUser] = []
    @Published private(set) var isLoading = true
    @Published private(set) var errorMessage: String?
    var choose: (MentionUser) -> Void = { _ in }
    private var keyword: String?
    private var request: Task<Void, Never>?

    func find(_ keyword: String) {
        guard keyword != self.keyword else { return }
        self.keyword = keyword
        request?.cancel()
        isLoading = true
        request = Task { [weak self] in
            if !keyword.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            do {
                let found = try await ComposeService.mentions(keyword)
                guard !Task.isCancelled else { return }
                self?.users = found; self?.errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.users = []; self?.errorMessage = error.localizedDescription
            }
            self?.isLoading = false
        }
    }

    func cancel() { request?.cancel() }
}

/// 键盘上沿的一排人：接着打字就是搜昵称。
private struct MentionStrip: View {
    @ObservedObject var search: MentionSearch
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Group {
            if search.users.isEmpty {
                Group {
                    if search.isLoading { ProgressView() }
                    else { Text(search.errorMessage ?? "没有找到用户").font(.callout).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 最多几十个，不分页。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(search.users) { user in
                            Button { search.choose(user) } label: { item(user) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("@\(user.name)，\(Formatters.count(user.fans)) 粉丝")
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 8).padding(.bottom, 6)
    }

    /// 横屏时高度紧张，头像和名字排一行。
    @ViewBuilder private func item(_ user: MentionUser) -> some View {
        let name = Text(user.name).font(.caption).foregroundStyle(.primary).lineLimit(1)
        Group {
            if verticalSizeClass == .compact {
                HStack(spacing: 6) { avatar(user.face, size: 30); name }.padding(.horizontal, 8)
            } else {
                VStack(spacing: 4) { avatar(user.face, size: 40); name }.frame(width: 68)
            }
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// 装表情面板 / @ 候选的键盘区域视图：底色和键盘一致，高度随横竖屏变。
private final class ComposerInputPanel: UIInputView {
    /// 参数是「高度紧张」（横屏手机）。
    private let height: (Bool) -> CGFloat
    private let host: UIHostingController<AnyView>
    private var heightConstraint: NSLayoutConstraint!

    init(height: @escaping (Bool) -> CGFloat, content: some View) {
        self.height = height
        host = UIHostingController(rootView: AnyView(content))
        let screen = UIScreen.main.bounds
        super.init(frame: CGRect(x: 0, y: 0, width: screen.width, height: height(screen.height < 500)), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        heightConstraint = host.view.heightAnchor.constraint(equalToConstant: height(screen.height < 500))
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            heightConstraint,
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let wanted = height((window?.windowScene?.screen.bounds.height ?? UIScreen.main.bounds.height) < 500)
        if heightConstraint.constant != wanted { heightConstraint.constant = wanted }
    }
}
