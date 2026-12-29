// swift-tools-version: 6.4
import Foundation
import PackageDescription

let minimumIOS = ProcessInfo.processInfo.environment["WRATH_VARIANT"] == "compatibility" ? "17.0" : "26.0"

let variantSettings: [SwiftSetting] =
    ProcessInfo.processInfo.environment["WRATH_VARIANT"] == "compatibility"
    ? [.define("WRATH_COMPATIBILITY")] : []

let package = Package(
    name: "Wrath", platforms: [.iOS(minimumIOS)],
    products: [
        .library(name: "Wrath", targets: ["Wrath"]),
        .library(name: "WrathBridge", targets: ["WrathBridge"]),
        .library(name: "WrathShare", targets: ["WrathShare"]),
        .library(name: "WrathActivityShared", targets: ["WrathActivityShared"]),
        .library(name: "WrathLiveActivity", targets: ["WrathLiveActivity"]),
    ],
    dependencies: [.package(path: "Core"), .package(path: "Dependencies/FFmpegBuild")],
    targets: [
        .binaryTarget(name: "Python", path: "Dependencies/Python.xcframework"),
        .binaryTarget(
            name: "CurlImpersonate", path: "Dependencies/CurlImpersonate/libcurl-impersonate.xcframework"),
        .target(
            name: "CurlWrapper", dependencies: ["Python", "CurlImpersonate"],
            cSettings: [.headerSearchPath("python")], linkerSettings: [.linkedLibrary("icucore")]),
        .target(
            name: "Lame", path: "Dependencies/Lame", sources: ["libmp3lame"],
            cSettings: [
                .define("HAVE_CONFIG_H"), .headerSearchPath("."), .headerSearchPath("libmp3lame"),
                .headerSearchPath("libmp3lame/vector"),
            ]),
        .target(
            name: "WrathBridge",
            dependencies: ["CurlWrapper", "Lame", "Python", .product(name: "AetherFFmpegBuild", package: "FFmpegBuild")],
            path: "Sources/WrathBridge", linkerSettings: [.linkedFramework("JavaScriptCore")]),
        .target(
            name: "Wrath",
            dependencies: ["WrathBridge", "WrathActivityShared", .product(name: "WrathCore", package: "Core")],
            path: "Wrath", exclude: ["Info.plist", "Resources", "PrivacyInfo.xcprivacy"],
            swiftSettings: variantSettings
        ),
        .target(
            name: "WrathShare", dependencies: [.product(name: "WrathCore", package: "Core")],
            path: "WrathShare", exclude: ["Info.plist"], swiftSettings: variantSettings),
        .target(name: "WrathActivityShared", path: "WrathLiveActivity/Shared"),
        .target(
            name: "WrathLiveActivity", dependencies: ["WrathActivityShared"], path: "WrathLiveActivity/Widget",
            exclude: ["Info.plist"]),
    ], swiftLanguageModes: [.v6]
)
