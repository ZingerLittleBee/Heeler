// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "HeelerKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "HeelerExtensionCore", targets: ["HeelerExtensionCore"]),
        .library(name: "HeelerCore", targets: ["HeelerCore"]),
        .library(name: "HeelerChatCore", targets: ["HeelerChatCore"]),
        .library(name: "HeelerTransport", targets: ["HeelerTransport"]),
        .library(name: "HeelerDomain", targets: ["HeelerDomain"]),
    ],
    dependencies: [
        .package(path: "../HeelerSSH"),
    ],
    targets: [
        .target(
            name: "HeelerExtensionCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerCore",
            dependencies: ["HeelerExtensionCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerChatCore",
            dependencies: ["HeelerExtensionCore", "HeelerCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerTransport",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerDomain",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerCoreTestSupport",
            dependencies: ["HeelerExtensionCore", "HeelerCore"],
            path: "Tests/HeelerCoreTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerChatCoreTestSupport",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport"],
            path: "Tests/HeelerChatCoreTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "HeelerTransportTestSupport",
            dependencies: [
                "HeelerExtensionCore",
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
        .target(
            name: "HeelerDomainTestSupport",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerDomain",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                "HeelerTransportTestSupport",
            ],
            path: "Tests/HeelerDomainTestSupport",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerCoreTests",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerCoreTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerChatCoreTests",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport", "HeelerChatCoreTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerTransportTests",
            dependencies: [
                "HeelerExtensionCore",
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
                "HeelerExtensionCore",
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
            name: "HeelerDomainTests",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerDomain",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                "HeelerTransportTestSupport",
                "HeelerDomainTestSupport",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "HeelerDomainE2ETests",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
                "HeelerDomain",
                "HeelerCoreTestSupport",
                "HeelerChatCoreTestSupport",
                "HeelerTransportTestSupport",
                "HeelerDomainTestSupport",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
