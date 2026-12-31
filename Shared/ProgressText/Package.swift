// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(
    name: "ProgressText",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [.library(name: "ProgressText", targets: ["ProgressText"])],
    targets: [
        .target(name: "ProgressText"),
        .testTarget(name: "ProgressTextTests", dependencies: ["ProgressText"]),
    ]
)
