import Foundation

public enum Formatters {
    public static func count(_ value: Int) -> String {
        // 306.0万 → 306万、7.0万 → 7万；100 以上不带小数（卡片里空间紧，小数位没有信息量）。
        func compact(_ v: Double, _ unit: String) -> String {
            let text = v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + unit
        }
        if value >= 100_000_000 { return compact(Double(value) / 100_000_000, "亿") }
        if value >= 10_000 { return compact(Double(value) / 10_000, "万") }
        return String(value)
    }

    public static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds % 3600 / 60, remaining = seconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, remaining) : String(format: "%02d:%02d", minutes, remaining)
    }

    /// 搜索接口返回的时长不补零（"7:6"、"33:1"），统一成 "07:06"、"33:01"。
    public static func normalizedDuration(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let parts = raw.split(separator: ":").map(String.init)
        guard parts.allSatisfy({ Int($0) != nil }) else { return raw }
        return parts.enumerated().map { index, part in
            part.count < 2 && (index > 0 || parts.count == 2) ? String(repeating: "0", count: 2 - part.count) + part : part
        }.joined(separator: ":")
    }

    public static func relativeDate(_ timestamp: Int?) -> String {
        guard let timestamp else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(timestamp)), relativeTo: Date())
    }

    public static func plainTitle(_ value: String) -> String {
        value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

