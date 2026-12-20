// swift-tools-version: 6.1
import PackageDescription

/// 与界面无关的共享层：哔哩哔哩接口、登录与凭据、WBI 签名、弹幕 / 直播协议解析、格式化。
/// macOS 与（将来的）iOS / iPadOS 版共用同一份。
let package = Package(
    name: "SwiftliliKit",
    platforms: [.macOS(.v12), .iOS(.v15), .tvOS(.v17)],
    products: [
        .library(name: "SwiftliliKit", targets: ["SwiftliliKit"])
    ],
    targets: [
        .target(name: "SwiftliliKit"),
        .testTarget(name: "SwiftliliKitTests", dependencies: ["SwiftliliKit"])
    ]
)
