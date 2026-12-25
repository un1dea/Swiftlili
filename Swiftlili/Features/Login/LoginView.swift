import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftliliKit

struct LoginView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case qr = "扫码登录", sms = "短信登录"
        var id: String { rawValue }
    }

    @StateObject private var viewModel = LoginViewModel()
    @StateObject private var sms = SMSLoginViewModel()
    @State private var mode: Mode = .qr
    /// 隐藏入口：按住 ⌥ 点标题。
    @State private var showsCookie = false
    @State private var sessdata = ""
    @State private var biliJct = ""
    @State private var dedeUserID = ""
    @State private var cookieError: String?
    @State private var cookieBusy = false
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    let onSuccess: (AuthenticatedUser) -> Void

    private enum Field { case phone, code, sessdata, biliJct, dedeUserID }

    var body: some View {
        VStack(spacing: 0) {
            if sms.captcha == nil {
            VStack(spacing: 4) {
                Text("登录哔哩哔哩").font(.title2.weight(.semibold))
                    .onTapGesture { if NSEvent.modifierFlags.contains(.option) { setCookieMode(true) } }
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 28)

            if !showsCookie {
            FullWidthSegmented(
                options: Mode.allCases.map { ($0.rawValue, $0) },
                selection: $mode)
                .frame(maxWidth: .infinity)
            .padding(.horizontal, 32).padding(.top, 20)
            }
            }

            Group {
                if showsCookie {
                    cookieBody
                } else {
                    switch mode {
                    case .qr: qrBody
                    case .sms: smsBody
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)

            HStack {
                Button("取消") { cancel() }.buttonStyle(.pill).keyboardShortcut(.cancelAction)
                if showsCookie {
                    Button("返回") { setCookieMode(false) }.buttonStyle(.pill).disabled(cookieBusy)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 380, height: 520)
        .onAppear { viewModel.start(onSuccess: onSuccess) }
        .onDisappear { viewModel.stop(); sms.stop() }
        .onChange(of: mode) { value in
            if value == .qr { viewModel.start(onSuccess: onSuccess) } else { viewModel.stop(); focus = .phone }
        }
    }

    private var subtitle: String {
        if showsCookie { return "使用浏览器中的 Cookie 登录" }
        if sms.captcha != nil { return "完成安全验证后，将向你的手机发送验证码" }
        return mode == .qr ? "使用哔哩哔哩 App 扫描二维码" : "未注册的手机号验证后将自动创建账号"
    }

    private func cancel() {
        if sms.captcha != nil { sms.captchaFinished(nil) } else { onCancel() }
    }

    private func onCancel() {
        // 登录窗口是 sheet：交给 AppState 关闭，这里只发通知。
        NotificationCenter.default.post(name: .loginSheetCancelled, object: nil)
    }

    // MARK: Cookie

    private var cookieBody: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                cookieRow("SESSDATA") {
                    SecureField("必填", text: $sessdata)
                        .focused($focus, equals: .sessdata).onSubmit { focus = .biliJct }
                }
                Divider()
                cookieRow("bili_jct") {
                    SecureField("点赞、发弹幕需要", text: $biliJct)
                        .focused($focus, equals: .biliJct).onSubmit { focus = .dedeUserID }
                }
                Divider()
                cookieRow("DedeUserID") {
                    TextField("选填", text: $dedeUserID)
                        .focused($focus, equals: .dedeUserID).onSubmit { loginWithCookie() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))

            Button {
                loginWithCookie()
            } label: {
                HStack(spacing: 6) {
                    if cookieBusy { ProgressView().controlSize(.small) }
                    Text("登录")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.pillProminent).controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(cookieBusy || sessdata.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let cookieError {
                Text(cookieError).font(.callout).foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            Text("Cookie 等同于账号登录权限，请勿分享给他人。")
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.top, 28)
    }

    private func cookieRow<Content: View>(_ name: String, @ViewBuilder field: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.callout).foregroundStyle(.secondary)
                .frame(width: 88, alignment: .leading)
            field().textFieldStyle(.plain).accessibilityLabel(name)
        }
        .padding(.horizontal, 12).frame(height: 40)
    }

    private func setCookieMode(_ on: Bool) {
        guard sms.captcha == nil else { return }
        showsCookie = on
        clearCookieFields()
        cookieError = nil
        if on {
            viewModel.stop()
            DispatchQueue.main.async { focus = .sessdata }
        } else if mode == .qr {
            viewModel.start(onSuccess: onSuccess)
        }
    }

    private func clearCookieFields() {
        sessdata = ""; biliJct = ""; dedeUserID = ""
    }

    private func loginWithCookie() {
        let session = sessdata.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookieBusy, !session.isEmpty else { return }
        // SESSDATA 框里直接贴整段 Cookie 也认；另外两个框有值时以框里的为准。
        var text = session.contains("=") ? session : "SESSDATA=" + session
        for (name, value) in [("bili_jct", biliJct), ("DedeUserID", dedeUserID)] {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { text += ";\(name)=\(value)" }
        }
        cookieBusy = true
        cookieError = nil
        Task { @MainActor in
            defer { cookieBusy = false }
            do {
                let user = try await AuthService.shared.loginWithCookies(text)
                clearCookieFields()
                onSuccess(user)
            } catch {
                cookieError = error.localizedDescription
            }
        }
    }

    // MARK: 扫码

    private var qrBody: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white)
                if let content = viewModel.qrContent, let image = qrImage(content) {
                    Image(nsImage: image).interpolation(.none).resizable().padding(14)
                        .opacity(isQRDimmed ? 0.12 : 1)
                } else {
                    ProgressView()
                }
                if isQRDimmed {
                    Button(isExpired ? "刷新二维码" : "重试") { viewModel.start(onSuccess: onSuccess) }
                        .buttonStyle(.pillProminent).controlSize(.large)
                }
            }
            .frame(width: 200, height: 200)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            Label(viewModel.state.message, systemImage: statusSymbol)
                .font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var isExpired: Bool { if case .expired = viewModel.state { true } else { false } }
    private var isQRDimmed: Bool {
        if case .expired = viewModel.state { return true }
        if case .failure = viewModel.state { return true }
        return false
    }
    private var statusSymbol: String {
        switch viewModel.state {
        case .scanned, .success: "checkmark.circle.fill"
        case .expired, .failure: "exclamationmark.circle"
        default: "qrcode.viewfinder"
        }
    }

    // MARK: 短信

    @ViewBuilder private var smsBody: some View {
        if let captcha = sms.captcha {
            GeetestView(captcha: captcha) { sms.captchaFinished($0) }
        } else {
            VStack(spacing: 16) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(SMSLoginViewModel.countryCodes, id: \.code) { item in
                                Button {
                                    sms.cid = item.code
                                } label: {
                                    if sms.cid == item.code {
                                        Label("\(item.name)  +\(item.code)", systemImage: "checkmark")
                                    } else {
                                        Text("\(item.name)  +\(item.code)")
                                    }
                                }
                            }
                        } label: {
                            Text("+\(sms.cid)").monospacedDigit()
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel("国家或地区区号")
                        Divider().frame(height: 16)
                        TextField("手机号", text: $sms.phone)
                            .textFieldStyle(.plain).focused($focus, equals: .phone)
                            .onSubmit { focus = .code }
                            .onChange(of: sms.phone) { sms.phone = String($0.filter(\.isNumber).prefix(15)) }
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                    Divider()
                    HStack(spacing: 8) {
                        TextField("验证码", text: $sms.code)
                            .textFieldStyle(.plain).focused($focus, equals: .code)
                            .onSubmit { if sms.canLogin { sms.login(onSuccess: onSuccess) } }
                            .onChange(of: sms.code) { sms.code = String($0.filter(\.isNumber).prefix(6)) }
                        Button(sms.countdown > 0 ? "\(sms.countdown) 秒后重发" : "获取验证码") { sms.requestCode() }
                            .buttonStyle(.plain).disabled(!sms.canRequestCode)
                            .foregroundStyle(sms.canRequestCode ? Color.glassHighlightText : Color.secondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))

                Button {
                    sms.login(onSuccess: onSuccess)
                } label: {
                    HStack(spacing: 6) {
                        if sms.isBusy { ProgressView().controlSize(.small) }
                        Text("登录 / 注册")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.pillProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!sms.canLogin)

                Text(sms.message ?? " ")
                    .font(.callout).foregroundStyle(sms.messageIsError ? Color.red : .secondary)
                    .multilineTextAlignment(.center).lineLimit(2).frame(minHeight: 36, alignment: .top)
                Spacer(minLength: 0)
            }
            .padding(.top, 28)
        }
    }

    private func qrImage(_ content: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

extension Notification.Name { static let loginSheetCancelled = Notification.Name("SwiftliliLoginSheetCancelled") }
