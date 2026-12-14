import SwiftUI
import SwiftliliKit

/// 发送弹幕的半屏面板：输入框（最多 100 字）、位置（滚动 / 顶部 / 底部）、颜色。
struct DanmakuComposer: View {
    @ObservedObject var danmaku: DanmakuSession
    @ObservedObject var playback: PlaybackState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var mode = 1
    @State private var color: UInt32 = 0xFFFFFF
    @State private var isSending = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    private let colors: [UInt32] = [0xFFFFFF, 0xFE0302, 0xFF7204, 0xFFAA02, 0xFFD302, 0x00CD00, 0x4EDDF4, 0x4266BE, 0xCC0273, 0x222222]
    private let modes: [(String, Int)] = [("滚动", 1), ("顶部", 5), ("底部", 4)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TextField("发一条友善的弹幕", text: $text)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .onChange(of: text) { if $0.count > 100 { text = String($0.prefix(100)) } }
                    .padding(.horizontal, 14).frame(height: 44)
                    .background(Color(.secondarySystemFill), in: Capsule())
                Button(action: send) {
                    Group {
                        if isSending { ProgressView().tint(.white) } else { Text("发送").fontWeight(.semibold) }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 44)
                    .background(Color("AccentColor").opacity(canSend ? 1 : 0.4), in: Capsule())
                }
                .disabled(!canSend)
            }

            HStack(spacing: 8) {
                ForEach(modes, id: \.1) { item in
                    Button { mode = item.1 } label: {
                        Text(item.0).font(.footnote.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(mode == item.1 ? Color("AccentColor") : Color(.secondarySystemFill), in: Capsule())
                            .foregroundStyle(mode == item.1 ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("\(text.count)/100").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(colors, id: \.self) { value in
                        Button { color = value } label: {
                            Circle().fill(Color(rgb: value))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                .overlay { if color == value { Circle().strokeBorder(Color("AccentColor"), lineWidth: 3).padding(-4) } }
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("颜色")
                    }
                }
            }

            if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
            Spacer(minLength: 0)
        }
        .padding(18)
        .presentationDetents([.height(230)])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
        .onDisappear { playback.isComposing = false }
    }

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending }

    private func send() {
        guard canSend else { return }
        isSending = true; errorText = nil
        let time = playback.currentTime
        Task {
            do {
                try await danmaku.send(text, color: color, mode: mode, at: time)
                isSending = false
                dismiss()
            } catch {
                isSending = false
                errorText = error.localizedDescription
            }
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
