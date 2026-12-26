// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "VaultIntakeKit",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "VaultIntakeKit", targets: ["VaultIntakeKit"]),
        .executable(name: "vault-scan", targets: ["VaultScan"]),
        .executable(name: "vault-read", targets: ["VaultRead"]),
    ],
    targets: [
        .target(name: "VaultIntakeKit", resources: [.process("FilingKeywords.json")]),
        .executableTarget(name: "VaultScan", dependencies: ["VaultIntakeKit"]),
        .executableTarget(name: "VaultRead", dependencies: ["VaultIntakeKit"]),
        .testTarget(name: "VaultIntakeKitTests", dependencies: ["VaultIntakeKit"]),
    ]
)
