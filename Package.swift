// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KeepCapture",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "KeepCapture",
            targets: ["KeepCapture"]
        )
    ],
    targets: [
        .executableTarget(
            name: "KeepCapture",
            path: "Sources/KeepCapture"
        )
    ]
)
