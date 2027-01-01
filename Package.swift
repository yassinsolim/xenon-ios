// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "XenonIOS",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CXenonCore", targets: ["CXenonCore"]),
        .library(name: "XenonIOS", targets: ["XenonIOS"]),
        .library(name: "XenonLauncherUI", targets: ["XenonLauncherUI"]),
    ],
    targets: [
        .target(name: "CXenonCore"),
        .target(name: "XenonShaders", path: "Shaders", resources: [.process("XenosMetal.metal")]),
        .target(name: "XenonIOS", dependencies: ["CXenonCore", "XenonShaders"]),
        .target(name: "XenonLauncherUI", dependencies: ["XenonIOS"]),
        .testTarget(name: "XenonIOSTests", dependencies: ["XenonIOS", "XenonLauncherUI"]),
    ],
    cxxLanguageStandard: .cxx20
)
