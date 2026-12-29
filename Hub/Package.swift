// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(
    name: "NoodleHub",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "NoodleHub", targets: ["NoodleHub"]),
    ],
    dependencies: [
        // Noodle itself: the Hub runs bots with the same runtime.
        .package(path: ".."),
        .package(path: "../Shared/SettingsUI"),
        .package(path: "../Shared/Brand"),
        .package(path: "../Shared/HubLink"),
        .package(path: "../Shared/LaunchChecks"),
        .package(path: "../Shared/Wallpaper"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4"),
    ],
    targets: [
        .executableTarget(
            name: "NoodleHub",
            dependencies: [
                .product(name: "HubCore", package: "noodle"),
                .product(name: "HubMac", package: "noodle"),
                .product(name: "HubLink", package: "HubLink"),
                .product(name: "NoodleBrand", package: "Brand"),
                .product(name: "NoodleLaunchChecks", package: "LaunchChecks"),
                .product(name: "NoodleRuntimeSettings", package: "noodle"),
                .product(name: "NoodleSettingsUI", package: "SettingsUI"),
                .product(name: "NoodleWallpaper", package: "Wallpaper"),
                .product(name: "Sparkle", package: "Sparkle"),
            ]),
        // Opens the Hub again when macOS ends it.
        .executableTarget(name: "HubKeeper", dependencies: [.product(name: "NoodleLaunchChecks", package: "LaunchChecks")]),
    ],
    swiftLanguageModes: [.v5]
)
