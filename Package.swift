// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LeoSnip",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "LeoSnip",
            path: "Sources/LeoSnip",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
