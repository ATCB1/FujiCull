// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FujiCull",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FujiCull", targets: ["FujiCull"])
    ],
    targets: [
        .target(
            name: "FujiCullCore",
            path: "Sources/FujiCullCore"
        ),
        .executableTarget(
            name: "FujiCull",
            dependencies: ["FujiCullCore"],
            path: "Sources/FujiCull"
        ),
        .testTarget(
            name: "FujiCullTests",
            dependencies: ["FujiCullCore"],
            path: "Tests/FujiCullTests"
        )
    ]
)
