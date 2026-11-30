// swift-tools-version:5.9
// The url and checksum are written by Scripts/build-spm.sh; do not edit them by hand.
import PackageDescription

let package = Package(
    name: "FTPlayer",
    platforms: [.iOS(.v13)],
    products: [
        .library(name: "FTPlayer", targets: ["FTPlayer"])
    ],
    targets: [
        .binaryTarget(
            name: "FTPlayer",
            url: "https://github.com/TrucPham0502/FTPlayer/releases/download/1.0.0/FTPlayer.xcframework.zip",
            checksum: "d1498b7a0af645c36b361e627e9a5a6547ba384621f017ac25594802f4802472"
        )
    ]
)
