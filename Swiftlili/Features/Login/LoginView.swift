import CoreImage.CIFilterBuiltins
import SwiftUI

struct LoginView: View {
    @StateObject private var viewModel = LoginViewModel()
    let onSuccess: (AuthenticatedUser) -> Void

    var body: some View {
        VStack(spacing: 18) {
            Text("扫码登录").font(.title2.weight(.semibold))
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
        .padding(32).frame(width: 360, height: 360)
        .onAppear { viewModel.start(onSuccess: onSuccess) }
        .onDisappear { viewModel.stop() }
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
