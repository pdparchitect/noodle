// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let surface = Target.Dependency.product(name: "Surface", package: "Surface")
// AppletBridge passes on live views only on Apple platforms; elsewhere only what crosses the wire.
let surfaceWire: [Target.Dependency] = [.product(name: "SurfaceWire", package: "Surface"), .product(name: "Surface", package: "Surface", condition: .when(platforms: [.macOS, .iOS]))]

let package = Package(
    name: "AppletProtocol", platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "AppletBridge", targets: ["AppletBridge"]),
        .library(name: "NoodletFormat", targets: ["NoodletFormat"]),
    ],
    dependencies: [.package(path: "../../Shared/Surface")],
    targets: [
        /// The system's zlib, for the archive a noodlet travels in. Windows has none and runs no noodlets yet.
        .systemLibrary(name: "CZlib", pkgConfig: "zlib"),
        /// What a noodlet is, readable on any device: its manifest, paths, errors and, where zlib is, archive.
        .target(name: "NoodletFormat", dependencies: [.target(name: "CZlib", condition: .when(platforms: [.macOS, .iOS, .linux])),
                                                      .product(name: "SurfaceWire", package: "Surface")]),
        /// How Noodle, Noodle Hub, Noodle Server and the noodlet command talk to whatever runs noodlets.
        .target(name: "AppletBridge", dependencies: ["NoodletFormat"] + surfaceWire),
        .testTarget(name: "NoodletFormatTests", dependencies: ["NoodletFormat"]),
    ],
    swiftLanguageModes: [.v5])

#if canImport(Darwin)
// A noodlet's page in a confined web view, which each app extends for where it runs: Apple's WebKit, so
// only Apple platforms build it.
package.products.append(.library(name: "NoodletRuntime", targets: ["NoodletRuntime"]))
package.targets += [
    .target(name: "NoodletRuntime", dependencies: ["NoodletFormat", surface], resources: [.copy("Bridge.js")]),
    .testTarget(name: "NoodletRuntimeTests", dependencies: ["NoodletRuntime"]),
]
#endif
