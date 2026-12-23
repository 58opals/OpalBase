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
        .package(url: "https://github.com/58opals/SwiftFulcrum.git", revision: "9ae0a2d7f105938c5cfce8d4f9f7be37e1cde7d7"),
        .package(url: "https://github.com/58opals/OpalCrypto.git", revision: "de795d739bfb11170628d1036d222f4d1f3fa522"),
        .package(url: "https://github.com/58opals/OpalDiagnostics.git", revision: "d3d541d52323a0cbd0b5a5442eda63feabdb9e9a")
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
