// swift-tools-version: 5.9
// Local/Linux-only package: Apple-free DSP + EQ model, so `swift test` can
// run on Linux before spending macOS CI minutes. Sources are symlinks into
// ../../Sources.
import PackageDescription

let package = Package(
    name: "SonarVoiceDSP",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SonarVoice", targets: ["SonarVoice"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-atomics.git", from: "1.3.1"),
    ],
    targets: [
        .target(
            name: "SonarVoice",
            dependencies: [
                .product(name: "Atomics", package: "swift-atomics"),
            ]
        ),
        .testTarget(
            name: "SonarVoiceDSPTests",
            dependencies: ["SonarVoice"]
        ),
    ]
)
