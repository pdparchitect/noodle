// swift-tools-version: 6.2
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(name: "LocalMac", platforms: [.macOS("26.0")], products: [
    .library(name: "LocalMacCore", targets: ["LocalMacCore"]),
    .executable(name: "LocalMacService", targets: ["LocalMacService"]),
    .executable(name: "LocalMacDesktop", targets: ["LocalMacDesktop"]),
    .executable(name: "LocalMacSetup", targets: ["LocalMacSetup"])
], dependencies: [.package(path: "../Bridge"), .package(path: "../../Shared/Product")], targets: [
    .target(name: "LocalMacPrivate", linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("CoreGraphics"), .linkedFramework("SystemConfiguration")]),
    .target(name: "LocalMacCore", dependencies: ["LocalMacPrivate", .product(name: "ComputerBridge", package: "Bridge")]),
    .executableTarget(name: "LocalMacService", dependencies: ["LocalMacCore", .product(name: "ProductIdentity", package: "Product")]),
    .executableTarget(name: "LocalMacDesktop", dependencies: ["LocalMacCore", .product(name: "ProductIdentity", package: "Product")]),
    .executableTarget(name: "LocalMacSetup", dependencies: ["LocalMacCore"]),
    .testTarget(name: "LocalMacCoreTests", dependencies: ["LocalMacCore", "LocalMacPrivate"])
], swiftLanguageModes: [.v5])
