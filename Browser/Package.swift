// swift-tools-version: 6.2
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Development hooks are compiled into debug builds and into builds that ask for them; never into a release.
let hooks: [SwiftSetting] = [.define("NOODLE_DEV_HOOKS", .when(configuration: .debug))]
    + (Context.environment["NOODLE_DEV_HOOKS"] == "1" ? [.define("NOODLE_DEV_HOOKS")] : [])

let package = Package(name: "NoodleBrowser", platforms: [.macOS("26.0")],
    products: [.executable(name: "NoodleBrowser", targets: ["NoodleBrowser"]),
        .executable(name: "noodle-browser", targets: ["NoodleBrowserCLI"]),
        .library(name: "BrowserEngine", targets: ["BrowserEngine"]),
        .library(name: "BrowserExternal", targets: ["BrowserExternal"])],
    dependencies: [.package(path: "BrowserProtocol"), .package(path: "../Shared/SettingsUI"),
        .package(path: "../Shared/Wallpaper"), .package(path: "../Shared/LaunchChecks"), .package(path: "../Shared/ExternalTools"), .package(path: "../Shared/Product"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4")],
    targets: [
        // Runs browsers' pages in WebKit for BrowserService's dispatcher, shows them live, and serves them to Noodle.
        // Every app that hosts browsers builds on it; Noodle Browser adds its windows.
        .target(name: "BrowserEngine", dependencies: ["BrowserExternal", .product(name: "BrowserService", package: "BrowserProtocol"), .product(name: "BrowserBridge", package: "BrowserProtocol"),
            .product(name: "ProductIdentity", package: "Product")]),
        // What the app and its command-line tool share to serve apps outside Noodle.
        .target(name: "BrowserExternal", dependencies: [.product(name: "BrowserBridge", package: "BrowserProtocol"),
            .product(name: "NoodleExternalTools", package: "ExternalTools")]),
        .executableTarget(name: "NoodleBrowserCLI", dependencies: [.product(name: "BuildInformation", package: "Product"), "BrowserExternal"]),
        .executableTarget(name: "NoodleBrowser", dependencies: ["BrowserEngine", "BrowserExternal", .product(name: "BrowserService", package: "BrowserProtocol"), .product(name: "BrowserBridge", package: "BrowserProtocol"),
            .product(name: "NoodleExternalToolsUI", package: "ExternalTools"),
            .product(name: "NoodleSettingsUI", package: "SettingsUI"), .product(name: "NoodleWallpaper", package: "Wallpaper"),
            .product(name: "NoodleLaunchChecks", package: "LaunchChecks"),
            .product(name: "Sparkle", package: "Sparkle")], swiftSettings: hooks),
        .testTarget(name: "BrowserExternalTests", dependencies: ["BrowserExternal"]),
        .testTarget(name: "NoodleBrowserTests", dependencies: ["NoodleBrowser", "BrowserEngine", "BrowserExternal", .product(name: "BrowserService", package: "BrowserProtocol"), .product(name: "NoodleLaunchChecks", package: "LaunchChecks")])
    ], swiftLanguageModes: [.v5])
