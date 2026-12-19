// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "OpalBase",
    platforms: [
        .macOS("27.2"),
        .iOS("27.2"),
        .watchOS("27.2"),
        .tvOS("27.2"),
        .visionOS("27.2")
    ],
    products: [
        .library(name: "OpalBase", targets: ["OpalBase"])
    ],
    dependencies: [
        .package(url: "https://github.com/58opals/SwiftFulcrum.git", revision: "1c0a08060ebe8305ac441ba05eeaff37f2f26c98"),
        .package(url: "https://github.com/58opals/OpalCrypto.git", revision: "c0186d998040cea6380585a938be0d6299676d29"),
        .package(url: "https://github.com/58opals/OpalDiagnostics.git", revision: "393325d11591bf87c65288f7755337491b4b41b1")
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
