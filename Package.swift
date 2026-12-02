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
            url: "https://github.com/TrucPham0502/FTPlayer/releases/download/1.0.1/FTPlayer.xcframework.zip",
            checksum: "5e4dbb8c1613fe20c59493f1c998800372d2f105766828e134ab3f74c5fa1995"
        )
    ]
)
