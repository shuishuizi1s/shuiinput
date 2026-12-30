// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShuiShuiKit",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "ShuiShuiRimeEngine",
            targets: ["ShuiShuiRimeEngine"]
        ),
        .library(
            name: "ShuiShuiKeyboardUI",
            targets: ["ShuiShuiKeyboardUI"]
        ),
    ],
    dependencies: [
        .package(path: "../ShuiShuiLogic"),
    ],
    targets: [
        .binaryTarget(
            name: "librime",
            path: "../../Frameworks/librime.xcframework"
        ),
        .target(
            name: "ShuiShuiRimeObjC",
            dependencies: [
                "librime",
            ],
            path: "Sources/ShuiShuiRimeObjC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("c++"),
            ]
        ),
        .target(
            name: "ShuiShuiRimeEngine",
            dependencies: [
                "ShuiShuiRimeObjC",
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ],
            path: "Sources/ShuiShuiRimeEngine"
        ),
        .target(
            name: "ShuiShuiKeyboardUI",
            dependencies: [
                .product(name: "ShuiShuiCloudSuggestions", package: "ShuiShuiLogic"),
                "ShuiShuiRimeEngine",
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ],
            path: "Sources/ShuiShuiKeyboardUI",
            resources: [.process("LanguageModel/ShuiNext.mlmodel")]
        ),
        .testTarget(
            name: "ShuiShuiKeyboardUITests",
            dependencies: [
                "ShuiShuiKeyboardUI",
                "ShuiShuiRimeEngine",
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ]
        ),
        .testTarget(
            name: "ShuiShuiRimeEngineTests",
            dependencies: [
                "ShuiShuiRimeEngine",
                "ShuiShuiRimeObjC",
                .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic"),
            ],
            path: "Tests/ShuiShuiRimeEngineTests"
        ),
    ]
)
