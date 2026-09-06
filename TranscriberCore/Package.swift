// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranscriberCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TranscriberCore", targets: ["TranscriberCore"]),
        .executable(name: "transcriber", targets: ["transcriber-cli"]),
    ],
    dependencies: [
        // FluidAudio v0.15.6, embarqué dans Vendor/ (voir README, section Dépendances).
        .package(path: "../Vendor/FluidAudio"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.9.0"),
    ],
    targets: [
        .target(
            name: "TranscriberCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "transcriber-cli",
            dependencies: ["TranscriberCore"]
        ),
        .testTarget(
            name: "TranscriberCoreTests",
            dependencies: ["TranscriberCore"]
        ),
    ]
)
