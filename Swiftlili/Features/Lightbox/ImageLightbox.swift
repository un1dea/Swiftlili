import AppKit
import SwiftUI
import SwiftliliKit

/// 图片浏览状态：一组图片 + 当前第几张。
struct LightboxState: Equatable {
    var urls: [URL]
    var index: Int
}

/// 窗口内的图片浏览层（Quick Look / 照片的做法），代替原来的"弹出一个超大新窗口"：
/// - 暗色遮罩盖在整个窗口上，图片适应窗口大小；
/// - 多图：左右按钮、←/→ 键切换，底部 `2 / 4`；
/// - Esc、点击空白处、关闭按钮都能退出；
/// - 双指缩放（1×–4×），放大后可拖动；双击在"适应窗口"和"2×"之间切换。
struct ImageLightbox: View {
    @EnvironmentObject private var appState: AppState
    let state: LightboxState

    @State private var image: NSImage?
    @State private var isLoading = true
    @State private var failed = false
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero

    private var count: Int { state.urls.count }
    private var url: URL? { state.urls.indices.contains(state.index) ? state.urls[state.index] : nil }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityHidden(true)

            GeometryReader { proxy in
                ZStack {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: proxy.size.width - 160, maxHeight: proxy.size.height - 150)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
                            .scaleEffect(zoom)
                            .offset(offset)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { zoom = min(max(committedZoom * $0, 1), 4) }
                                    .onEnded { _ in
                                        committedZoom = zoom
                                        if zoom <= 1.01 { resetZoom() }
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture()
                                    .onChanged { value in
                                        guard zoom > 1 else { return }
                                        offset = CGSize(width: committedOffset.width + value.translation.width,
                                                        height: committedOffset.height + value.translation.height)
                                    }
                                    .onEnded { _ in committedOffset = offset }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                    if zoom > 1 { resetZoom() } else { zoom = 2; committedZoom = 2 }
                                }
                            }
                            .transition(.opacity)
                    } else if failed {
                        VStack(spacing: 10) {
                            Image(systemName: "photo").font(.system(size: 34, weight: .light))
                            Text("图片加载失败").font(.system(size: 14))
                            Button("重试") { Task { await load() } }.buttonStyle(.bordered)
                        }
                        .foregroundStyle(.white.opacity(0.85))
                    } else {
                        ProgressView().controlSize(.regular).colorScheme(.dark)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }

            // 关闭（右上）
            VStack {
                HStack {
                    Spacer()
                    glassButton("xmark", label: "关闭", action: close).keyboardShortcut(.cancelAction)
                }
                Spacer()
            }
            .padding(18)

            // 上一张 / 下一张
            if count > 1 {
                HStack {
                    if state.index > 0 { glassButton("chevron.left", label: "上一张", size: 40) { step(-1) } }
                    Spacer()
                    if state.index < count - 1 { glassButton("chevron.right", label: "下一张", size: 40) { step(1) } }
                }
                .padding(.horizontal, 24)

                VStack {
                    Spacer()
                    Text("\(state.index + 1) / \(count)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Capsule().fill(.black.opacity(0.45)))
                        .padding(.bottom, 24)
                        .accessibilityLabel("第 \(state.index + 1) 张，共 \(count) 张")
                }
            }
        }
        .task(id: state.index) { await load() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("图片浏览")
    }

    // MARK: 操作

    private func close() { appState.lightbox = nil }

    private func step(_ delta: Int) {
        let next = state.index + delta
        guard state.urls.indices.contains(next) else { return }
        appState.lightbox = LightboxState(urls: state.urls, index: next)
    }

    private func resetZoom() {
        zoom = 1; committedZoom = 1; offset = .zero; committedOffset = .zero
    }

    private func load() async {
        guard let url else { return }
        resetZoom()
        isLoading = true; failed = false; image = nil
        defer { isLoading = false }
        do {
            let loaded = try await ImageRepository.shared.image(for: url, maximumPixelSize: 2400)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { image = loaded }
            // 预取相邻两张，切换时立刻就有。
            for neighbor in [state.index - 1, state.index + 1] where state.urls.indices.contains(neighbor) {
                let u = state.urls[neighbor]
                Task { _ = try? await ImageRepository.shared.image(for: u, maximumPixelSize: 2400) }
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    // MARK: 控件：macOS 26+ 用 Liquid Glass，更早的系统用系统材质

    @ViewBuilder private func glassButton(_ symbol: String, label: String, size: CGFloat = 34, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        if #available(macOS 26.0, *) {
            button.glassEffect(.regular.interactive(), in: .circle)
        } else {
            button.background(Circle().fill(.ultraThinMaterial)).overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// 承载浏览层的 AppKit 容器：负责接管键盘（←/→ 切换、Esc 关闭），并把整个窗口盖住。
final class LightboxContainerView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}
