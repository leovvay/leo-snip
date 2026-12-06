// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OCRHotkey",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "OCRHotkey",
            path: "Sources/OCRHotkey",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
