// swift-tools-version:5.5

import PackageDescription

let package = Package(
    name: "CaptureExclusion",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "CaptureExclusion", targets: ["CaptureExclusion"]),
    ],
    dependencies: [
        .package(name: "SharedCore", path: "../SharedCore"),
    ],
    targets: [
        .target(
            name: "CaptureExclusion",
            dependencies: [
                .product(name: "SharedCore", package: "SharedCore"),
            ],
            path: "Sources/CaptureExclusion"),
        .testTarget(name: "CaptureExclusionTests", dependencies: ["CaptureExclusion"], path: "Tests/CaptureExclusionTests"),
    ]
)
