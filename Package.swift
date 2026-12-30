// swift-tools-version: 5.9
import PackageDescription

let logic: Target.Dependency = .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic")

let package = Package(
    name: "ShuiShuiMac",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Packages/ShuiShuiLogic"),
    ],
    targets: [
        .executableTarget(
            name: "ShuiShuiMac",
            dependencies: [
                logic,
                .product(name: "ShuiShuiCloudSuggestions", package: "ShuiShuiLogic"),
            ],
            path: "Mac/Input"
        ),
        .executableTarget(
            name: "ShuiShuiClipboard",
            dependencies: [logic],
            path: "Mac/Companion"
        ),
        .executableTarget(
            name: "T9Benchmark",
            dependencies: [logic],
            path: "Scripts/T9Benchmark",
            exclude: ["corpus_default.tsv", "corpus_pinyin26_long.tsv"]
        ),
    ]
)
