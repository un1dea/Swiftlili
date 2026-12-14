import CoreImage.CIFilterBuiltins
import SwiftUI

struct LoginView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case qr = "扫码登录", sms = "短信登录"
        var id: String { rawValue }
    }

    @StateObject private var viewModel = LoginViewModel()
    @StateObject private var sms = SMSLoginViewModel()
    @State private var mode: Mode = .qr
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    let onSuccess: (AuthenticatedUser) -> Void

    private enum Field { case phone, code }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("登录哔哩哔哩").font(.title2.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 28)

            Picker("登录方式", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
            .padding(.horizontal, 32).padding(.top, 20)
            .disabled(sms.captcha != nil)

            Group {
                switch mode {
                case .qr: qrBody
                case .sms: smsBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)

            HStack {
                Button("取消") { cancel() }.keyboardShortcut(.cancelAction)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 380, height: 440)
        .onAppear { viewModel.start(onSuccess: onSuccess) }
        .onDisappear { viewModel.stop(); sms.stop() }
        .onChange(of: mode) { value in
            if value == .qr { viewModel.start(onSuccess: onSuccess) } else { viewModel.stop(); focus = .phone }
        }
    }

    private var subtitle: String {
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
                        .buttonStyle(.borderedProminent).controlSize(.large)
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
                .padding(.top, 12)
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
                            .buttonStyle(.link).disabled(!sms.canRequestCode)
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
                .buttonStyle(.borderedProminent).controlSize(.large)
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
