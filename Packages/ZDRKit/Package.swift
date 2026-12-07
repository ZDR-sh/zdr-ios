// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZDRKit",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .library(name: "ZDRCrypto", targets: ["ZDRCrypto"]),
        .library(name: "ZDRProtocol", targets: ["ZDRProtocol"]),
        .library(name: "ZDRDesignSystem", targets: ["ZDRDesignSystem"])
    ],
    targets: [
        .target(
            name: "ZDRCrypto",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "ZDRProtocol",
            dependencies: ["ZDRCrypto"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "ZDRDesignSystem",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ZDRCryptoTests",
            dependencies: ["ZDRCrypto"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ZDRProtocolTests",
            dependencies: ["ZDRProtocol", "ZDRCrypto"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ZDRDesignSystemTests",
            dependencies: ["ZDRDesignSystem"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
