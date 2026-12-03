// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TextEnhancer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "TextEnhancer",
            path: "Sources/TextEnhancer"
        )
    ]
)
