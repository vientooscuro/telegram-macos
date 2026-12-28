// swift-tools-version:5.5
import PackageDescription

let package = Package(
    name: "Translate",
    platforms: [.macOS(.v10_13)],
    products: [.library(name: "Translate", targets: ["Translate"])],
    dependencies: [
        .package(name: "SharedCore", path: "../SharedCore"),
        .package(name: "OnDeviceSpeech", path: "../OnDeviceSpeech"),
        .package(name: "PlatformServices", path: "../PlatformServices"),
        .package(name: "DocumentXPC", path: "../DocumentXPC"),
    ],
    targets: [
        .target(name: "Translate", dependencies: [
            .product(name: "SharedCore", package: "SharedCore"),
            .product(name: "TranslationLanguages", package: "OnDeviceSpeech"),
            .product(name: "PlatformServices", package: "PlatformServices"),
            .product(name: "DocumentXPC", package: "DocumentXPC"),
        ], swiftSettings: [.unsafeFlags(["-Xfrontend", "-disable-autolink-framework", "-Xfrontend", "Translation"], .when(platforms: [.macOS]))],
           linkerSettings: [.unsafeFlags(["-weak_framework", "Translation"], .when(platforms: [.macOS]))]),
        .testTarget(name: "TranslateTests", dependencies: ["Translate"]),
    ]
)
