import Foundation
import Testing
@testable import SwiftliliKit

struct AppReleaseTests {
    private func release(_ version: String, _ body: String, suffixes: [String] = ["-macOS.dmg", "-iOS.ipa", "-tvOS.ipa"],
                         prerelease: Bool = false) -> [String: Any] {
        ["tag_name": "v" + version, "html_url": "https://example.com/r", "body": body, "draft": false, "prerelease": prerelease,
         "assets": suffixes.map { ["name": "Swiftlili-\(version)\($0)", "digest": "sha256:ABCD", "size": 12,
                                   "browser_download_url": "https://example.com/p"] as [String: Any] }]
    }

    private func found(_ releases: [[String: Any]], from current: String, on platform: AppRelease.Platform) throws -> AppRelease? {
        AppRelease.parse(try JSONSerialization.data(withJSONObject: releases), newerThan: current, platform: platform)
    }

    private let macOnly = "介绍，支持 macOS、iPhone、iPad、Apple TV。\n\n## BUG 修复\n\n- Mac 进入全屏时画面跳一下\n- 尝试修复部分 Mac 接外接 HDR 显示器时没有 HDR 选项\n\n## 下载\n\n- iOS 安装包"
    private let mixed = "## BUG 修复\n\n- 部分 Mac 无法播放 HDR\n- 自动换到其他线路（macOS、iOS、tvOS）\n\n## 下载"

    @Test func comparesVersionsNumerically() throws {
        let list = [release("2.9.0", "- 甲"), release("2.10.0", "- 甲")]
        #expect(try found(list, from: "2.9.1", on: .iOS)?.version == "2.10.0")
        #expect(try found(list, from: "2.8.0", on: .iOS)?.version == "2.10.0")
        #expect(try found(list, from: "2.10.0", on: .iOS) == nil)
    }

    @Test func ignoresPrereleasesAndMissingPackages() throws {
        #expect(try found([release("3.0.0", "- 甲", prerelease: true)], from: "2.0.0", on: .iOS) == nil)
        let list = [release("3.0.0", "- 甲", suffixes: ["-iOS.ipa"])]
        #expect(try found(list, from: "2.0.0", on: .tvOS) == nil)
        #expect(try found(list, from: "2.0.0", on: .iOS)?.digest == "abcd")
    }

    @Test func skipsReleasesAboutOtherPlatforms() throws {
        let list = [release("2.2.4", macOnly)]
        #expect(try found(list, from: "2.2.3", on: .mac)?.version == "2.2.4")
        #expect(try found(list, from: "2.2.3", on: .iOS) == nil)
        #expect(try found(list, from: "2.2.3", on: .tvOS) == nil)
    }

    /// 最新版只改了 Mac，中间那版有 iOS 的内容：iOS 提醒中间那版，已经是那版就不提醒。
    @Test func fallsBackToMissedRelease() throws {
        let list = [release("2.2.6", macOnly), release("2.2.5", mixed)]
        #expect(try found(list, from: "2.2.4", on: .iOS)?.version == "2.2.5")
        #expect(try found(list, from: "2.2.5", on: .iOS) == nil)
        #expect(try found(list, from: "2.2.4", on: .mac)?.version == "2.2.6")
    }

    @Test func remindsWhenNotesSayNothing() throws {
        #expect(try found([release("3.0.0", "")], from: "2.0.0", on: .tvOS) != nil)
        #expect(try found([release("3.0.0", "## 下载\n- x")], from: "2.0.0", on: .tvOS) != nil)
    }

    @Test func listsOnlyLinesForThisPlatform() throws {
        let body = """
        ## 新功能

        **直播（Mac / iOS）**
        - 可以发弹幕
        - 弹幕显示表情，iOS 另有面板

        **播放**
        - iOS 新增定时关闭；Mac 的提示改为提前 30 秒
        - 视频章节（三端）

        ## BUG 修复

        **通用**
        - 断网后自动恢复

        **macOS 12 等旧系统**

        修复了以下问题：
        - 遮罩异常

        **Apple TV**
        - 搜索页空白

        ## 下载
        """
        let release = try #require(try found([release("3.0.0", body)], from: "2.0.0", on: .mac))
        #expect(release.noteLines(for: .tvOS).map(\.text) == ["新功能", "播放", "视频章节（三端）", "BUG 修复", "通用", "断网后自动恢复", "Apple TV", "搜索页空白"])
        #expect(release.noteLines(for: .tvOS).map(\.kind) == [.heading, .group, .item, .heading, .group, .item, .group, .item])
        #expect(release.noteLines(for: .iOS).map(\.text) == ["新功能", "直播（Mac / iOS）", "可以发弹幕", "弹幕显示表情，iOS 另有面板", "播放",
                                                             "iOS 新增定时关闭；Mac 的提示改为提前 30 秒", "视频章节（三端）", "BUG 修复", "通用", "断网后自动恢复"])
        #expect(release.noteLines(for: .mac).map(\.text).suffix(3) == ["macOS 12 等旧系统", "修复了以下问题：", "遮罩异常"])
        #expect(release.noteLines(for: .mac).contains { $0.text == "弹幕显示表情，iOS 另有面板" })
    }
}
