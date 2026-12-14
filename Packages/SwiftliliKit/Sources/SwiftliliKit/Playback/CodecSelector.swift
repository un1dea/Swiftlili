import Foundation
import SwiftliliKit

public enum CodecSelector {
    public static func video(from streams: [DASHStream], quality: Int) -> DASHStream? {
        let availableQuality = streams
            .map(\.id)
            .filter { $0 <= quality }
            .max()
        guard let availableQuality else { return nil }
        let candidates = streams.filter { $0.id == availableQuality }
        return candidates.sorted {
            let left = codecRank($0), right = codecRank($1)
            return left == right ? $0.bandwidth > $1.bandwidth : left < right
        }.first
    }

    public static func audio(from streams: [DASHStream]) -> DASHStream? {
        streams.max(by: { $0.bandwidth < $1.bandwidth })
    }

    private static func codecRank(_ stream: DASHStream) -> Int {
        if stream.codecid == 7 || stream.codecs.lowercased().hasPrefix("avc") { return 0 }
        if stream.codecid == 12 || stream.codecs.lowercased().hasPrefix("hev") { return 1 }
        return 2
    }
}
