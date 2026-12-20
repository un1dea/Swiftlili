import Foundation

// 修改个人资料（昵称 / 头像 / 签名 / 性别 / 生日）。
// 接口与参数名参照 B 站网页端的个人资料页；写入需要登录态与 `bili_jct`（csrf）。

/// 当前账号的可编辑资料：`GET /x/member/web/account`。
public struct AccountProfile: Decodable, Sendable, Equatable {
    public var name: String
    public var sign: String
    /// `yyyy-MM-dd`，未设置时为空。
    public var birthday: String
    public var sex: ProfileSex
    /// 本次改名是否免费（首次改名免费，之后要硬币）。
    public var nicknameIsFree: Bool

    enum CodingKeys: String, CodingKey { case uname, sign, birthday, sex, nickFree = "nick_free" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .uname)) ?? ""
        sign = (try? c.decode(String.self, forKey: .sign)) ?? ""
        birthday = (try? c.decode(String.self, forKey: .birthday)) ?? ""
        sex = ProfileSex(label: (try? c.decode(String.self, forKey: .sex)) ?? "")
        nicknameIsFree = (try? c.decode(Bool.self, forKey: .nickFree)) ?? false
    }
    public init(name: String, sign: String, birthday: String, sex: ProfileSex, nicknameIsFree: Bool) {
        self.name = name; self.sign = sign; self.birthday = birthday; self.sex = sex; self.nicknameIsFree = nicknameIsFree
    }
}

public enum ProfileSex: Int, CaseIterable, Sendable, Identifiable {
    case secret = 0, male = 1, female = 2
    public var id: Int { rawValue }
    public var title: String { ["保密", "男", "女"][rawValue] }
    public init(label: String) {
        switch label { case "男": self = .male; case "女": self = .female; default: self = .secret }
    }
}

public struct AccountProfileEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<AccountProfile>
    public let host = "api.bilibili.com"
    public let path = "/x/member/web/account"
    public init() {}
}

/// 所有"写资料"接口共用：表单 + csrf，只换路径和字段。
public struct ProfileUpdateEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let host = "api.bilibili.com"
    public let path: String
    public let method: HTTPMethod = .post
    public let fields: [(String, String)]
    public let csrf: String
    public var bodyItems: [URLQueryItem] { fields.map { .init(name: $0.0, value: $0.1) } + [.init(name: "csrf", value: csrf)] }
    init(path: String, fields: [(String, String)], csrf: String) { self.path = path; self.fields = fields; self.csrf = csrf }
}

/// 改昵称前的合法性 / 占用检查。
public struct NicknameCheckEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let nickname: String
    public let host = "api.bilibili.com"
    public let path = "/x/member/web/nickname/check"
    public var queryItems: [URLQueryItem] { [.init(name: "nickName", value: nickname)] }
    public init(nickname: String) { self.nickname = nickname }
}

public enum ProfileService {
    public static func load() async throws -> AccountProfile {
        let r = try await APIClient.shared.send(AccountProfileEndpoint())
        guard r.code == 0, let data = r.data else { throw APIError.server(code: r.code, message: r.message) }
        return data
    }

    public static func updateSign(_ sign: String) async throws {
        try await write("/x/member/web/sign/update", [("user_sign", sign)])
    }
    public static func updateSex(_ sex: ProfileSex) async throws {
        try await write("/x/member/web/sex/update", [("sex", String(sex.rawValue))])
    }
    public static func updateBirthday(_ birthday: String) async throws {
        try await write("/x/member/web/birthday/update", [("birthday", birthday)])
    }
    public static func updateNickname(_ name: String) async throws {
        let check = try await APIClient.shared.send(NicknameCheckEndpoint(nickname: name))
        guard check.code == 0 else { throw APIError.server(code: check.code, message: check.message) }
        try await write("/x/member/web/update", [("uname", name)])
    }
    /// 头像：JPEG / PNG 数据，按网页端的做法以 data URI 提交。
    public static func updateAvatar(jpeg: Data) async throws {
        try await write("/x/member/web/face/update", [("face", "data:image/jpeg;base64," + jpeg.base64EncodedString())])
    }

    private static func write(_ path: String, _ fields: [(String, String)]) async throws {
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let r = try await APIClient.shared.send(ProfileUpdateEndpoint(path: path, fields: fields, csrf: csrf))
        guard r.code == 0 else { throw APIError.server(code: r.code, message: r.message) }
    }
}

/// 编辑页共用的状态：把表单里的草稿与服务器上的值对比，只提交改过的项。
@MainActor
public final class ProfileEditModel: ObservableObject {
    @Published public var name = ""
    @Published public var sign = ""
    @Published public var sex: ProfileSex = .secret
    @Published public var birthday: Date?
    @Published public var avatarJPEG: Data?
    @Published public private(set) var isLoading = true
    @Published public private(set) var isSaving = false
    @Published public private(set) var nicknameIsFree = false
    @Published public var errorMessage: String?
    private var original: AccountProfile?

    public init() {}

    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    public func load() async {
        isLoading = true; defer { isLoading = false }
        do {
            let p = try await ProfileService.load()
            original = p
            name = p.name; sign = p.sign; sex = p.sex; nicknameIsFree = p.nicknameIsFree
            birthday = Self.formatter.date(from: p.birthday)
        } catch { errorMessage = error.localizedDescription }
    }

    public var hasChanges: Bool {
        guard let o = original else { return false }
        return name != o.name || sign != o.sign || sex != o.sex || birthdayString != o.birthday || avatarJPEG != nil
    }

    private var birthdayString: String { birthday.map(Self.formatter.string(from:)) ?? "" }

    /// 逐项提交改动；返回是否全部成功。失败时停在出错的那项，`errorMessage` 写明原因，已成功的项不会回滚。
    public func save() async -> Bool {
        guard let o = original, !isSaving else { return false }
        isSaving = true; defer { isSaving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmedName != o.name { try await ProfileService.updateNickname(trimmedName) }
            if sign != o.sign { try await ProfileService.updateSign(sign) }
            if sex != o.sex { try await ProfileService.updateSex(sex) }
            if !birthdayString.isEmpty, birthdayString != o.birthday { try await ProfileService.updateBirthday(birthdayString) }
            if let avatarJPEG { try await ProfileService.updateAvatar(jpeg: avatarJPEG) }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
