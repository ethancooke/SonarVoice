// swift-tools-version: 5.9
//
// App ↔ HAL-driver contract. The driver compiles these sources into the
// .driver bundle; the app should add this package (or the same sources) after
// both PRs merge. Tests are `swift test` on macOS 14.2+ arm64.

import PackageDescription

let package = Package(
    name: "SonarVoiceShared",
    platforms: [
        .macOS("14.2"),
    ],
    products: [
        .library(name: "SonarVoiceShared", type: .static, targets: ["SonarVoiceShared"]),
    ],
    targets: [
        .target(
            name: "SonarVoiceShmC",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-Wno-deprecated-declarations"]),
            ],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "SonarVoiceShared",
            dependencies: ["SonarVoiceShmC"]
        ),
        .testTarget(
            name: "SonarVoiceSharedTests",
            dependencies: ["SonarVoiceShared", "SonarVoiceShmC"]
        ),
    ]
)
