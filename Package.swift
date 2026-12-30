// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MaCleaner",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MaCleanerCore", targets: ["MaCleanerCore"]),
        .executable(name: "macleaner", targets: ["MaCleanerCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    ],
    targets: [
        .target(name: "MaCleanerCore"),
        .executableTarget(
            name: "MaCleanerCLI",
            dependencies: [
                "MaCleanerCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "MaCleanerCoreTests", dependencies: ["MaCleanerCore"]),
        .testTarget(name: "MaCleanerCLITests", dependencies: ["MaCleanerCLI"]),
    ]
)
