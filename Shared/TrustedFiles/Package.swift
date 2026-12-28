// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

/// Whether a file a service reads its settings from is its own: nobody but it and root can change the file or swap
/// it out through a folder above it. noodled and ncomputerd check their files with it.
let package = Package(
    name: "TrustedFiles",
    platforms: [.macOS(.v15)],
    products: [.library(name: "TrustedFiles", targets: ["TrustedFiles"])],
    targets: [
        .target(name: "TrustedFiles"),
        .testTarget(name: "TrustedFilesTests", dependencies: ["TrustedFiles"]),
    ],
    swiftLanguageModes: [.v6]
)
