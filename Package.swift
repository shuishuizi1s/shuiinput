// swift-tools-version: 5.9
import PackageDescription
import Foundation

let src = "Packages/ShuiShuiKit/Sources/"
let logic: Target.Dependency = .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic")
let package = Package(name: "ShuiShuiMac", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Packages/ShuiShuiLogic")],
    targets: [
        .binaryTarget(name: "librime", path: "Frameworks/librime.xcframework"),
        .target(name: "ShuiShuiRimeObjC", dependencies: ["librime"], path: src + "ShuiShuiRimeObjC",
                publicHeadersPath: "include", cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedLibrary("c++")]),
        .target(name: "ShuiShuiRimeEngine", dependencies: [logic, "ShuiShuiRimeObjC"],
                path: src + "ShuiShuiRimeEngine"),
        .executableTarget(name: "ShuiShuiMac", dependencies: [logic, "ShuiShuiRimeEngine",
            .product(name: "ShuiShuiCloudSuggestions", package: "ShuiShuiLogic")],
            path: "Mac/Input"),
        .executableTarget(name: "ShuiShuiClipboard", dependencies: [logic], path: "Mac/Companion"),
        .executableTarget(name: "T9Benchmark", dependencies: [logic, "ShuiShuiRimeEngine", "ShuiShuiRimeObjC"],
            path: "Scripts/T9Benchmark", exclude: ["corpus_default.tsv"])
    ])
