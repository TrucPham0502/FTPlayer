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
            url: "https://github.com/TrucPham0502/FTPlayer/releases/download/1.0.2/FTPlayer.xcframework.zip",
            checksum: "79c79f925197c59707e1d47a053c231313e41d43a6904d07a79b1dff88d33a7e"
        )
    ]
)
