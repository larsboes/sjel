// swift-tools-version: 6.4
import PackageDescription

// Single SwiftPM test graph for the six packages that do not need -Xswiftc -O.
// Individual Package.swift files stay in place for XcodeGen and standalone builds.
let package = Package(
    name: "SjelPackages",
    platforms: [.macOS(.v27)],
    targets: [
        .target(name: "SjelKit", path: "sjel-kit/Sources/SjelKit"),
        .testTarget(name: "SjelKitTests", dependencies: ["SjelKit"], path: "sjel-kit/Tests/SjelKitTests"),

        .target(name: "LearningKit", path: "learning/Sources/LearningKit"),
        .testTarget(name: "LearningKitTests", dependencies: ["LearningKit"], path: "learning/Tests/LearningKitTests"),

        .target(name: "HomelabKit", dependencies: ["SjelKit"], path: "homelab/Sources/HomelabKit"),
        .testTarget(name: "HomelabKitTests", dependencies: ["HomelabKit"], path: "homelab/Tests/HomelabKitTests"),

        .target(name: "RoomsKit", dependencies: ["SjelKit"], path: "rooms/Sources/RoomsKit"),
        .target(name: "RoomsUI", dependencies: ["RoomsKit", "SjelKit"], path: "rooms/Sources/RoomsUI"),
        .testTarget(name: "RoomsKitTests", dependencies: ["RoomsKit"], path: "rooms/Tests/RoomsKitTests"),

        .target(name: "PhotoReviewKit", dependencies: ["SjelKit"], path: "photo-review/Sources/PhotoReviewKit"),
        .testTarget(name: "PhotoReviewKitTests", dependencies: ["PhotoReviewKit"], path: "photo-review/Tests/PhotoReviewKitTests"),

        .target(
            name: "VaultIntakeKit",
            path: "vault-intake/Sources/VaultIntakeKit",
            resources: [.process("FilingKeywords.json")]
        ),
        .testTarget(name: "VaultIntakeKitTests", dependencies: ["VaultIntakeKit"], path: "vault-intake/Tests/VaultIntakeKitTests"),
    ]
)
