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
            checksum: "17297b1741506e8af46a7f64ddadd43b7a9c71a54d114b90df8868236bb9355f"
        )
    ]
)
