import Foundation
import XCTest
@testable import SwiftliliKit

final class DynamicEmoteTests: XCTestCase {
    func testEmotesComeFromRichTextNodes() throws {
        let json = #"""
        {"text":"有用[doge]和[链接]","rich_text_nodes":[
          {"type":"RICH_TEXT_NODE_TYPE_TEXT","text":"有用"},
          {"type":"RICH_TEXT_NODE_TYPE_EMOJI","text":"[doge]","emoji":{"icon_url":"https://i0.hdslb.com/a.png","size":1,"text":"[doge]","type":1}}]}
        """#
        let desc = try JSONDecoder().decode(DynamicItem.Modules.Body.Description.self, from: Data(json.utf8))
        XCTAssertEqual(desc.emotes["[doge]"]?.url, "https://i0.hdslb.com/a.png")
        let pieces = EmotePiece.split(desc.text, emotes: desc.emotes).map { piece -> String in
            switch piece { case .text(let s): return "T:\(s)"; case .emote(let key, _): return "E:\(key)" }
        }
        XCTAssertEqual(pieces, ["T:有用", "E:[doge]", "T:和[链接]"])
    }

    func testPlainTextWithoutNodes() throws {
        let desc = try JSONDecoder().decode(DynamicItem.Modules.Body.Description.self, from: Data(#"{"text":"a[b"}"#.utf8))
        XCTAssertTrue(desc.emotes.isEmpty)
        XCTAssertEqual(EmotePiece.split("[x[doge]", emotes: ["[doge]": .init(url: "u", size: 1)]).count, 2)
    }
}
