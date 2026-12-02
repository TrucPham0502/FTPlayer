// swift-tools-version:5.9
// Local development package for FTPlayer.
// The binary target is SDK/build/Debug/FTPlayer.xcframework, which Xcode recreates every
// time the FTPlayer target is built. Build the SDK for each platform you run (an iOS
// Simulator and/or Any iOS Device) before building the app that uses this package.
import PackageDescription

let package = Package(
    name: "FTPlayer",
    platforms: [.iOS(.v13)],
    products: [
        .library(name: "FTPlayer", targets: ["FTPlayer"])
    ],
    targets: [
        .binaryTarget(name: "FTPlayer", path: "../../SDK/build/Debug/FTPlayer.xcframework")
    ]
)
