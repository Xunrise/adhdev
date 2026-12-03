// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CockpitDash",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DashCore"),
        .executableTarget(name: "CockpitDash", dependencies: ["DashCore"]),
        .testTarget(name: "DashCoreTests", dependencies: ["DashCore"], resources: [.copy("Fixtures")]),
    ]
)
