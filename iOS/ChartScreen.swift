import SwiftliliKit
import SwiftUI
import UIKit

/// 「榜单」：和 macOS 版同样的六个栏目、同一份数据（`PopularHubViewModel`）。
/// 顶上固定一排栏目标签（和页面切换器一起铺整块毛玻璃），期数、分区这类二级筛选放在列表页头里随内容滚走。
/// 综合热门用视频网格，其余栏目是 `RowCollection` 的行 / 卡片。
struct ChartScreen: View {
    /// 页面切换器的底边。
    let switcherBottom: CGFloat
    /// 排行榜的分区菜单放在列表页头里；手机上它在页面标题行右侧。
    var categoryInHeader = true
    @ObservedObject private var model = PopularHubViewModel.shared
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openBangumi) private var openBangumi
    /// 分页里的页面拿不到左右安全区：iPhone Duo 右侧竖排的状态栏 / 标签栏要自己让开（iPad 由列表按分页器处理）。
    @State private var trailing = Self.sideInset

    private static var sideInset: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 0 : DeviceLayout.window?.safeAreaInsets.right ?? 0
    }

    private static let stripHeight: CGFloat = 44
    /// 胶囊的下沿（标签条上下各有 6pt 触摸边）：内容从它往下一个行距（20pt）开始，毛玻璃再往下垫 8pt。
    private var topInset: CGFloat { switcherBottom + 2 + Self.stripHeight - 6 }
    private var frostBottom: CGFloat { topInset + 8 }

    var body: some View {
        ZStack(alignment: .top) {
            content.id(model.key)

            ChipStrip(items: PopularHubViewModel.Section.allCases.map { ($0.title, $0) }, selection: model.section) {
                model.section = $0
            }
            .frame(height: Self.stripHeight)
            // 横向滚动默认会画进左右安全区：Duo 合上时右侧是状态栏。
            .clipped()
            .padding(.trailing, UIDevice.current.userInterfaceIdiom == .pad ? 0 : trailing)
            .padding(.top, switcherBottom + 2)
            .ignoresSafeArea(edges: .top)
        }
        .background(SafeAreaObserver { trailing = Self.sideInset })
        .onAppear { trailing = Self.sideInset }
        #if DEBUG
        // 调试：`-debugChart rank` 直接进某个栏目。
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-debugChart"), args.indices.contains(i + 1),
               let section = PopularHubViewModel.Section(rawValue: args[i + 1]) { model.section = section }
        }
        #endif
        .task(id: model.key) { Task { await model.loadIfNeeded() } }
        .onSectionChange { if $0 { Task { await model.loadIfNeeded() } } }
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        let feed = model.feed
        if model.section == .all {
            VideoCollection(
                videos: feed.videos,
                topInset: topInset,
                footer: videoFooter,
                onNearEnd: { _ in Task { await model.loadMore() } },
                onSelect: { openVideo($0) },
                onRetry: { Task { await model.refresh() } },
                onRefresh: { await model.refresh() },
                frostedBottom: frostBottom)
                .ignoresSafeArea()
        } else {
            list(feed)
        }
    }

    private var videoFooter: VideoCollectionFooter {
        let feed = model.feed
        if let message = feed.error { return .message(message, retryable: true) }
        if feed.isLoading || feed.isEmpty && feed.hasMore { return .loading }
        return feed.isEmpty ? .message("这里暂时没有内容", retryable: false) : .none
    }

    private var isPoster: Bool { model.section == .rank && !model.category.isVideo }

    private func list(_ feed: PopularHubViewModel.Feed) -> some View {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let section = model.section
        // 排行榜前三名、音乐榜第一名放在页头做大图。
        let heroCount = section == .rank ? 3 : section == .music ? 1 : 0
        let heroes = Array(feed.entries.prefix(heroCount))
        let rows = Array(feed.entries.dropFirst(heroCount))
        let minColumn: CGFloat = section == .precious ? (isPad ? 230 : 160) : 340
        let spacing: CGFloat = section == .precious ? 14 : 16
        return RowCollection(
            items: rows,
            key: { AnyHashable($0) },
            minColumnWidth: minColumn,
            margin: VideoGridMetrics.margin,
            rowSpacing: spacing,
            estimatedHeight: section == .precious ? 190 : 80,
            topInset: topInset,
            frostedBottom: frostBottom,
            contentTop: 20,
            bottomInset: SafeInsets.tabBarClearance(phone: 84, pad: 20),
            trailingInset: trailing,
            header: AnyView(header(feed, heroes: heroes).padding(.horizontal, VideoGridMetrics.margin)),
            footer: AnyView(footer(feed).padding(.horizontal, VideoGridMetrics.margin)),
            onNearEnd: { Task { await model.loadMore() } },
            onRefresh: { await model.refresh() }
        ) { entry in
            button(entry) {
                switch section {
                case .precious: ChartFeatureCard(entry: entry)
                case .weekly: ChartQuoteRow(entry: entry)
                default: ChartRow(entry: entry, style: section, poster: isPoster)
                }
            }
        }
        .ignoresSafeArea(edges: isPad ? [.vertical, .trailing] : .all)
    }

    /// 一项的点按和长按菜单。
    private func button(_ entry: ChartEntry, @ViewBuilder label: () -> some View) -> some View {
        Button {
            switch entry.target {
            case .video(let video): openVideo(video)
            case .season(let id): openBangumi(id)
            case nil: break
            }
        } label: { label().contentShape(Rectangle()) }
            .buttonStyle(ChartPressStyle())
            .contextMenu {
                if case .video(let video) = entry.target {
                    Button { run { try await VideoActions.addToWatchLater(bvid: video.bvid) } } label: { Label("添加到稍后再看", systemImage: "clock") }
                    Button { run { try await VideoActions.addToFavorites(bvid: video.bvid) } } label: { Label("收藏", systemImage: "star") }
                    Button { Toast.show(VideoActions.copyLink(bvid: video.bvid)) } label: { Label("复制视频链接", systemImage: "link") }
                }
            }
    }

    private func run(_ action: @escaping () async throws -> String) {
        Task { @MainActor in
            do { Toast.show(try await action()) } catch { Toast.show(error.localizedDescription) }
        }
    }

    // MARK: 页头

    private func header(_ feed: PopularHubViewModel.Feed, heroes: [ChartEntry]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.section {
            case .weekly: weeklyHeader
            case .rank: if categoryInHeader { RankCategoryMenu() }
            case .music: musicHeader
            default: EmptyView()
            }
            if model.section == .rank, !heroes.isEmpty {
                PodiumLayout {
                    ForEach(heroes) { entry in
                        button(entry) { ChartHero(entry: entry) }
                    }
                }
                .padding(.bottom, 8)
            }
            if model.section == .music, let first = heroes.first {
                button(first) { ChartBanner(entry: first) }.padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
        // 页头的菜单按钮和旁边的胶囊同色，不染主题色。
        .tint(.primary)
    }

    /// 一期「杂志」的刊头：本期主题当大标题，下面是期号日期和选期。
    private var weeklyHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.weekly?.subject ?? "每周必看").font(.title2.weight(.bold)).lineLimit(2)
                Text("\(model.weekly?.name ?? " ") · 每周五 18:00 更新").font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                ChartStepButton(symbol: "chevron.left", label: "上一期", enabled: canStep(1)) { step(1) }
                Menu {
                    ForEach(years(model.weeklyPeriods, year: { String($0.name.prefix(4)) }), id: \.year) { group in
                        Menu("\(group.year) 年") {
                            ForEach(group.items) { period in
                                Toggle(period.name, isOn: Binding(get: { period.number == model.weekly?.number },
                                                                  set: { _ in model.weeklyNumber = period.number }))
                            }
                        }
                    }
                } label: { ChartMenuLabel(title: "选期") }
                .disabled(model.weeklyPeriods.isEmpty)
                ChartStepButton(symbol: "chevron.right", label: "下一期", enabled: canStep(-1)) { step(-1) }
            }
        }
    }

    private var musicHeader: some View {
        let periods = model.musicPeriods[model.musicKind] ?? []
        let kind = model.musicKind
        return HStack(spacing: 8) {
            ChipStrip(items: MusicChartKind.allCases.map { ($0.title, $0) }, selection: kind, margin: 0) { model.musicKind = $0 }
                .fixedSize()
            Spacer(minLength: 0)
            Menu {
                ForEach(years(periods, year: { String(Calendar.current.component(.year, from: Self.date($0))) }), id: \.year) { group in
                    Menu("\(group.year) 年") {
                        ForEach(group.items) { period in
                            Toggle(Self.title(period), isOn: Binding(get: { period.id == model.music?.id },
                                                                     set: { _ in model.musicPeriodID[kind] = period.id }))
                        }
                    }
                }
            } label: { ChartMenuLabel(title: model.music.map(Self.title) ?? "选择期数") }
            .disabled(model.music == nil)
        }
    }

    private func years<T>(_ items: [T], year: (T) -> String) -> [(year: String, items: [T])] {
        var result: [(year: String, items: [T])] = []
        for item in items {
            let key = year(item)
            if let index = result.firstIndex(where: { $0.year == key }) { result[index].items.append(item) }
            else { result.append((key, [item])) }
        }
        return result
    }

    private static func date(_ period: MusicPeriod) -> Date { Date(timeIntervalSince1970: TimeInterval(period.publishTime)) }
    private static func title(_ period: MusicPeriod) -> String {
        let parts = Calendar.current.dateComponents([.month, .day], from: date(period))
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日 第\(period.number)期"
    }

    /// 期数列表新的在前：+1 是更早一期。
    private func canStep(_ offset: Int) -> Bool {
        guard let current = model.weekly, let i = model.weeklyPeriods.firstIndex(of: current) else { return false }
        return model.weeklyPeriods.indices.contains(i + offset)
    }

    private func step(_ offset: Int) {
        guard canStep(offset), let current = model.weekly, let i = model.weeklyPeriods.firstIndex(of: current) else { return }
        model.weeklyNumber = model.weeklyPeriods[i + offset].number
    }

    // MARK: 页脚（骨架 / 错误 / 空）

    @ViewBuilder private func footer(_ feed: PopularHubViewModel.Feed) -> some View {
        if let error = feed.error {
            VStack(spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await model.refresh() } }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 24)
        } else if feed.isEmpty && (feed.isLoading || feed.hasMore) {
            ChartSkeletonView(section: model.section, poster: isPoster)
        } else if feed.isEmpty {
            Text("这里暂时没有内容").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 32)
        } else if feed.hasMore {
            ChartSkeletonView(section: model.section, poster: isPoster, count: 2).padding(.top, 16)
        }
    }
}

// MARK: - 栏目标签

/// 一排可横滑的胶囊标签；换选中项时滚到它露出来。
struct ChipStrip<Value: Hashable>: View {
    let items: [(title: String, value: Value)]
    let selection: Value
    var margin: CGFloat = VideoGridMetrics.margin
    let select: (Value) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.value) { item in
                        let selected = selection == item.value
                        Button { select(item.value) } label: {
                            Text(item.title)
                                .font(.footnote.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(selected ? Color("AccentColor") : Color(.secondarySystemFill), in: Capsule())
                                .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(item.value)
                    }
                }
                .padding(.horizontal, margin)
                // 胶囊上下各留一点，整条有 44pt 高可以按住横滑，手指稍偏也不会落到下面的分页上。
                .padding(.vertical, 6)
            }
            .onChange(of: selection) { value in withAnimation { proxy.scrollTo(value, anchor: .center) } }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
    }
}

private struct ChartMenuLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).opacity(0.55)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).frame(height: 32)
        .background(Color(.secondarySystemFill), in: Capsule())
    }
}

private struct ChartStepButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.weight(.semibold))
                .frame(width: 44, height: 32)
                .background(Color(.secondarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct ChartPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// 按显示尺寸向图床要小图，不下几百 KB 的原图。
private func sized(_ url: URL?, _ width: Int, _ height: Int) -> URL? {
    guard let url, url.host?.hasSuffix("hdslb.com") == true, !url.absoluteString.contains("@") else { return url }
    return URL(string: url.absoluteString + "@\(width)w_\(height)h_1c.webp") ?? url
}

private func rankColor(_ rank: Int) -> Color { rank <= 3 ? Color("AccentColor") : Color.secondary }

// MARK: - 版式

/// 排行榜前三名：窄屏第一名通栏、二三名并排；宽屏第一名占三分之二，二三名上下叠在右边。
private struct PodiumLayout: Layout {
    private let gap: CGFloat = 12

    private func frames(width: CGFloat, count: Int) -> [CGRect] {
        let all: [CGRect]
        if width >= 640 {
            let height = min((width * 0.66 * 9 / 16).rounded(), 400)
            let first = (width * 0.66).rounded(), small = (height - gap) / 2
            all = [CGRect(x: 0, y: 0, width: first, height: height),
                   CGRect(x: first + gap, y: 0, width: width - first - gap, height: small),
                   CGRect(x: first + gap, y: small + gap, width: width - first - gap, height: small)]
        } else {
            let height = (width * 9 / 16).rounded(), half = (width - gap) / 2, small = (half * 9 / 16).rounded()
            all = [CGRect(x: 0, y: 0, width: width, height: height),
                   CGRect(x: 0, y: height + gap, width: half, height: small),
                   CGRect(x: half + gap, y: height + gap, width: half, height: small)]
        }
        return Array(all.prefix(count))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        return CGSize(width: width, height: frames(width: width, count: subviews.count).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, count: subviews.count)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// 排行榜前三名的大图：名次和标题压在封面上。
private struct ChartHero: View {
    let entry: ChartEntry
    var body: some View {
        GeometryReader { proxy in
            let large = proxy.size.width > 240
            CoverImage(url: large ? sized(entry.image, 960, 540) : sized(entry.image, 480, 270), radius: 14, scrimHeight: proxy.size.height * 0.75) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(entry.rank)").font(.system(size: large ? 40 : 24, weight: .bold).monospacedDigit())
                    Text(entry.headline).font(large ? .headline : .caption.weight(.semibold))
                    Text(entry.subtitle).font(large ? .caption : .caption2).opacity(0.85)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(large ? 12 : 8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 音乐榜第一名。
private struct ChartBanner: View {
    let entry: ChartEntry
    @State private var image: UIImage?
    private var artwork: URL? { sized(entry.thumbnail ?? entry.image, 336, 336) }

    var body: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: 112, height: 112)
                .overlay { CachedImage(url: artwork, onImage: { image = $0 }) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("\(entry.rank)").font(.system(size: 30, weight: .bold).monospacedDigit())
                    ChartTrendText(trend: entry.trend, onDark: true)
                }
                Text(entry.headline).font(.headline).lineLimit(2)
                Text(entry.subtitle).font(.caption).opacity(0.85).lineLimit(1)
                Text(entry.detail).font(.caption.monospacedDigit().weight(.medium)).opacity(0.85)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(Color(uiColor: CoverStyle.tag(ImageCache.shared.cachedImage(for: artwork) ?? image)),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct ChartTrendText: View {
    let trend: ChartEntry.Trend?
    var onDark = false
    var body: some View {
        let (text, label, hot): (String, String, Bool) = switch trend {
        case .up(let n): ("▲\(n)", "上升 \(n)", true)
        case .down(let n): ("▼\(n)", "下降 \(n)", false)
        case .new: ("新", "新上榜", true)
        case .same: ("—", "名次不变", false)
        case nil: ("", "", false)
        }
        Text(text).font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(onDark ? Color.white : hot ? Color("AccentColor") : Color(.tertiaryLabel))
            .accessibilityLabel(label)
    }
}

/// 排行榜、音乐榜、手游热榜的一行。
private struct ChartRow: View {
    let entry: ChartEntry
    let style: PopularHubViewModel.Section
    let poster: Bool

    private var imageSize: CGSize {
        poster ? CGSize(width: 54, height: 72) : style == .music ? CGSize(width: 56, height: 56) : CGSize(width: 124, height: 70)
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(spacing: 2) {
                Text("\(entry.rank)").font(.headline.monospacedDigit()).foregroundStyle(rankColor(entry.rank))
                    .minimumScaleFactor(0.7).lineLimit(1)
                if entry.trend != nil { ChartTrendText(trend: entry.trend) }
            }
            .frame(width: 30)
            Color.clear.frame(width: imageSize.width, height: imageSize.height)
                .overlay { CachedImage(url: sized(entry.thumbnail ?? entry.image, Int(imageSize.width) * 3, Int(imageSize.height) * 3)) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(uiColor: CoverStyle.edge), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.headline).font(.subheadline.weight(.semibold)).lineLimit(style == .music ? 1 : 2)
                    .multilineTextAlignment(.leading)
                if !entry.subtitle.isEmpty { Text(entry.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                let extra = [entry.detail, entry.detail2].filter { !$0.isEmpty }.joined(separator: " · ")
                if !extra.isEmpty { Text(extra).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}

/// 每周必看：封面在左，推荐语当标题。
private struct ChartQuoteRow: View {
    let entry: ChartEntry
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverImage(url: sized(entry.image, 420, 237), radius: 10, scrimHeight: 0) { EmptyView() }
                .frame(width: 140, height: 79)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.headline).font(.subheadline.weight(.semibold)).lineLimit(3).multilineTextAlignment(.leading)
                if entry.caption != entry.headline { Text(entry.caption).font(.caption).lineLimit(1) }
                Text(entry.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}

/// 入站必刷：和视频网格一样的卡片，封面下面一条主题色的入选理由。
private struct ChartFeatureCard: View {
    let entry: ChartEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverImage(url: sized(entry.image, 480, 270), radius: 14) {
                HStack(spacing: 6) {
                    Text(entry.subtitle).frame(maxWidth: .infinity, alignment: .leading)
                    Text(entry.detail).monospacedDigit().layoutPriority(1)
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.bottom, 6)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            if !entry.caption.isEmpty {
                Text(entry.caption).font(.caption.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(Color("AccentColor"))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color("AccentColor").opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Text(entry.headline).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 骨架

/// 尺寸跟着上面各版式。
private struct ChartSkeletonView: View {
    let section: PopularHubViewModel.Section
    let poster: Bool
    /// nil = 首次加载（带大图）。
    var count: Int?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
                            count: section == .precious ? (sizeClass == .regular ? 3 : 2) : (sizeClass == .regular ? 2 : 1))
        VStack(spacing: 20) {
            if count == nil, section == .rank {
                PodiumLayout { ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.08)) } }
            }
            if count == nil, section == .music { SkeletonBar(height: 140, radius: 16) }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(0..<(count ?? 8), id: \.self) { _ in item }
            }
        }
        .skeleton()
    }

    @ViewBuilder private var item: some View {
        switch section {
        case .precious:
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBar(height: 100, radius: 14)
                SkeletonLine(.subheadline)
                SkeletonLine(.subheadline, width: 90)
            }
        default:
            HStack(spacing: 10) {
                if section != .weekly { SkeletonBar(width: 30, height: 16) }
                SkeletonBar(width: section == .weekly ? 140 : poster ? 54 : section == .music ? 56 : 124,
                            height: section == .weekly ? 79 : poster ? 72 : section == .music ? 56 : 70, radius: 8)
                VStack(alignment: .leading, spacing: 4) {
                    SkeletonLine(.subheadline)
                    SkeletonLine(.caption, width: 90)
                }
            }
        }
    }
}

/// 排行榜的分区菜单。`onlyOnRank`：放在页面标题行时，只有看排行榜才出现。
struct RankCategoryMenu: View {
    var onlyOnRank = false
    @ObservedObject private var model = PopularHubViewModel.shared

    var body: some View {
        if !onlyOnRank || model.section == .rank {
            let current = PopularHubViewModel.RankCategory.all.first { $0.value == model.category }
            Menu {
                Picker("分区", selection: $model.category) {
                    ForEach(PopularHubViewModel.RankCategory.all, id: \.value) { Text($0.title).tag($0.value) }
                }
            } label: {
                ChartMenuLabel(title: current.map { onlyOnRank ? $0.title : "分区：\($0.title)" } ?? "分区")
            }
            .tint(.primary)
        }
    }
}
