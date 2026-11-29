// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PadphoneCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "PadphoneCore", targets: ["PadphoneCore"]),
    ],
    targets: [
        .target(name: "PadphoneCore"),
        .testTarget(name: "PadphoneCoreTests", dependencies: ["PadphoneCore"]),
    ]
)
