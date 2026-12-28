// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Reading patches for review, the same on the Mac and on the phone.
let package = Package(
    name: "Patch",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "NoodlePatch", targets: ["NoodlePatch"])
    ],
    targets: [
        .target(name: "NoodlePatch"),
        .testTarget(name: "NoodlePatchTests", dependencies: ["NoodlePatch"])
    ]
)
