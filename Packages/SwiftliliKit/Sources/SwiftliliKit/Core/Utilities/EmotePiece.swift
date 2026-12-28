import Foundation

/// 把带占位文本（`[doge]`）的正文拆成文字和表情。不认识的方括号原样留在文字里。
public enum EmotePiece: Sendable {
    case text(String)
    case emote(key: String, Comment.Content.Emote)

    public static func split(_ message: String, emotes: [String: Comment.Content.Emote]) -> [EmotePiece] {
        guard !emotes.isEmpty else { return [.text(message)] }
        var pieces: [EmotePiece] = [], pending = "", rest = message[...]
        while let open = rest.firstIndex(of: "[") {
            pending += rest[..<open]
            rest = rest[open...]
            if let close = rest.firstIndex(of: "]"), let emote = emotes[String(rest[...close])] {
                if !pending.isEmpty { pieces.append(.text(pending)); pending = "" }
                pieces.append(.emote(key: String(rest[...close]), emote))
                rest = rest[rest.index(after: close)...]
            } else {
                pending += "["
                rest = rest.dropFirst()
            }
        }
        pending += rest
        if !pending.isEmpty { pieces.append(.text(pending)) }
        return pieces
    }
}
