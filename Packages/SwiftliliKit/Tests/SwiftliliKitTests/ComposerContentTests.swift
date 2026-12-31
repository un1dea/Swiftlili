import XCTest
@testable import SwiftliliKit

final class ComposerContentTests: XCTestCase {
    func testSplitsMentionsAndEmotes() {
        let content = ComposedContent(text: "  你好 @小明同学 @小明 [doge]走吧 ",
                                      mentions: ["小明": 1, "小明同学": 2], emotes: ["[doge]"])
        XCTAssertEqual(content.nodes, [
            .text("你好 "), .mention("@小明同学 ", 2), .mention("@小明 ", 1), .emote("[doge]"), .text("走吧")
        ])
    }

    /// 插入后又改掉了名字：不再 @ 到人。
    func testDropsEditedMention() {
        let content = ComposedContent(text: "@小明明 在吗", mentions: ["小明": 1])
        XCTAssertTrue(content.mentions.isEmpty)
        XCTAssertEqual(content.nodes, [.text("@小明明 在吗")])
    }

    func testMentionAtEnd() {
        XCTAssertEqual(ComposedContent(text: "看看 @小明 ", mentions: ["小明": 1]).nodes,
                       [.text("看看 "), .mention("@小明 ", 1)])
    }
}
