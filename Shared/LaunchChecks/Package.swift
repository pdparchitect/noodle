// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(
    name: "LaunchChecks",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NoodleLaunchChecks", targets: ["NoodleLaunchChecks"])
    ],
    targets: [
        .target(name: "NoodleLaunchChecks"),
        .testTarget(name: "NoodleLaunchChecksTests", dependencies: ["NoodleLaunchChecks"])
    ]
)
