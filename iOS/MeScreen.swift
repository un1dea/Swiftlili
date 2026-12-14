import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftliliKit

struct MeScreen: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        Group {
            if let user = session.user {
                ProfileView(user: user)
            } else if session.isRestoring {
                ProgressView()
            } else {
                LoginScreen()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct ProfileView: View {
    let user: AuthenticatedUser
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        List {
            HStack(spacing: 14) {
                AsyncImage(url: user.avatarURL) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.2) }
                    .frame(width: 64, height: 64).clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.name).font(.title3.weight(.semibold))
                    Text(user.vipTitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            Section {
                Button("退出登录", role: .destructive) { session.logOut() }
            }
        }
    }
}

/// 登录：短信验证码（手机本机就能完成）+ 扫码（给 iPad 用另一台手机扫）。
private struct LoginScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sms = "短信登录", qr = "扫码登录"
        var id: String { rawValue }
    }

    @EnvironmentObject private var session: SessionModel
    @StateObject private var sms = SMSLoginViewModel()
    @StateObject private var qr = LoginViewModel()
    @State private var mode: Mode = .sms
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("登录哔哩哔哩").font(.title2.weight(.semibold)).padding(.top, 24)
                // 扫码要用"另一台设备"的哔哩哔哩 App 扫：手机本机用不上，只在 iPad 上提供。
                if sizeClass == .regular {
                    BiliSegmentedPicker(items: Mode.allCases, title: \.rawValue, selection: $mode)
                        .frame(height: 32)
                }
                switch mode {
                case .sms: smsForm
                case .qr: qrCode
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { dismissKeyboard() }
        .onChange(of: mode) { value in
            if value == .qr { qr.start { session.user = $0 } } else { qr.stop() }
        }
        .onDisappear { qr.stop(); sms.stop() }
        .sheet(isPresented: Binding(get: { sms.captcha != nil }, set: { if !$0 { sms.captchaFinished(nil) } })) {
            if let captcha = sms.captcha {
                NavigationStack {
                    GeetestView(captcha: captcha) { sms.captchaFinished($0) }
                        .navigationTitle("安全验证")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { sms.captchaFinished(nil) } } }
                }
                .presentationDetents([.large])
            }
        }
    }

    private var smsForm: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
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
                    Divider().frame(height: 18)
                    TextField("手机号", text: $sms.phone)
                        .keyboardType(.numberPad).textContentType(.telephoneNumber)
                        .onChange(of: sms.phone) { sms.phone = String($0.filter(\.isNumber).prefix(15)) }
                }
                .padding(.horizontal, 14).frame(height: 48)
                Divider()
                HStack(spacing: 10) {
                    TextField("验证码", text: $sms.code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .onChange(of: sms.code) { sms.code = String($0.filter(\.isNumber).prefix(6)) }
                    Button(sms.countdown > 0 ? "\(sms.countdown) 秒后重发" : "获取验证码") { sms.requestCode() }
                        .disabled(!sms.canRequestCode).monospacedDigit()
                }
                .padding(.horizontal, 14).frame(height: 48)
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                sms.login { session.user = $0 }
            } label: {
                HStack(spacing: 6) {
                    if sms.isBusy { ProgressView().tint(.white) }
                    Text("登录 / 注册").frame(maxWidth: .infinity)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!sms.canLogin)

            Text(sms.message ?? " ")
                .font(.callout).foregroundStyle(sms.messageIsError ? Color.red : .secondary)
                .multilineTextAlignment(.center)
            Text("未注册的手机号验证后将自动创建账号").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var qrCode: some View {
        VStack(spacing: 14) {
            Group {
                if let content = qr.qrContent, let image = qrImage(content) {
                    Image(uiImage: image).interpolation(.none).resizable().padding(14).background(Color.white)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            Text(qr.state.message).font(.callout).foregroundStyle(.secondary)
            switch qr.state {
            case .expired, .failure:
                Button("刷新二维码") { qr.start { session.user = $0 } }.buttonStyle(.borderedProminent)
            default: EmptyView()
            }
        }
        .onAppear { if qr.qrContent == nil { qr.start { session.user = $0 } } }
    }

    private func qrImage(_ content: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
