// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Seek",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Seek", path: "Sources/Seek"),
        .testTarget(name: "SeekTests", dependencies: ["Seek"], path: "Tests/SeekTests")
    ]
)
