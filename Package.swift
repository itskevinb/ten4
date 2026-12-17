// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ten4",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Pinned: v0.17.7 (2026-10-07). Parakeet TDT v2 English model for local STT.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7"),
    ],
    targets: [
        // The quit-signal handler, in C so it stays async-signal-safe in debug builds too.
        .target(name: "Ten4Signal"),
        .testTarget(name: "OfflineTests", dependencies: ["Ten4"]),
        .executableTarget(
            name: "Ten4",
            dependencies: ["Ten4Signal", .product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
