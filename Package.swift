// swift-tools-version: 5.9
import PackageDescription
import Foundation

let src = "Packages/ShuiShuiKit/Sources/"
let logic: Target.Dependency = .product(name: "ShuiShuiLogic", package: "ShuiShuiLogic")
let library = ProcessInfo.processInfo.environment["RIME_DYLIB"]
    ?? "/Library/Input Methods/Squirrel.app/Contents/Frameworks/librime.1.dylib"
let package = Package(name: "ShuiShuiMac", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Packages/ShuiShuiLogic")],
    targets: [
        .target(name: "ShuiShuiRimeObjC", path: src + "ShuiShuiRimeObjC",
                publicHeadersPath: "include", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
        .target(name: "ShuiShuiRimeEngine", dependencies: [logic, "ShuiShuiRimeObjC"],
                path: src + "ShuiShuiRimeEngine"),
        .executableTarget(name: "ShuiShuiMac", dependencies: [logic, "ShuiShuiRimeEngine",
            .product(name: "ShuiShuiCloudSuggestions", package: "ShuiShuiLogic")],
            path: "Mac/Input", linkerSettings: [.unsafeFlags([library, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "ShuiShuiClipboard", dependencies: [logic], path: "Mac/Companion")
    ])
