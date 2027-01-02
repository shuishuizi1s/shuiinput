// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShuiShuiKit",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "ShuiShuiKeyboardUI",
            targets: ["ShuiShuiKeyboardUI"]
        ),
    ],
    dependencies: [
        .package(path: "../ShuiShuiLogic"),
    ],
    targets: [
        .target(
            name: "ShuiShuiKeyboardUI",
            dependencies: [
                .product(name: "ShuiShuiCloudSuggestions", package: "ShuiShuiLogic"),
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ],
            path: "Sources/ShuiShuiKeyboardUI",
            resources: [
                .process("LanguageModel/ShuiNext.mlmodel"),
            ]
        ),
        .testTarget(
            name: "ShuiShuiKeyboardUITests",
            dependencies: [
                "ShuiShuiKeyboardUI",
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ]
        ),
    ]
)
