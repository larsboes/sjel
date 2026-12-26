// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "LearningKit",
    platforms: [
        .iOS(.v27),
        .macOS(.v27)
    ],
    products: [
        .library(
            name: "LearningKit",
            targets: ["LearningKit"]
        )
    ],
    targets: [
        .target(
            name: "LearningKit"
        ),
        .testTarget(
            name: "LearningKitTests",
            dependencies: ["LearningKit"]
        )
    ]
)
