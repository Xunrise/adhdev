// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ADHDev",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.25.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-rust", from: "0.24.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-java", from: "0.23.5"),
    ],
    targets: [
        .target(name: "ADHDevCore", dependencies: [
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
            .product(name: "TreeSitterJava", package: "tree-sitter-java"),
        ]),
        .executableTarget(name: "ADHDev", dependencies: ["ADHDevCore"]),
        .testTarget(name: "ADHDevCoreTests", dependencies: ["ADHDevCore"], resources: [.copy("Fixtures")]),
    ]
)
