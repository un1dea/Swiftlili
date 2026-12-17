import Foundation

public struct StoredCookie: Codable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expires: Date?
    public let secure: Bool

    public init(_ cookie: HTTPCookie) {
        name = cookie.name; value = cookie.value; domain = cookie.domain
        path = cookie.path; expires = cookie.expiresDate; secure = cookie.isSecure
    }

    public var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path
        ]
        if let expires { properties[.expires] = expires }
        if secure { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
}

public actor CredentialStore {
    public static let shared = CredentialStore()
    private let fileURL = AppEnvironment.sessionDirectory.appendingPathComponent("cookies.json")
    private let legacyFileURL = AppEnvironment.legacySessionDirectory.appendingPathComponent("cookies.json")

    private init() {
        try? Self.migrateLegacyFile(
            from: legacyFileURL,
            to: fileURL
        )
    }

    #if os(tvOS)
    // tvOS 的沙盒只允许写 Caches / tmp（会被系统清掉）：登录凭据放进 UserDefaults。
    private static let defaultsKey = "session.cookies"
    #endif

    public func save(_ cookies: [HTTPCookie]) throws {
        #if os(tvOS)
        UserDefaults.standard.set(try JSONEncoder().encode(cookies.map(StoredCookie.init)), forKey: Self.defaultsKey)
        #else
        try FileManager.default.createDirectory(at: AppEnvironment.sessionDirectory,
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(cookies.map(StoredCookie.init))
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        #endif
    }

    public func load() throws -> [HTTPCookie] {
        #if os(tvOS)
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey) else { return [] }
        return try JSONDecoder().decode([StoredCookie].self, from: data)
            .compactMap(\.httpCookie).filter { $0.expiresDate.map { $0 > Date() } ?? true }
        #else
        let sourceURL = FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : legacyFileURL
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return [] }
        let records = try JSONDecoder().decode([StoredCookie].self, from: Data(contentsOf: sourceURL))
        return records.compactMap(\.httpCookie).filter { $0.expiresDate.map { $0 > Date() } ?? true }
        #endif
    }

    public func delete() throws {
        #if os(tvOS)
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        #endif
        for url in [fileURL, legacyFileURL] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private static func migrateLegacyFile(from sourceURL: URL, to destinationURL: URL) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: destinationURL.path),
              fileManager.fileExists(atPath: sourceURL.path) else { return }

        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }
}
