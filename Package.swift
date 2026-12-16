// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "N1BlindedTrialKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "N1BlindedTrialKit",
            targets: ["N1BlindedTrialKit"]
        ),
    ],
    targets: [
        .target(
            name: "N1BlindedTrialKit",
            dependencies: []
        ),
        .testTarget(
            name: "N1BlindedTrialKitTests",
            dependencies: ["N1BlindedTrialKit"]
        ),
    ]
)
