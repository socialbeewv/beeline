// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Beeline",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Beeline", path: "Sources/Beeline")
    ]
)
