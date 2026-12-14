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
    let onSuccess: (AuthenticatedUser) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)

            switch mode {
            case .qr: qrBody
            case .sms: smsBody
            }
        }
        .padding(32).frame(width: 360, height: 400)
        .onAppear { viewModel.start(onSuccess: onSuccess) }
        .onDisappear { viewModel.stop(); sms.stop() }
        .onChange(of: mode) { value in
            if value == .qr { viewModel.start(onSuccess: onSuccess) } else { viewModel.stop() }
        }
    }

    // MARK: 扫码

    private var qrBody: some View {
        VStack(spacing: 18) {
            Group {
                if let content = viewModel.qrContent, let image = qrImage(content) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 220, height: 220)
                } else {
                    ProgressView().frame(width: 220, height: 220)
                }
            }
            Text(viewModel.state.message).foregroundStyle(.secondary)
            if case .expired = viewModel.state {
                Button("刷新二维码") { viewModel.start(onSuccess: onSuccess) }.buttonStyle(.borderedProminent)
            } else if case .failure = viewModel.state {
                Button("重试") { viewModel.start(onSuccess: onSuccess) }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: 短信

    @ViewBuilder private var smsBody: some View {
        if let captcha = sms.captcha {
            VStack(spacing: 10) {
                Text("请完成安全验证").foregroundStyle(.secondary)
                GeetestView(captcha: captcha) { sms.captchaFinished($0) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button("取消") { sms.captchaFinished(nil) }
            }
        } else {
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    Picker("", selection: $sms.cid) {
                        ForEach(SMSLoginViewModel.countryCodes, id: \.code) { Text("+\($0.code)  \($0.name)").tag($0.code) }
                    }
                    .labelsHidden().frame(width: 84)
                    TextField("请输入手机号", text: $sms.phone)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 8) {
                    TextField("请输入验证码", text: $sms.code)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if sms.canLogin { sms.login(onSuccess: onSuccess) } }
                    Button(sms.countdown > 0 ? "\(sms.countdown)s 后重发" : "获取验证码") { sms.requestCode() }
                        .disabled(!sms.canRequestCode)
                }
                Button {
                    sms.login(onSuccess: onSuccess)
                } label: {
                    Text("登录 / 注册").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!sms.canLogin)

                Text(sms.message ?? " ").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.top, 24)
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
