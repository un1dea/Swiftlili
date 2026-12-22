// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Swiftlili",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "Swiftlili", targets: ["Swiftlili"])
    ],
    dependencies: [
        .package(path: "Packages/SwiftliliKit")
    ],
    targets: [
        .executableTarget(
            name: "Swiftlili",
            dependencies: ["SwiftliliKit"],
            path: "Swiftlili"
        )
    ]
)
