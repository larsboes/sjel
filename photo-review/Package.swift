// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "PhotoReviewKit",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "PhotoReviewKit", targets: ["PhotoReviewKit"]),
        .executable(name: "PhotoReview", targets: ["PhotoReview"])
    ],
    dependencies: [.package(path: "../sjel-kit")],
    targets: [
        .target(name: "PhotoReviewKit", dependencies: [.product(name: "SjelKit", package: "sjel-kit")]),
        // The standalone pilot. Sjel for Mac links the library instead.
        .executableTarget(name: "PhotoReview", dependencies: ["PhotoReviewKit"]),
        .testTarget(name: "PhotoReviewKitTests", dependencies: ["PhotoReviewKit"])
    ]
)
