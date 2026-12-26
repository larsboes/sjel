// swift-tools-version: 6.4
import PackageDescription

// Reads the homelab nodes' status for the Mac and iPhone apps. See README.md.
let package = Package(
    name: "HomelabKit",
    platforms: [
        .macOS(.v27),
        .iOS(.v27)
    ],
    products: [
        .library(name: "HomelabKit", targets: ["HomelabKit"])
    ],
    dependencies: [
        .package(path: "../sjel-kit")
    ],
    targets: [
        .target(name: "HomelabKit", dependencies: [.product(name: "SjelKit", package: "sjel-kit")]),
        .testTarget(name: "HomelabKitTests", dependencies: ["HomelabKit"])
    ]
)
