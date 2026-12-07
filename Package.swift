// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "VoidEQ",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "VoidEQ", path: "Sources/VoidEQ")
    ]
)
