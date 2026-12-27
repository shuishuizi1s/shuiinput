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
        .binaryTarget(name: "boost_regex", path: "../../Frameworks/boost_regex.xcframework"),
        .binaryTarget(name: "boost_system", path: "../../Frameworks/boost_system.xcframework"),
        .binaryTarget(name: "boost_thread", path: "../../Frameworks/boost_thread.xcframework"),
        .binaryTarget(
            name: "boost_filesystem",
            path: "../../Frameworks/boost_filesystem.xcframework"
        ),
        .binaryTarget(
            name: "libglog",
            path: "../../Frameworks/libglog.xcframework"
        ),
        .binaryTarget(
            name: "libleveldb",
            path: "../../Frameworks/libleveldb.xcframework"
        ),
        .binaryTarget(
            name: "libmarisa",
            path: "../../Frameworks/libmarisa.xcframework"
        ),
        .binaryTarget(
            name: "libopencc",
            path: "../../Frameworks/libopencc.xcframework"
        ),
        .binaryTarget(
            name: "libyaml-cpp",
            path: "../../Frameworks/libyaml-cpp.xcframework"
        ),
        .target(
            name: "ShuiShuiRimeObjC",
            dependencies: [
                "librime",
                "boost_regex",
                "boost_system",
                "boost_thread",
                "boost_filesystem",
                "libglog",
                "libleveldb",
                "libmarisa",
                "libopencc",
                "libyaml-cpp",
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
