// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Which product an app is, for the code apps share: its name, the identifier its own ones derive from, and its log.
let package = Package(
    name: "Product",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "ProductIdentity", targets: ["ProductIdentity"]),
        .library(name: "BuildInformation", targets: ["BuildInformation"]),
    ],
    targets: [
        .target(name: "ProductIdentity"),
        .plugin(name: "StampBuild", capability: .buildTool()),
        .target(name: "BuildInformation", plugins: ["StampBuild"]),
        .testTarget(name: "BuildInformationTests", dependencies: ["BuildInformation"]),
        .testTarget(name: "ProductIdentityTests", dependencies: ["ProductIdentity"]),
    ]
)
