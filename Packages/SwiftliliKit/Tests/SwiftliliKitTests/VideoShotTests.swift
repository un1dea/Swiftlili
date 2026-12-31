import XCTest
@testable import SwiftliliKit

final class VideoShotTests: XCTestCase {
    private func shot(width: Int, height: Int) throws -> VideoShot {
        let json = #"{"img_x_len":10,"img_y_len":10,"img_x_size":\#(width),"img_y_size":\#(height),"image":["//a.jpg"],"index":[0,0,5]}"#
        return try JSONDecoder().decode(VideoShot.self, from: Data(json.utf8))
    }

    func testCellSizeFollowsDeclaredShape() throws {
        XCTAssertEqual(try shot(width: 160, height: 90).cellPixelSize(sheetWidth: 1600, sheetHeight: 450), CGSize(width: 160, height: 90))
    }

    /// 老稿件（如部分番剧）的单格尺寸是 0。
    func testCellSizeFallsBackToGrid() throws {
        XCTAssertEqual(try shot(width: 0, height: 0).cellPixelSize(sheetWidth: 2560, sheetHeight: 1440), CGSize(width: 256, height: 144))
    }
}
