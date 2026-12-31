import Foundation

// MARK: - 收藏夹接口

/// 把一个视频加进 / 移出收藏夹（一次可以改多个）。
public struct DealFavoriteEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let add: [Int64]
    public let remove: [Int64]
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/deal"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: add.map(String.init).joined(separator: ",")),
            .init(name: "del_media_ids", value: remove.map(String.init).joined(separator: ",")),
            .init(name: "csrf", value: csrf)
        ]
    }
}

public struct CreateFavoriteFolderEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FavoriteFolder>
    public let title: String
    public let isPrivate: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/folder/add"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "title", value: title),
            .init(name: "privacy", value: isPrivate ? "1" : "0"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

/// 收藏夹的简介和封面。编辑时要原样带回去，不带会被清空。
public struct FavoriteFolderInfoEndpoint: BiliEndpoint {
    public struct Info: Decodable, Sendable {
        public let intro: String?
        public let cover: String?
    }
    public typealias Response = BiliEnvelope<Info>
    public let folderID: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/folder/info"
    public var queryItems: [URLQueryItem] { [.init(name: "media_id", value: String(folderID))] }
}

public struct EditFavoriteFolderEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let folderID: Int64
    public let title: String
    public let isPrivate: Bool
    public let intro: String
    public let cover: String
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/folder/edit"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "media_id", value: String(folderID)),
            .init(name: "title", value: title),
            .init(name: "privacy", value: isPrivate ? "1" : "0"),
            .init(name: "intro", value: intro),
            .init(name: "cover", value: cover),
            .init(name: "csrf", value: csrf)
        ]
    }
}

public struct DeleteFavoriteFolderEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let folderID: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/folder/del"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [.init(name: "media_ids", value: String(folderID)), .init(name: "csrf", value: csrf)]
    }
}

/// 把收藏夹里的一项挪到另一个收藏夹。`resource` 是 `编号:类型`。
public struct MoveFavoriteEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let resource: String
    public let from: Int64
    public let to: Int64
    public let mid: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/move"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "src_media_id", value: String(from)),
            .init(name: "tar_media_id", value: String(to)),
            .init(name: "mid", value: String(mid)),
            .init(name: "resources", value: resource),
            .init(name: "platform", value: "web"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

// MARK: - 操作

/// 收藏相关的写操作。改完发 `didChange`，收藏页据此重新拉收藏夹和当前列表。
@MainActor
public enum FavoriteService {
    public static let didChange = Notification.Name("swiftlili.favoritesDidChange")
    /// 收藏夹名称的字数上限。
    public static let titleLimit = 20

    /// `rid` 给了视频号时，每个收藏夹的 `favState` 表示它是否已经收藏了这个视频。
    public static func folders(mid: Int64, rid: Int64? = nil) async throws -> [FavoriteFolder] {
        let response = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: mid, rid: rid))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        return response.data?.list ?? []
    }

    public static func aid(bvid: String) async throws -> Int64 {
        let response = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
        guard response.code == 0, let data = response.data else {
            throw APIError.video(code: response.code, message: response.message)
        }
        return data.aid
    }

    public static func update(aid: Int64, add: [Int64], remove: [Int64]) async throws {
        try check(try await APIClient.shared.send(
            DealFavoriteEndpoint(aid: aid, add: add, remove: remove, csrf: try await csrf())))
        post(FavoriteChange(aid: aid, added: add, removed: remove))
    }

    /// 一键三连和「直接收藏」用：放进默认收藏夹。
    public static func addToDefaultFolder(aid: Int64, mid: Int64) async throws {
        let all = try await folders(mid: mid)
        guard let folder = all.first(where: \.isDefault) ?? all.first else {
            throw APIError.server(code: -1, message: "没有可用的收藏夹")
        }
        try await update(aid: aid, add: [folder.id], remove: [])
    }

    @discardableResult
    public static func createFolder(title: String, isPrivate: Bool) async throws -> FavoriteFolder {
        let response = try await APIClient.shared.send(
            CreateFavoriteFolderEndpoint(title: title, isPrivate: isPrivate, csrf: try await csrf()))
        guard response.code == 0, let folder = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        post(FavoriteChange(created: folder))
        return folder
    }

    public static func editFolder(_ id: Int64, title: String, isPrivate: Bool) async throws {
        let info = try await APIClient.shared.send(FavoriteFolderInfoEndpoint(folderID: id))
        guard info.code == 0, let data = info.data else {
            throw APIError.server(code: info.code, message: info.message)
        }
        try check(try await APIClient.shared.send(EditFavoriteFolderEndpoint(
            folderID: id, title: title, isPrivate: isPrivate,
            intro: data.intro ?? "", cover: data.cover ?? "", csrf: try await csrf())))
        post(FavoriteChange(edited: .init(id: id, title: title, isPrivate: isPrivate)))
    }

    public static func deleteFolder(_ id: Int64) async throws {
        try check(try await APIClient.shared.send(DeleteFavoriteFolderEndpoint(folderID: id, csrf: try await csrf())))
        post(FavoriteChange(deleted: id))
    }

    public static func move(_ resource: String, from: Int64, to: Int64, mid: Int64) async throws {
        try check(try await APIClient.shared.send(
            MoveFavoriteEndpoint(resource: resource, from: from, to: to, mid: mid, csrf: try await csrf())))
        post(FavoriteChange(aid: resource.split(separator: ":").first.flatMap { Int64($0) }, added: [to], removed: [from]))
    }

    static func csrf() async throws -> String { try await AuthService.shared.authenticatedCSRFToken() }

    private static func check(_ response: LibraryActionResponse) throws {
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
    }

    private static func post(_ change: FavoriteChange) {
        NotificationCenter.default.post(name: didChange, object: nil, userInfo: ["change": change])
    }
}

/// 一次收藏改动的内容，放在 `didChange` 的 userInfo["change"] 里。
public struct FavoriteChange: Sendable {
    public struct Edit: Sendable { public let id: Int64; public let title: String; public let isPrivate: Bool }
    public var aid: Int64? = nil
    /// 内容有变化的收藏夹。
    public var added: [Int64] = []
    public var removed: [Int64] = []
    public var created: FavoriteFolder? = nil
    public var edited: Edit? = nil
    public var deleted: Int64? = nil
}

public extension Array where Element == FavoriteFolder {
    /// 把改动直接套在本地列表上：刚改完就重取，服务器给的数量还是旧的。
    /// 内容进了本地没有的收藏夹时返回 nil，调用方自己重取。
    func applying(_ change: FavoriteChange) -> [FavoriteFolder]? {
        var folders = self
        // 和服务器的顺序一致：新建的排在默认收藏夹后面。
        if let new = change.created, !folders.contains(where: { $0.id == new.id }) {
            folders.insert(new, at: Swift.min(1, folders.count))
        }
        guard change.added.allSatisfy({ id in folders.contains { $0.id == id } }) else { return nil }
        if let deleted = change.deleted { folders.removeAll { $0.id == deleted } }
        return folders.map { folder in
            var folder = folder
            if change.added.contains(folder.id) { folder.mediaCount += 1 }
            if change.removed.contains(folder.id) { folder.mediaCount = Swift.max(0, folder.mediaCount - 1) }
            if let edit = change.edited, edit.id == folder.id {
                folder.title = edit.title
                folder.attr = ((folder.attr ?? 0) & ~1) | (edit.isPrivate ? 1 : 0)
            }
            return folder
        }
    }
}

// MARK: - 选择收藏夹

/// 「收藏到」面板的数据：勾选哪些收藏夹、现场新建、确定时只提交改动。
@MainActor
public final class FavoritePickerModel: ObservableObject {
    @Published public private(set) var folders: [FavoriteFolder] = []
    @Published public private(set) var selected: Set<Int64> = []
    @Published public private(set) var isLoading = true
    @Published public private(set) var isSaving = false
    @Published public var errorMessage: String?

    public let bvid: String
    private let mid: Int64
    private var aid: Int64?
    private var original: Set<Int64> = []

    public init(bvid: String, aid: Int64? = nil, mid: Int64) {
        self.bvid = bvid
        self.aid = aid
        self.mid = mid
    }

    public var hasChanges: Bool { selected != original }
    public var wasFavorited: Bool { !original.isEmpty }
    public var isFavorited: Bool { !selected.isEmpty }

    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let id: Int64
            if let aid { id = aid } else { id = try await FavoriteService.aid(bvid: bvid); aid = id }
            folders = try await FavoriteService.folders(mid: mid, rid: id)
            original = Set(folders.filter { $0.favState == 1 }.map(\.id))
            selected = original
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func toggle(_ id: Int64) {
        if selected.remove(id) == nil { selected.insert(id) }
    }

    /// 新建并勾上；返回是否成功。
    public func create(title: String, isPrivate: Bool) async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            let folder = try await FavoriteService.createFolder(title: title, isPrivate: isPrivate)
            folders.insert(folder, at: min(1, folders.count))
            selected.insert(folder.id)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func commit() async -> Bool {
        guard hasChanges, let aid else { return true }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await FavoriteService.update(aid: aid, add: Array(selected.subtracting(original)),
                                             remove: Array(original.subtracting(selected)))
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
