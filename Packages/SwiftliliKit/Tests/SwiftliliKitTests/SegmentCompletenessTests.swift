import Testing
@testable import SwiftliliKit

/// 分片数据不完整时要换节点：有的节点照常回 206，传到一半就结束。
struct SegmentCompletenessTests {
    private func whole(_ received: Int, _ range: String?, status: Int = 206, contentRange: String? = nil, length: Int = -1) -> Bool {
        LocalHLSBridge.isWhole(received, range: range, head: (status, contentRange, length))
    }

    @Test func detectsTruncatedSegments() {
        #expect(whole(100, "bytes=0-99", contentRange: "bytes 0-99/500", length: 100))
        #expect(!whole(40, "bytes=0-99", contentRange: "bytes 0-99/500", length: 100))
        // 长度也写短了，或者没写长度：按请求的范围判断。
        #expect(!whole(40, "bytes=0-99", contentRange: "bytes 0-39/500", length: 40))
        #expect(!whole(40, "bytes=0-99"))
        // 请求超出文件末尾，只能给到末尾。
        #expect(whole(40, "bytes=460-559", contentRange: "bytes 460-499/500", length: 40))
        // 整个文件、没写结尾的范围：只看声明的长度。
        #expect(whole(500, nil, status: 200, length: 500))
        #expect(whole(40, "bytes=460-", contentRange: "bytes 460-499/500", length: 40))
        #expect(!LocalHLSBridge.isWhole(0, range: nil, head: nil))
    }
}
