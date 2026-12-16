import Foundation
import SwiftliliKit

@MainActor
public final class SMSLoginViewModel: ObservableObject {
    public static let countryCodes: [(code: String, name: String)] = [
        ("86", "中国大陆"), ("852", "中国香港"), ("853", "中国澳门"), ("886", "中国台湾"),
        ("1", "美国/加拿大"), ("81", "日本"), ("82", "韩国"), ("65", "新加坡"), ("44", "英国"), ("61", "澳大利亚")
    ]

    @Published public var cid = "86"
    @Published public var phone = ""
    @Published public var code = ""
    /// 非 nil 时显示极验验证页。
    @Published public var captcha: LoginCaptchaPayload?
    @Published public var isBusy = false
    @Published public var countdown = 0
    @Published public var message: String?
    @Published public var messageIsError = false
    /// 验证码已发出（用于分步界面从「手机号」切到「验证码」）。
    @Published public var codeSent = false

    private var captchaKey: String?
    private var timer: Task<Void, Never>?

    public init() {}

    public var canRequestCode: Bool { phone.count >= 5 && countdown == 0 && !isBusy }
    public var canLogin: Bool { captchaKey != nil && code.count >= 4 && !isBusy }

    public func requestCode() {
        message = nil; messageIsError = false; isBusy = true
        Task {
            defer { isBusy = false }
            do { captcha = try await AuthService.shared.loginCaptcha() }
            catch { fail(error) }
        }
    }

    public func captchaFinished(_ result: GeetestResult?) {
        captcha = nil
        guard let result else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                captchaKey = try await AuthService.shared.sendSMS(cid: cid, tel: phone, captcha: result)
                message = "验证码已发送，请查看短信"; messageIsError = false
                codeSent = true
                startCountdown()
            } catch { fail(error) }
        }
    }

    public func login(onSuccess: @escaping (AuthenticatedUser) -> Void) {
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

    /// 回到「输入手机号」一步：清掉验证码与提示，已发出的验证码作废（要重新获取）。
    public func backToPhone() {
        codeSent = false; code = ""; captchaKey = nil
        message = nil; messageIsError = false
    }

    public func stop() { timer?.cancel() }
}
