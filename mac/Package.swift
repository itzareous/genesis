// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Genesis",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Genesis",
            path: "Sources/Genesis",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
