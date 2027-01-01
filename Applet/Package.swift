// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Development hooks are compiled into debug builds, and into any build made with NOODLE_DEV_HOOKS=1.
var appSettings: [SwiftSetting] = [.define("NOODLE_DEV_HOOKS", .when(configuration: .debug))]
if Context.environment["NOODLE_DEV_HOOKS"] == "1" { appSettings.append(.define("NOODLE_DEV_HOOKS")) }

let package = Package(
    name: "NoodleApplet",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "NoodleApplet", targets: ["NoodleApplet"]),
        .executable(name: "NoodletPreview", targets: ["NoodletPreview"]),
        .executable(name: "NoodletApp", targets: ["NoodletApp"]),
        .executable(name: "NoodletAppMaker", targets: ["NoodletAppMaker"]),
        .library(name: "AppletCore", targets: ["AppletCore"]),
    ],
    dependencies: [
        .package(path: "../Shared/SettingsUI"),
        .package(path: "../Shared/LaunchChecks"),
        .package(path: "Protocol"),
        .package(path: "../Shared/Wallpaper"),
        .package(path: "../Shared/Product"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4"),
    ],
    targets: [
        .target(
            name: "AppletCore", dependencies: [.product(name: "AppletBridge", package: "Protocol"),
                                               .product(name: "NoodletFormat", package: "Protocol"),
                                               .product(name: "AppletService", package: "Protocol")]),
        .executableTarget(
            name: "NoodleApplet",
            dependencies: [
                "AppletCore", .product(name: "AppletBridge", package: "Protocol"),
                .product(name: "NoodletRuntime", package: "Protocol"),
                .product(name: "NoodleSettingsUI", package: "SettingsUI"),
                .product(name: "NoodleLaunchChecks", package: "LaunchChecks"),
                .product(name: "NoodleWallpaper", package: "Wallpaper"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "ProductIdentity", package: "Product"),
            ],
            resources: [.copy("Resources")], swiftSettings: appSettings),
        // One noodlet as an app of its own, which a person makes in Applet.
        .executableTarget(name: "NoodletApp", dependencies: [.product(name: "AppletBridge", package: "Protocol"),
                                                             .product(name: "NoodletRuntime", package: "Protocol")]),
        // Makes those apps, outside Applet's sandbox.
        .executableTarget(name: "NoodletAppMaker", dependencies: ["AppletCore", .product(name: "AppletBridge", package: "Protocol")]),
        .executableTarget(name: "NoodletPreview", dependencies: ["AppletCore", .product(name: "AppletBridge", package: "Protocol")], swiftSettings: [.unsafeFlags(["-application-extension"])], linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .testTarget(
            name: "AppletCoreTests",
            dependencies: ["AppletCore", .product(name: "AppletBridge", package: "Protocol")]),
        .testTarget(name: "NoodleAppletTests", dependencies: ["NoodleApplet", .product(name: "AppletService", package: "Protocol"),
                                                            .product(name: "NoodleSettingsUI", package: "SettingsUI"),
                                                            .product(name: "NoodleLaunchChecks", package: "LaunchChecks"),
                                                            .product(name: "NoodletRuntime", package: "Protocol")], swiftSettings: appSettings),
    ],
    swiftLanguageModes: [.v5]
)
