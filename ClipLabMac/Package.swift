// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClipLab",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ClipLab", path: "Sources/ClipLab")
    ]
)
