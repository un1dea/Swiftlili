import SwiftUI
import SwiftliliKit

/// 选集里的一集：番剧分集和普通视频的分 P 共用。
struct EpisodeItem: Identifiable, Hashable {
    let id: Int64
    let title: String
    private let cover: URL?
    let seconds: Int
    var badge = ""

    init(_ episode: BangumiEpisode) {
        id = episode.id
        title = episode.displayName
        cover = episode.cover
        seconds = episode.durationSeconds
        badge = episode.badge
    }

    /// 分 P 用它自己的首帧截图；老稿件没有截图时用稿件封面。
    init(page: VideoDetailPayload.Page, videoCover: String) {
        id = Int64(page.page)
        title = page.part.isEmpty ? "P\(page.page)" : "P\(page.page) \(page.part)"
        let raw = page.firstFrame.flatMap { $0.isEmpty ? nil : $0 } ?? videoCover
        cover = URL(string: raw.replacingOccurrences(of: "http://", with: "https://"))
        seconds = page.duration
    }

    /// 小图地址。显示时才拼：一部番可能有上千集。
    var thumbnail: URL? { cover.flatMap { URL(string: $0.absoluteString + "@480w_270h_1c.webp") } }
}

/// 一集的封面：右下时长；正在播的一集有粉色描边和「播放中」标签。
private struct EpisodeCover: View {
    let item: EpisodeItem
    let isCurrent: Bool
    private let radius: CGFloat = 10

    var body: some View {
        CoverImage(url: item.thumbnail, radius: radius, tag: isCurrent ? "" : item.badge, scrimHeight: item.seconds > 0 ? 44 : 0) {
            if item.seconds > 0 { CoverDuration(text: Formatters.duration(item.seconds)) }
        }
        .overlay(alignment: .topLeading) {
            if isCurrent { BangumiBadge(text: "播放中", color: Color("AccentColor")).padding(6) }
        }
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color("AccentColor"), lineWidth: 2)
            }
        }
    }
}

/// 播放界面的一排选集：封面 + 集名，停在正在播的一集；「全部」打开 `EpisodeSheet`。
struct EpisodeStrip: View {
    let items: [EpisodeItem]
    let currentID: Int64?
    let onShowAll: () -> Void
    let onSelect: (EpisodeItem) -> Void

    static let cardWidth: CGFloat = 148
    static let coverHeight: CGFloat = 83
    static let gap: CGFloat = 6
    /// 撑出列表高度：封面 + 两行集名。用真实文字量，字号和中文行高都算得准。
    private var heightTemplate: some View {
        VStack(spacing: Self.gap) {
            Color.clear.frame(height: Self.coverHeight)
            Text("集\n集").font(.footnote.weight(.semibold)).lineLimit(2).fixedSize()
        }
        .frame(maxWidth: .infinity)
        .hidden()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选集").font(.headline)
                Text("共 \(items.count) 集").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button(action: onShowAll) {
                    HStack(spacing: 2) { Text("全部"); Image(systemName: "chevron.right").font(.caption2.weight(.bold)) }
                        .font(.subheadline)
                }
                .accessibilityLabel("全部选集")
            }
            heightTemplate.overlay {
                RowCollection(items: items, key: { $0.id == currentID }, axis: .horizontal,
                              itemWidth: Self.cardWidth, margin: 16, rowSpacing: 10, focus: currentID) { item in
                    let isCurrent = item.id == currentID
                    Button { onSelect(item) } label: {
                        VStack(alignment: .leading, spacing: Self.gap) {
                            EpisodeCover(item: item, isCurrent: isCurrent)
                                .frame(width: Self.cardWidth, height: Self.coverHeight)
                            Text(item.title).font(.footnote.weight(isCurrent ? .semibold : .regular)).foregroundStyle(.primary)
                                .multilineTextAlignment(.leading).lineLimit(2)
                        }
                        .frame(width: Self.cardWidth, alignment: .leading)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .id(item.id)
                }
            }
            .padding(.horizontal, -16)           // 列表通屏：抵消页面的水平边距，首尾由 `margin` 留出
        }
    }
}

/// 选集还没到时的占位，与 `EpisodeStrip` 一致。
struct EpisodeStripSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选集").font(.headline)
            HStack(alignment: .top, spacing: 10) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: EpisodeStrip.gap) {
                        SkeletonBar(width: EpisodeStrip.cardWidth, height: EpisodeStrip.coverHeight, radius: 10)
                        VStack(alignment: .leading, spacing: 0) {
                            SkeletonLine(.footnote, width: EpisodeStrip.cardWidth)
                            SkeletonLine(.footnote, width: 80)
                        }
                    }
                }
            }
            .skeleton()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            .padding(.trailing, -16)
        }
    }
}

/// 全部分集面板：每集一行（封面 + 集名），打开时停在正在播的一集。集数多时按 50 集一段，顶部切换区间。
struct EpisodeSheet: View {
    let items: [EpisodeItem]
    var currentID: Int64?
    let onSelect: (EpisodeItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var group: Int
    @State private var descending = false
    @State private var detent: PresentationDetent = .medium

    private static let groupSize = 50

    init(items: [EpisodeItem], currentID: Int64? = nil, onSelect: @escaping (EpisodeItem) -> Void) {
        self.items = items; self.currentID = currentID; self.onSelect = onSelect
        _group = State(initialValue: (items.firstIndex { $0.id == currentID } ?? 0) / Self.groupSize)
    }

    private var groupCount: Int { max(1, (items.count + Self.groupSize - 1) / Self.groupSize) }
    private var visible: [EpisodeItem] {
        let start = min(group * Self.groupSize, items.count)
        let slice = Array(items[start..<min(start + Self.groupSize, items.count)])
        return descending ? slice.reversed() : slice
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if groupCount > 1 { groupBar }
                RowCollection(items: visible, key: { $0.id == currentID }, minColumnWidth: 320,
                              margin: 16, rowSpacing: 12, estimatedHeight: 72, contentTop: 8, bottomInset: 28,
                              focus: currentID) { row($0).id($0.id) }
                    // 换区间、换顺序是另一份列表：从头开始，或停在正在播的一集。
                    .id("\(group)-\(descending)")
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            // Duo 合上：半高时弹层在右侧系统栏下方，不用让位；全高时系统栏叠在弹层上，保留安全区。
            .ignoresSafeArea(.container, edges: SafeInsets.hasSideStatusBar && detent == .medium ? .horizontal : [])
            .fixedSheetBackground()
            .navigationTitle("全部分集 · \(items.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { descending.toggle() } label: { Image(systemName: descending ? "arrow.down" : "arrow.up") }
                        .accessibilityLabel(descending ? "倒序" : "正序")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    private var groupBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(0..<groupCount, id: \.self) { g in
                        Button { group = g } label: {
                            Text("\(g * Self.groupSize + 1)-\(min((g + 1) * Self.groupSize, items.count))")
                                .font(.footnote.weight(.medium).monospacedDigit())
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(g == group ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
                                .foregroundStyle(g == group ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain).id(g)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(group, anchor: .center) }
        }
        .padding(.vertical, 8)
    }

    private func row(_ item: EpisodeItem) -> some View {
        let isCurrent = item.id == currentID
        return Button { onSelect(item) } label: {
            HStack(spacing: 12) {
                EpisodeCover(item: item, isCurrent: isCurrent).frame(width: 128, height: 72)
                Text(item.title).font(.subheadline.weight(isCurrent ? .semibold : .regular)).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading).lineLimit(3)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
