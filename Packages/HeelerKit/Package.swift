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
            name: "HeelerExtensionCore"
        ),
        .target(
            name: "HeelerCore",
            dependencies: ["HeelerExtensionCore"]
        ),
        .target(
            name: "HeelerChatCore",
            dependencies: ["HeelerExtensionCore", "HeelerCore"]
        ),
        .target(
            name: "HeelerTransport",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                .product(name: "HeelerSSH", package: "HeelerSSH"),
            ]
        ),
        .target(
            name: "HeelerDomain",
            dependencies: [
                "HeelerExtensionCore",
                "HeelerCore",
                "HeelerChatCore",
                "HeelerTransport",
            ]
        ),
        .target(
            name: "HeelerCoreTestSupport",
            dependencies: ["HeelerExtensionCore", "HeelerCore"],
            path: "Tests/HeelerCoreTestSupport"
        ),
        .target(
            name: "HeelerChatCoreTestSupport",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport"],
            path: "Tests/HeelerChatCoreTestSupport"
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
            path: "Tests/HeelerTransportTestSupport"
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
            path: "Tests/HeelerDomainTestSupport"
        ),
        .testTarget(
            name: "HeelerCoreTests",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerCoreTestSupport"]
        ),
        .testTarget(
            name: "HeelerChatCoreTests",
            dependencies: ["HeelerExtensionCore", "HeelerCore", "HeelerChatCore", "HeelerCoreTestSupport", "HeelerChatCoreTestSupport"]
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
            ]
        ),
    ]
)
