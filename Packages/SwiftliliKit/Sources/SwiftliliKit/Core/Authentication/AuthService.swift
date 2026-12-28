import Foundation

public struct AuthenticatedUser: Equatable, Codable, Sendable {
    public let id: Int64
    public let name: String
    public let avatarURL: URL?
    public let vipStatus: Int
    public let vipType: Int
    public let vipDueDate: Date?

    public init(id: Int64, name: String, avatarURL: URL?, vipStatus: Int, vipType: Int, vipDueDate: Date?) {
        self.id = id; self.name = name; self.avatarURL = avatarURL
        self.vipStatus = vipStatus; self.vipType = vipType; self.vipDueDate = vipDueDate
    }

    public var isVIP: Bool { vipStatus == 1 }
    public var vipTitle: String {
        guard isVIP else { return "普通用户" }
        return vipType == 2 ? "年度大会员" : "大会员"
    }
}

public actor AuthService {
    public static let shared = AuthService()
    private let client = APIClient.shared
    private let store = CredentialStore.shared

    /// 启动时恢复登录。返回 nil 只表示真的没登录（没有凭据，或服务器明确说未登录）；
    /// 请求失败时用上次确认过的账号资料，不会因为一次网络问题显示成未登录。
    public func restoreSession() async throws -> AuthenticatedUser? {
        for cookie in try await store.load() { HTTPCookieStorage.shared.setCookie(cookie) }
        try? await ensureDeviceIdentity()
        guard hasLoginCookie else { rememberUser(nil); return nil }
        // 还没有存过资料（升级后第一次启动）时多试两次。
        var retryDelays: [UInt64] = [1, 2]
        while true {
            do {
                let user = try await currentUser()
                if user != nil { try? await persistCurrentCookies() }
                return user
            } catch {
                if let user = rememberedUser { return user }
                guard !retryDelays.isEmpty else { throw error }
                try await Task.sleep(nanoseconds: retryDelays.removeFirst() * 1_000_000_000)
            }
        }
    }

    // MARK: 上次确认过的账号资料

    private static let userKey = "session.lastUser"

    private func loginCookie(_ name: String) -> String? {
        HTTPCookieStorage.shared.cookies?.first { $0.name == name && $0.domain.hasSuffix("bilibili.com") && !$0.value.isEmpty }?.value
    }

    private var hasLoginCookie: Bool { loginCookie("SESSDATA") != nil }

    /// 只在凭据属于同一个账号时才用。
    private var rememberedUser: AuthenticatedUser? {
        guard let data = UserDefaults.standard.data(forKey: Self.userKey),
              let user = try? JSONDecoder().decode(AuthenticatedUser.self, from: data) else { return nil }
        if let id = loginCookie("DedeUserID"), id != String(user.id) { return nil }
        return user
    }

    private func rememberUser(_ user: AuthenticatedUser?) {
        UserDefaults.standard.set(user.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.userKey)
    }

    #if DEBUG
    /// 启动参数 `-debugFailSession 次数`：前几次查询当前账号按断网处理。
    private var debugFailures = UserDefaults.standard.integer(forKey: "debugFailSession")
    #endif

    public func generateQRCode() async throws -> QRCodePayload {
        try await ensureDeviceIdentity()
        let response = try await client.send(QRCodeGenerateEndpoint())
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return data
    }

    public func loginCaptcha() async throws -> LoginCaptchaPayload {
        try await ensureDeviceIdentity()
        let response = try await client.send(LoginCaptchaEndpoint())
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return data
    }

    public func sendSMS(cid: String, tel: String, captcha: GeetestResult) async throws -> String {
        let response = try await client.send(SMSSendEndpoint(cid: cid, tel: tel, captcha: captcha))
        guard response.code == 0, let key = response.data?.captchaKey else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return key
    }

    public func loginWithSMS(cid: String, tel: String, code: String, captchaKey: String) async throws -> AuthenticatedUser {
        let response = try await client.send(SMSLoginEndpoint(cid: cid, tel: tel, code: code, captchaKey: captchaKey))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        if let status = response.data?.status, status != 0 {
            throw APIError.server(code: status, message: response.data?.message ?? "该账号需要额外验证，请改用扫码登录")
        }
        try await ensureDeviceIdentity()
        try await persistCurrentCookies()
        guard let user = try await currentUser() else {
            throw APIError.server(code: -1, message: "登录失败，请改用扫码登录")
        }
        return user
    }

    public func pollQRCode(key: String) async throws -> QRCodePollPayload {
        let response = try await client.send(QRCodePollEndpoint(key: key))
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        if data.code == 0 {
            importCookies(from: data.url)
            try await ensureDeviceIdentity()
            try await persistCurrentCookies()
        }
        return data
    }

    /// 用手动粘贴的 Cookie 登录。验证不通过时还原原有 Cookie，不落盘。
    public func loginWithCookies(_ text: String) async throws -> AuthenticatedUser {
        let values = Self.parseLoginCookies(text)
        guard values["SESSDATA"] != nil else {
            throw APIError.server(code: -1, message: "没有找到 SESSDATA")
        }
        try await ensureDeviceIdentity()
        let storage = HTTPCookieStorage.shared
        let previous = (storage.cookies ?? []).filter {
            Self.loginCookieNames.contains($0.name) && $0.domain.hasSuffix("bilibili.com")
        }
        previous.forEach(storage.deleteCookie)
        for (name, value) in values { setLoginCookie(name: name, value: value) }
        do {
            guard let user = try await currentUser() else {
                throw APIError.server(code: -101, message: "Cookie 无效或已过期")
            }
            // 以账号接口返回的 ID 为准，填错或没填都不影响。
            setLoginCookie(name: "DedeUserID", value: String(user.id))
            try await persistCurrentCookies()
            return user
        } catch {
            for cookie in storage.cookies ?? []
            where Self.loginCookieNames.contains(cookie.name) && cookie.domain.hasSuffix("bilibili.com") {
                storage.deleteCookie(cookie)
            }
            previous.forEach(storage.setCookie)
            throw error
        }
    }

    private static let loginCookieNames: Set<String> = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"]

    /// 接受整段 `Cookie:` 请求头、多行 `name=value`，或单独一个 SESSDATA 值。
    static func parseLoginCookies(_ text: String) -> [String: String] {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.lowercased().hasPrefix("cookie:") { body = String(body.dropFirst(7)) }
        var result: [String: String] = [:]
        for part in body.components(separatedBy: CharacterSet(charactersIn: ";\n\r")) {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let name = part[..<equals].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if loginCookieNames.contains(name), !value.isEmpty { result[name] = value }
        }
        if result.isEmpty, !body.isEmpty, body.rangeOfCharacter(from: CharacterSet(charactersIn: "=; \n")) == nil {
            result["SESSDATA"] = body
        }
        // 开发者工具开启“解码”时复制到的值带裸逗号，需要编回去。
        result["SESSDATA"] = result["SESSDATA"]?
            .replacingOccurrences(of: ",", with: "%2C")
            .replacingOccurrences(of: "*", with: "%2A")
        return result
    }

    private func setLoginCookie(name: String, value: String) {
        guard let cookie = HTTPCookie(properties: [
            .name: name, .value: value, .domain: ".bilibili.com", .path: "/",
            .secure: "TRUE", .expires: Date().addingTimeInterval(60 * 60 * 24 * 180)
        ]) else { return }
        HTTPCookieStorage.shared.setCookie(cookie)
    }

    public func currentUser() async throws -> AuthenticatedUser? {
        #if DEBUG
        if debugFailures > 0 { debugFailures -= 1; throw URLError(.notConnectedToInternet) }
        #endif
        let response = try await client.send(CurrentUserEndpoint())
        // -101 是「账号未登录」；其它错误码（风控、服务异常）不能当成未登录。
        guard response.code == 0 || response.code == -101 else {
            throw APIError.server(code: response.code, message: response.message)
        }
        guard response.code == 0, let data = response.data, data.isLogin,
              let id = data.mid, let name = data.uname else {
            rememberUser(nil)
            return nil
        }
        let vipDueDate = data.vipDueDate.flatMap { milliseconds -> Date? in
            guard milliseconds > 0 else { return nil }
            let timestamp = TimeInterval(milliseconds)
            return Date(timeIntervalSince1970: timestamp > 100_000_000_000 ? timestamp / 1_000 : timestamp)
        }
        let user = AuthenticatedUser(
            id: id,
            name: name,
            avatarURL: secureImageURL(data.face),
            vipStatus: data.vipStatus ?? 0,
            vipType: data.vipType ?? 0,
            vipDueDate: vipDueDate
        )
        rememberUser(user)
        return user
    }

    public func prepareAuthenticatedRequest() async throws {
        try await ensureDeviceIdentity()
        try await persistCurrentCookies()
    }

    public func authenticatedCSRFToken() async throws -> String {
        try await prepareAuthenticatedRequest()
        guard let value = HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?
            .value else {
            throw APIError.server(code: -1, message: "登录状态异常，请重新登录后再试")
        }
        return value
    }

    public func logout() async throws {
        rememberUser(nil)
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where cookie.domain.hasSuffix("bilibili.com") {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
        try await store.delete()
    }

    private func importCookies(from callbackURL: String?) {
        guard let callbackURL, let components = URLComponents(string: callbackURL) else { return }
        let names = Set(["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"])
        for item in components.queryItems ?? [] where names.contains(item.name) {
            guard let value = item.value, let cookie = HTTPCookie(properties: [
                .name: item.name, .value: value, .domain: ".bilibili.com", .path: "/",
                .secure: "TRUE", .expires: Date().addingTimeInterval(60 * 60 * 24 * 180)
            ]) else { continue }
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    private func ensureDeviceIdentity() async throws {
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        let names = Set(cookies.filter { $0.domain.hasSuffix("bilibili.com") }.map(\.name))
        guard !names.contains("buvid3") || !names.contains("buvid4") else { return }

        let response = try await client.send(DeviceIdentityEndpoint())
        guard response.code == 0, let identity = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }

        if !names.contains("buvid3") {
            setDeviceCookie(name: "buvid3", value: identity.buvid3)
        }
        if !names.contains("buvid4") {
            setDeviceCookie(name: "buvid4", value: identity.buvid4)
        }
        if !names.contains("b_nut") {
            setDeviceCookie(name: "b_nut", value: String(Int(Date().timeIntervalSince1970)))
        }
    }

    private func setDeviceCookie(name: String, value: String) {
        guard let cookie = HTTPCookie(properties: [
            .name: name,
            .value: value,
            .domain: ".bilibili.com",
            .path: "/",
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(60 * 60 * 24 * 365)
        ]) else { return }
        HTTPCookieStorage.shared.setCookie(cookie)
    }

    private func persistCurrentCookies() async throws {
        let cookies = HTTPCookieStorage.shared.cookies?
            .filter { $0.domain.hasSuffix("bilibili.com") } ?? []
        try await store.save(cookies)
    }

    private func secureImageURL(_ value: String?) -> URL? {
        guard let value, var components = URLComponents(string: value) else { return nil }
        if components.scheme == "http" { components.scheme = "https" }
        return components.url
    }
}
