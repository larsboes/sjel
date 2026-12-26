// swift-tools-version: 6.4
import PackageDescription

// Shared by the Mac and iPhone apps: `sjel://` routes, navigation history, the moment composer
// for Today and the shared card components.
let package = Package(
    name: "SjelKit",
    platforms: [
        .macOS(.v27),
        .iOS(.v27)
    ],
    products: [
        .library(name: "SjelKit", targets: ["SjelKit"])
    ],
    targets: [
        .target(name: "SjelKit"),
        .testTarget(name: "SjelKitTests", dependencies: ["SjelKit"])
    ]
)
