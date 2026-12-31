import SwiftUI

/// 定时关闭：到点暂停播放，或播完本集停下。只在本次运行里有效。
@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()
    static let didFire = Notification.Name("SleepTimerDidFire")

    enum Option: Hashable {
        case off, endOfItem
        case minutes(Int)
    }
    static let minuteChoices = [15, 30, 60]

    @Published private(set) var option = Option.off
    @Published private(set) var deadline: Date?
    private var work: DispatchWorkItem?

    func select(_ option: Option) {
        work?.cancel(); work = nil
        deadline = nil
        self.option = option
        guard case .minutes(let minutes) = option else { return }
        var seconds = Double(minutes) * 60
        #if DEBUG
        // 调试：`-debugSleepSeconds 8` 让定时几秒后就到点。
        let override = UserDefaults.standard.double(forKey: "debugSleepSeconds")
        if override > 0 { seconds = override }
        #endif
        deadline = Date().addingTimeInterval(seconds)
        let item = DispatchWorkItem { MainActor.assumeIsolated { SleepTimer.shared.fire() } }
        work = item
        // 按挂钟时间算：App 被挂起过也不会顺延。
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: item)
    }

    private func fire() {
        select(.off)
        NotificationCenter.default.post(name: Self.didFire, object: nil)
    }
}

/// 定时关闭的菜单。`label` 按所在版面自己画，参数是当前要显示的剩余时间（没开是 nil）。
struct SleepTimerMenu<Content: View>: View {
    /// 直播没有「播完本集」。
    var isLive = false
    var onOpen: () -> Void = {}
    @ViewBuilder let label: (_ active: Bool) -> Content
    @ObservedObject private var timer = SleepTimer.shared

    var body: some View {
        Menu {
            Picker("定时关闭", selection: Binding(get: { timer.option }, set: { timer.select($0) })) {
                Text("不开启").tag(SleepTimer.Option.off)
                if !isLive { Text("播完本集").tag(SleepTimer.Option.endOfItem) }
                ForEach(SleepTimer.minuteChoices, id: \.self) { Text("\($0) 分钟后").tag(SleepTimer.Option.minutes($0)) }
            }
            if let deadline = timer.deadline {
                Section { Button { } label: { Text("将在 \(deadline.formatted(date: .omitted, time: .shortened)) 暂停") }.disabled(true) }
            }
        } label: {
            label(timer.option != .off)
        }
        .menuOrder(.fixed)
        .simultaneousGesture(TapGesture().onEnded(onOpen))
        .accessibilityLabel("定时关闭")
        .accessibilityValue(timer.option == .off ? "未开启" : "已开启")
    }
}
