// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "HeelerKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "HeelerCore", targets: ["HeelerCore"]),
    ],
    targets: [
        .target(
            name: "HeelerCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerCoreTestSupport",
            dependencies: ["HeelerCore"],
            path: "Tests/HeelerCoreTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerCoreTests",
            dependencies: ["HeelerCore", "HeelerCoreTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
