// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Swiftlili",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "Swiftlili", targets: ["Swiftlili"])
    ],
    targets: [
        .executableTarget(
            name: "Swiftlili",
            path: "Swiftlili"
        )
    ]
)
