// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "RoomsKit",
    platforms: [
        .macOS(.v27),
        .iOS(.v27)
    ],
    products: [
        .library(
            name: "RoomsKit",
            targets: ["RoomsKit"]
        ),
        .library(
            name: "RoomsUI",
            targets: ["RoomsUI"]
        )
    ],
    dependencies: [
        .package(path: "../sjel-kit")
    ],
    targets: [
        .target(name: "RoomsKit", dependencies: [.product(name: "SjelKit", package: "sjel-kit")]),
        .target(
            name: "RoomsUI",
            dependencies: ["RoomsKit", .product(name: "SjelKit", package: "sjel-kit")]
        ),
        .testTarget(
            name: "RoomsKitTests",
            dependencies: ["RoomsKit"]
        )
    ]
)
