// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SoundscapeKit",
    platforms: [
        .macOS(.v27),
        .iOS(.v27),
        .watchOS(.v27)
    ],
    products: [
        .library(
            name: "SoundscapeKit",
            targets: ["SoundscapeKit"]
        ),
        .library(
            name: "SoundscapeUI",
            targets: ["SoundscapeUI"]
        ),
        .library(
            name: "SleepCore",
            targets: ["SleepCore"]
        )
    ],
    dependencies: [
        .package(path: "../sjel-kit")
    ],
    targets: [
        // Pure sleep-cycle maths, shared with the Watch app.
        .target(name: "SleepCore"),
        .target(
            name: "SoundscapeKit",
            dependencies: [
                "SleepCore",
                // The Watch app links SleepCore only.
                .product(name: "SjelKit", package: "sjel-kit", condition: .when(platforms: [.macOS, .iOS]))
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Accelerate")
            ]
        ),
        .target(
            name: "SoundscapeUI",
            dependencies: [
                "SoundscapeKit",
                "SleepCore"
            ]
        ),
        .testTarget(
            name: "SoundscapeKitTests",
            dependencies: ["SoundscapeKit", "SoundscapeUI", "SleepCore"]
        )
    ]
)
