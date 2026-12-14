// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Swiftlili",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "Swiftlili", targets: ["Swiftlili"])
    ],
    dependencies: [
        .package(url: "https://github.com/qyz777/DanmakuKit.git", from: "1.6.0"),
        .package(path: "Packages/SwiftliliKit")
    ],
    targets: [
        .executableTarget(
            name: "Swiftlili",
            dependencies: ["DanmakuKit", "SwiftliliKit"],
            path: "Swiftlili"
        )
    ]
)
