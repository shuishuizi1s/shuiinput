// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShuiShuiLogic",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "ShuiShuiCloudSuggestions", targets: ["ShuiShuiCloudSuggestions"]),
        .library(
            name: "ShuiShuiLogic",
            targets: ["ShuiShuiLogic"]
        ),
    ],
    targets: [
        .target(name: "ShuiShuiCloudSuggestions", dependencies: ["ShuiShuiLogic"]),
        .target(
            name: "ShuiShuiLogic",
            path: "Sources/ShuiShuiLogic",
            resources: [
                .copy("Resources/English.symspell"),
                .copy("Resources/Predictions.txt"),
                .copy("Resources/Mandarin.t9"),
                .copy("Resources/ModernExt.lex"),
                .copy("Resources/WanxiangLite.gram"),
                .copy("Resources/MandarinExtraChars.txt"),
                .copy("Resources/EmojiSymbolMap.txt"),
                .copy("Resources/Wubi86.txt"),
                .copy("Resources/KeySounds"),
            ]
        ),
        .testTarget(
            name: "ShuiShuiLogicTests",
            dependencies: ["ShuiShuiLogic", "ShuiShuiCloudSuggestions"],
            path: "Tests/ShuiShuiLogicTests"
        ),
    ]
)
