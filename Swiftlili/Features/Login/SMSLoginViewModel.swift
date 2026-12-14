import Foundation
import SwiftliliKit

@MainActor
final class SMSLoginViewModel: ObservableObject {
    static let countryCodes: [(code: String, name: String)] = [
        ("86", "中国大陆"), ("852", "中国香港"), ("853", "中国澳门"), ("886", "中国台湾"),
        ("1", "美国/加拿大"), ("81", "日本"), ("82", "韩国"), ("65", "新加坡"), ("44", "英国"), ("61", "澳大利亚")
    ]

    @Published var cid = "86"
    @Published var phone = ""
    @Published var code = ""
    /// 非 nil 时显示极验验证页。
    @Published var captcha: LoginCaptchaPayload?
    @Published var isBusy = false
    @Published var countdown = 0
    @Published var message: String?
    @Published var messageIsError = false

    private var captchaKey: String?
    private var timer: Task<Void, Never>?

    var canRequestCode: Bool { phone.count >= 5 && countdown == 0 && !isBusy }
    var canLogin: Bool { captchaKey != nil && code.count >= 4 && !isBusy }

    func requestCode() {
        message = nil; messageIsError = false; isBusy = true
        Task {
            defer { isBusy = false }
            do { captcha = try await AuthService.shared.loginCaptcha() }
            catch { fail(error) }
        }
    }

    func captchaFinished(_ result: GeetestResult?) {
        captcha = nil
        guard let result else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                captchaKey = try await AuthService.shared.sendSMS(cid: cid, tel: phone, captcha: result)
                message = "验证码已发送，请查看短信"; messageIsError = false
                startCountdown()
            } catch { fail(error) }
        }
    }

    func login(onSuccess: @escaping (AuthenticatedUser) -> Void) {
        guard let key = captchaKey else { return }
        message = nil; messageIsError = false; isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let user = try await AuthService.shared.loginWithSMS(cid: cid, tel: phone, code: code, captchaKey: key)
                onSuccess(user)
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) { message = error.localizedDescription; messageIsError = true }

    private func startCountdown() {
        timer?.cancel()
        countdown = 60
        timer = Task {
            while countdown > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                countdown -= 1
            }
        }
    }

    func stop() { timer?.cancel() }
}
