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
        .package(url: "https://github.com/58opals/SwiftFulcrum.git", revision: "bdf3d5fd674cef49602930959bf952087815a987"),
        .package(url: "https://github.com/58opals/OpalCrypto.git", revision: "a12db603253f97cc3d60de2b1c97d69a39369e2c"),
        .package(url: "https://github.com/58opals/OpalDiagnostics.git", revision: "4b7fd12e2e1b7c7f4a558b87158015acb341103e")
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
