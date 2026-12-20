import XCTest
@testable import SwiftliliKit

final class DynamicLiveTests: XCTestCase {
    private func item(major: [String: Any]) throws -> DynamicItem {
        let json: [String: Any] = [
            "id_str": "123", "type": "DYNAMIC_TYPE_LIVE_RCMD",
            "modules": ["module_author": ["mid": 1, "name": "主播", "face": "", "pub_time": ""],
                        "module_dynamic": ["major": major]]
        ]
        return try JSONDecoder().decode(DynamicItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testLiveRecommendationDecodesEmbeddedJSON() throws {
        let content = #"{"live_play_info":{"room_id":7282964,"title":"直播标题","cover":"https://example.com/cover.jpg","area_name":"游戏","live_status":1,"watched_show":{"text_large":"718人看过"}}}"#
        let live = try XCTUnwrap(item(major: ["type": "MAJOR_TYPE_LIVE_RCMD", "live_rcmd": ["content": content]]).modules.moduleDynamic.major?.liveRecommendation?.live)
        XCTAssertEqual(live.roomID, 7282964)
        XCTAssertEqual(live.title, "直播标题")
        XCTAssertEqual(live.area, "游戏")
        XCTAssertEqual(live.viewers, "718人看过")
        XCTAssertEqual(live.status, 1)
    }

    func testSharedLiveHandlesStringIDAndEndedStatus() throws {
        let live = try XCTUnwrap(item(major: ["type": "MAJOR_TYPE_LIVE", "live": ["id": "42", "title": "分享直播", "desc_first": "游戏", "desc_second": "100人看过", "live_state": 0]]).modules.moduleDynamic.major?.live)
        XCTAssertEqual(live.roomID, 42)
        XCTAssertEqual(live.viewers, "100人看过")
        XCTAssertEqual(live.status, 0)
    }

    func testMalformedLiveDoesNotDiscardDynamic() throws {
        for raw in ["not JSON", "[]"] {
            let major = try XCTUnwrap(item(major: ["type": "MAJOR_TYPE_LIVE_RCMD", "live_rcmd": ["content": raw]]).modules.moduleDynamic.major)
            XCTAssertEqual(major.type, "MAJOR_TYPE_LIVE_RCMD")
            XCTAssertNil(major.liveRecommendation?.live)
        }
        let major = try XCTUnwrap(item(major: ["type": "MAJOR_TYPE_LIVE_RCMD", "live_rcmd": 7]).modules.moduleDynamic.major)
        XCTAssertNil(major.liveRecommendation)
    }
}
