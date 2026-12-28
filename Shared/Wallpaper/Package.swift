// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(
    name: "Wallpaper",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "NoodleWallpaperCore", targets: ["NoodleWallpaperCore"]),
        .library(name: "NoodleWallpaper", targets: ["NoodleWallpaper"])
    ],
    targets: [
        .target(name: "NoodleWallpaperCore"),
        .target(name: "NoodleWallpaper", dependencies: ["NoodleWallpaperCore"]),
        .testTarget(name: "NoodleWallpaperCoreTests", dependencies: ["NoodleWallpaperCore"]),
        .testTarget(name: "NoodleWallpaperTests", dependencies: ["NoodleWallpaper"])
    ],
    swiftLanguageModes: [.v5]
)
