import Testing
@testable import SwiftliliKit

@Suite struct DefaultQualityTests {
    /// 4K 及以下记成选的那一档，HDR、杜比视界、8K、HDR Vivid 记成「最佳画质」。
    @Test(arguments: [(16, 16), (32, 32), (64, 64), (74, 74), (80, 80), (112, 116), (116, 116), (120, 120),
                      (125, 0), (126, 0), (127, 0), (129, 0), (0, 0)])
    func followsPickedQuality(picked: Int, saved: Int) {
        #expect(CodecSelector.defaultQuality(afterPicking: picked) == saved)
    }
}
