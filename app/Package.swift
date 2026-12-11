// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ADHDev",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ADHDevCore"),
        .executableTarget(name: "ADHDev", dependencies: ["ADHDevCore"]),
        .testTarget(name: "ADHDevCoreTests", dependencies: ["ADHDevCore"], resources: [.copy("Fixtures")]),
    ]
)
