import Foundation

/// GitHub 上对本端有更新内容的最新正式版。三端共用：Mac 直接下载安装包，iOS 和 tvOS 只提醒。
public struct AppRelease: Identifiable, Equatable, Sendable {
    public let version: String
    /// 更新说明的 Markdown 原文。
    public let notes: String
    public let package: URL
    /// 安装包字节数。
    public let size: Int64
    /// 安装包的 SHA-256（小写）；接口没给时为 nil。
    public let digest: String?
    public let page: URL
    public var id: String { version }

    public enum Platform: CaseIterable, Sendable {
        case mac, iOS, tvOS

        static var current: Platform {
            #if os(macOS)
            .mac
            #elseif os(tvOS)
            .tvOS
            #else
            .iOS
            #endif
        }

        var packageSuffix: String {
            switch self {
            case .mac: "-macOS.dmg"
            case .iOS: "-iOS.ipa"
            case .tvOS: "-tvOS.ipa"
            }
        }

        private var names: [String] {
            switch self {
            case .mac: ["mac"]
            case .iOS: ["ios", "iphone", "ipad"]
            case .tvOS: ["tvos", "apple tv"]
            }
        }

        /// 文字里写到的平台；一个都没写时为空。
        static func mentioned(in text: String) -> Set<Platform> {
            if text.contains("三端") { return Set(allCases) }
            let text = text.lowercased()
            return Set(allCases.filter { $0.names.contains(where: text.contains) })
        }
    }

    public struct NoteLine: Equatable, Sendable {
        /// `heading` 是「新功能」「BUG 修复」，`group` 是下面单独一行粗体的分组（「播放」「macOS」）。
        public enum Kind: Sendable { case heading, group, item, text }
        public let text: String
        public let kind: Kind
    }

    /// 本端的更新内容。
    public var noteLines: [NoteLine] { noteLines(for: .current) }

    /// 只取和这个平台有关的条目，到「下载」一节为止；第一个标题之前的项目介绍不要，没有条目的标题也不要。
    /// 平台看条目自己和所属标题、分组里写到的名字，都没写就算所有平台都有。
    func noteLines(for platform: Platform) -> [NoteLine] {
        var result: [NoteLine] = []
        var heading: NoteLine?, group: NoteLine?
        var headingPlatforms: Set<Platform> = [], groupPlatforms: Set<Platform> = []
        for line in Self.lines(in: notes) {
            switch line.kind {
            case .heading:
                heading = line; group = nil
                headingPlatforms = Platform.mentioned(in: line.text); groupPlatforms = []
            case .group:
                group = line
                groupPlatforms = Platform.mentioned(in: line.text)
            case .item, .text:
                let platforms = headingPlatforms.union(groupPlatforms).union(Platform.mentioned(in: line.text))
                guard platforms.isEmpty || platforms.contains(platform) else { continue }
                result += [heading, group].compactMap { $0 } + [line]
                heading = nil; group = nil
            }
        }
        return result
    }

    /// 更新说明里一条内容都没写时没法判断，照常提醒。
    func concerns(_ platform: Platform) -> Bool {
        !noteLines(for: platform).isEmpty || !Self.lines(in: notes).contains { $0.kind == .item || $0.kind == .text }
    }

    private static func lines(in notes: String) -> [NoteLine] {
        var lines: [NoteLine] = []
        for raw in notes.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let line = trimmed.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if line.hasPrefix("## 下载") { break }
            if line.isEmpty || line.hasPrefix("|") { continue }
            if line.hasPrefix("#") {
                lines.append(NoteLine(text: String(line.drop { $0 == "#" || $0 == " " }), kind: .heading))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                lines.append(NoteLine(text: String(line.dropFirst(2)), kind: .item))
            } else if trimmed.hasPrefix("**"), trimmed.hasSuffix("**"), trimmed.components(separatedBy: "**").count == 3 {
                lines.append(NoteLine(text: line, kind: .group))
            } else {
                lines.append(NoteLine(text: line, kind: .text))
            }
        }
        if let first = lines.firstIndex(where: { $0.kind == .heading }) { lines.removeFirst(first) }
        return lines
    }

    public static var currentVersion: String {
        #if DEBUG
        // 调试：`-debugUpdateCurrent 2.2.0` 假装自己是旧版本。
        if let fake = UserDefaults.standard.string(forKey: "debugUpdateCurrent") { return fake }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private struct Response: Decodable {
        struct Asset: Decodable {
            let name: String
            let digest: String?
            let size: Int64
            let browser_download_url: URL
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let html_url: URL
        let body: String?
        let assets: [Asset]
    }

    /// 比 `current` 新、带这个平台的安装包、并且更新内容和这个平台有关的版本里最新的一个。
    /// 最新版只改了别的平台时，中间错过的版本仍然会提醒。
    static func parse(_ data: Data, newerThan current: String, platform: Platform = .current) -> AppRelease? {
        guard !current.isEmpty, let found = try? JSONDecoder().decode([Response].self, from: data) else { return nil }
        var releases = found.filter { !$0.draft && !$0.prerelease }.compactMap { item -> AppRelease? in
            let version = item.tag_name.hasPrefix("v") ? String(item.tag_name.dropFirst()) : item.tag_name
            guard version.compare(current, options: .numeric) == .orderedDescending,
                  let package = item.assets.first(where: { $0.name.hasSuffix(platform.packageSuffix) }) else { return nil }
            let digest = package.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
            return AppRelease(version: version, notes: item.body ?? "", package: package.browser_download_url, size: package.size,
                              digest: digest, page: item.html_url)
        }.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        #if DEBUG
        // 调试：`-debugUpdateNotes 文件路径` 把最新版的更新说明换成自己的，看长短不同的版面和按平台筛选。
        if let path = UserDefaults.standard.string(forKey: "debugUpdateNotes"), let newest = releases.first,
           let text = try? String(contentsOfFile: path, encoding: .utf8) {
            releases[0] = AppRelease(version: newest.version, notes: text, package: newest.package, size: newest.size,
                                     digest: newest.digest, page: newest.page)
        }
        #endif
        return releases.first { $0.concerns(platform) }
    }

    /// 查询失败（很多网络连不上 GitHub）和没有新版本都返回 nil，不提示。
    public static func newer() async -> AppRelease? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/un1dea/Swiftlili/releases?per_page=30")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Swiftlili", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data, newerThan: currentVersion)
    }

    private static let skippedKey = "update.skippedVersion"
    public var isSkipped: Bool { UserDefaults.standard.string(forKey: Self.skippedKey) == version }
    public func skip() { UserDefaults.standard.set(version, forKey: Self.skippedKey) }
}

/// iOS、tvOS 的新版本提醒：这两端不能自己安装，只告诉用户有新版本。
@MainActor
public final class UpdateReminder: ObservableObject {
    public static let shared = UpdateReminder()

    /// 比当前版本新、且没被用户关掉的版本。
    @Published public private(set) var release: AppRelease?
    private var lastCheck: Date?

    private init() {}

    /// 启动和回到前台时都可以调：App 常常在后台留很多天，一天最多查一次。
    public func check() async {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 86_400 { return }
        lastCheck = Date()
        guard let found = await AppRelease.newer(), !found.isSkipped, found != release else { return }
        release = found
    }

    /// 这个版本不再提醒，下个版本照常。
    public func skip() {
        release?.skip()
        release = nil
    }
}
