// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

/// How every Noodle command line answers a script: `--json`, one document with its version, the error object with a
/// code a script can branch on, and the exit statuses. noodlectl, ncomputerctl and ncomputer all use it.
let package = Package(
    name: "CommandOutput",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CommandOutput", targets: ["CommandOutput"])],
    targets: [
        .target(name: "CommandOutput"),
        .testTarget(name: "CommandOutputTests", dependencies: ["CommandOutput"]),
    ],
    swiftLanguageModes: [.v6]
)
