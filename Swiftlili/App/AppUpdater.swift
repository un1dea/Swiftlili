import AppKit
import CryptoKit
import SwiftliliKit

/// 在线更新：启动时静默查一次 GitHub 上最新的 Release，有新版本才在侧栏露出一行。
/// 查询失败（很多网络连不上 GitHub）什么都不显示、不重试。
/// 下载的安装包用接口给的 SHA-256 校验后打开，覆盖安装由用户在访达里完成。
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    struct Release {
        let version: String
        let notes: String
        let package: URL
        let digest: String
        let page: URL
    }

    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case downloaded(URL)
        case failed(String)
    }

    /// 比当前版本新、且没被跳过的版本。
    @Published private(set) var release: Release?
    @Published private(set) var phase = Phase.idle

    private var hasChecked = false
    private var task: URLSessionDownloadTask?
    private var progress: NSKeyValueObservation?
    /// 取消或重新下载后加一，旧任务迟到的回调据此丢掉。
    private var attempt = 0
    private static let skippedKey = "update.skippedVersion"
    private static let latest = URL(string: "https://api.github.com/repos/un1dea/Swiftlili/releases/latest")!

    private static var currentVersion: String {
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
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let body: String?
        let assets: [Asset]
    }

    /// 整个进程只查一次。
    func checkOnce() async {
        guard !hasChecked else { return }
        hasChecked = true
        let current = Self.currentVersion
        var request = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Swiftlili", forHTTPHeaderField: "User-Agent")
        guard !current.isEmpty,
              let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let found = try? JSONDecoder().decode(Response.self, from: data) else { return }
        let version = found.tag_name.hasPrefix("v") ? String(found.tag_name.dropFirst()) : found.tag_name
        guard version.compare(current, options: .numeric) == .orderedDescending,
              version != UserDefaults.standard.string(forKey: Self.skippedKey),
              let package = found.assets.first(where: { $0.name.hasSuffix("-macOS.dmg") }),
              let digest = package.digest, digest.hasPrefix("sha256:") else { return }
        release = Release(version: version, notes: found.body ?? "", package: package.browser_download_url,
                          digest: String(digest.dropFirst(7)).lowercased(), page: found.html_url)
    }

    func skip() {
        guard let release else { return }
        cancel()
        UserDefaults.standard.set(release.version, forKey: Self.skippedKey)
        self.release = nil
    }

    func download() {
        guard let release, task == nil else { return }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("life.vae.Swiftlili/Updates", isDirectory: true)
        let destination = folder.appendingPathComponent(release.package.lastPathComponent)
        let digest = release.digest
        phase = .downloading(0)
        attempt += 1
        let current = attempt
        let task = URLSession.shared.downloadTask(with: release.package) { [weak self] file, response, error in
            // 临时文件在这个回调返回后就没了：当场校验并搬走。
            let result = Self.store(file, response: response, error: error, at: destination, digest: digest)
            Task { @MainActor in self?.finish(result, attempt: current) }
        }
        progress = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, case .downloading = self.phase else { return }
                self.phase = .downloading(fraction)
            }
        }
        self.task = task
        task.resume()
    }

    func cancel() {
        attempt += 1
        progress = nil
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// 打开安装包并退出：正在运行的 App 不能被覆盖。
    func install() {
        guard case .downloaded(let file) = phase else { return }
        guard FileManager.default.fileExists(atPath: file.path) else { phase = .idle; return }
        NSWorkspace.shared.open(file, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            let message = error?.localizedDescription
            Task { @MainActor in
                if let message { self?.phase = .failed(message) } else { NSApp.terminate(nil) }
            }
        }
    }

    private func finish(_ result: Result<URL, Error>, attempt: Int) {
        guard attempt == self.attempt else { return }
        task = nil
        progress = nil
        switch result {
        case .success(let file): phase = .downloaded(file)
        case .failure(let error): phase = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func store(_ file: URL?, response: URLResponse?, error: Error?,
                                          at destination: URL, digest: String) -> Result<URL, Error> {
        Result {
            guard let file, (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw error ?? APIError.server(code: -1, message: "下载失败")
            }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
                throw APIError.server(code: -1, message: "安装包校验不一致")
            }
            let folder = destination.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: folder)   // 只留这一次的安装包
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
    }
}
