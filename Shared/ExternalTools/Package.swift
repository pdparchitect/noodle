// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

/// What Noodle Browser and Noodle Computer share to serve agents outside Noodle, such as Claude Code
/// and Codex, through their command-line tools: who is calling, what each caller may use, the
/// connection and the MCP server.
let package = Package(
    name: "ExternalTools",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NoodleExternalTools", targets: ["NoodleExternalTools"]),
    ],
    dependencies: [.package(path: "../Product")],
    targets: [
        .target(name: "NoodleExternalTools", dependencies: [.product(name: "ProductIdentity", package: "Product")]),
        .testTarget(name: "NoodleExternalToolsTests", dependencies: ["NoodleExternalTools"]),
    ],
    swiftLanguageModes: [.v6]
)

// The settings people answer in are the Mac apps'; elsewhere only the MCP server is built, as ncomputer on Linux uses it.
#if os(macOS)
package.products.append(.library(name: "NoodleExternalToolsUI", targets: ["NoodleExternalToolsUI"]))
package.dependencies.append(.package(path: "../SettingsUI"))
package.targets += [
    .target(name: "NoodleExternalToolsUI", dependencies: [
        "NoodleExternalTools", .product(name: "NoodleSettingsUI", package: "SettingsUI")]),
    .testTarget(name: "NoodleExternalToolsUITests", dependencies: ["NoodleExternalToolsUI"]),
]
#endif
