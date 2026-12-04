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
        .library(name: "HeelerChatCore", targets: ["HeelerChatCore"]),
        .library(name: "HeelerTransport", targets: ["HeelerTransport"]),
    ],
    dependencies: [
        .package(path: "../HeelerSSH"),
    ],
    targets: [
        .target(
            name: "HeelerCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerChatCore",
            dependencies: ["HeelerCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerTransport",
            dependencies: [
                "HeelerCore",
                "HeelerChatCore",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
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
        .target(
            name: "HeelerChatCoreTestSupport",
            dependencies: ["HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport"],
            path: "Tests/HeelerChatCoreTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerTransportTestSupport",
            dependencies: [
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
            path: "Tests/HeelerTransportTestSupport",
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
        .testTarget(
            name: "HeelerChatCoreTests",
            dependencies: ["HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport", "HeelerChatCoreTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerTransportTests",
            dependencies: [
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                "HeelerTransportTestSupport",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerTransportE2ETests",
            dependencies: [
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                "HeelerTransportTestSupport",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
