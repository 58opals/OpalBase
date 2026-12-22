// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "OpalBase",
    platforms: [
        .macOS("27.3"),
        .iOS("27.3"),
        .watchOS("27.3"),
        .tvOS("27.3"),
        .visionOS("27.3")
    ],
    products: [
        .library(name: "OpalBase", targets: ["OpalBase"])
    ],
    dependencies: [
        .package(url: "https://github.com/58opals/SwiftFulcrum.git", revision: "ab544f8fbcffa9469836855624823bcc794fddfc"),
        .package(url: "https://github.com/58opals/OpalCrypto.git", revision: "5b84144886f18439229e26beb28055450ee2cf48"),
        .package(url: "https://github.com/58opals/OpalDiagnostics.git", revision: "03ada9a30171fa9425a3cc4dc42b9c7bc051f50f")
    ],
    targets: [
        .target(
            name: "OpalBase",
            dependencies: [
                .product(name: "SwiftFulcrum", package: "SwiftFulcrum"),
                .product(name: "OpalCrypto", package: "OpalCrypto"),
                .product(name: "OpalDiagnostics", package: "OpalDiagnostics")
            ]
        ),
        .testTarget(
            name: "OpalBaseTestSupport",
            dependencies: [.product(name: "OpalCrypto", package: "OpalCrypto")]
        ),
        .testTarget(
            name: "OpalBaseLocalTests",
            dependencies: [
                "OpalBase",
                "OpalBaseTestSupport",
                .product(name: "SwiftFulcrum", package: "SwiftFulcrum"),
                .product(name: "OpalCrypto", package: "OpalCrypto"),
                .product(name: "OpalDiagnostics", package: "OpalDiagnostics")
            ]
        ),
        .testTarget(
            name: "OpalBaseNetworkTests",
            dependencies: [
                "OpalBase",
                "OpalBaseTestSupport",
                .product(name: "SwiftFulcrum", package: "SwiftFulcrum"),
                .product(name: "OpalCrypto", package: "OpalCrypto")
            ]
        )
    ]
)
