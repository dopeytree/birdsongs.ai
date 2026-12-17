// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "phonon_speech",
    platforms: [
        .iOS("18.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(name: "phonon-speech", targets: ["phonon_speech"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(url: "https://github.com/gradium-ai/xn-ptts.git", exact: "0.9.0"),
    ],
    targets: [
        .target(
            name: "phonon_speech",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "ptts", package: "xn-ptts"),
            ]
        ),
    ]
)
