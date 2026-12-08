// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Peek",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Peek", path: "Sources/Peek"),
    ]
)
