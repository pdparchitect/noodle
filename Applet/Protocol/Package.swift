// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let surface = Target.Dependency.product(name: "Surface", package: "Surface")
// AppletBridge passes on live views only on Apple platforms; elsewhere only what crosses the wire.
let surfaceWire: [Target.Dependency] = [.product(name: "SurfaceWire", package: "Surface"), .product(name: "Surface", package: "Surface", condition: .when(platforms: [.macOS, .iOS]))]

// Apple platforms hash with CryptoKit; Linux with swift-crypto, declared there only so Apple builds fetch nothing more.
#if os(Linux)
let cryptoPackage: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0")]
let crypto: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let cryptoPackage: [Package.Dependency] = []
let crypto: [Target.Dependency] = []
#endif

let package = Package(
    name: "AppletProtocol", platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "AppletBridge", targets: ["AppletBridge"]),
        .library(name: "NoodletFormat", targets: ["NoodletFormat"]),
        .library(name: "AppletService", targets: ["AppletService"]),
        .library(name: "NoodletWeb", targets: ["NoodletWeb"]),
    ],
    dependencies: [.package(path: "../../Shared/Surface"), .package(path: "../../Shared/ProgressText")] + cryptoPackage,
    targets: [
        /// The system's zlib, for the archive a noodlet travels in. Windows has none and runs no noodlets yet.
        .systemLibrary(name: "CZlib", pkgConfig: "zlib"),
        /// What a noodlet is, readable on any device: its manifest, paths, errors and, where zlib is, archive.
        .target(name: "NoodletFormat", dependencies: [.target(name: "CZlib", condition: .when(platforms: [.macOS, .iOS, .linux])),
                                                      .product(name: "SurfaceWire", package: "Surface")] + crypto),
        /// How Noodle, Noodle Hub, Noodle Server and the noodlet command talk to whatever runs noodlets.
        .target(name: "AppletBridge", dependencies: ["NoodletFormat"] + surfaceWire),
        /// What a noodlet's page is given and allowed in any web engine: its package's site, its bridge and
        /// scripts, where it may navigate and what it may fetch.
        .target(name: "NoodletWeb", dependencies: ["NoodletFormat", .product(name: "SurfaceWire", package: "Surface")],
                resources: [.copy("Bridge.js"), .copy("Animation.js"), .copy("Sound.js"), .copy("Bluetooth.js")]),
        /// What runs noodlets on any host, Noodle Applet on a Mac or nappletd on a server: their packages, links,
        /// logs, data and secrets, and who may use them.
        .target(name: "AppletService", dependencies: ["AppletBridge", "NoodletFormat", "NoodletWeb",
                                                     .target(name: "CZlib", condition: .when(platforms: [.macOS, .iOS, .linux]))] + crypto),
        .testTarget(name: "NoodletFormatTests", dependencies: ["NoodletFormat"]),
        .testTarget(name: "AppletServiceTests", dependencies: ["AppletService"]),
        .testTarget(name: "NoodletWebTests", dependencies: ["NoodletWeb"]),
    ],
    swiftLanguageModes: [.v5])

#if canImport(Darwin)
// A noodlet's page in a confined web view, which each app extends for where it runs: Apple's WebKit, so
// only Apple platforms build it.
package.dependencies.append(.package(path: "../../Shared/Brand"))
package.products.append(.library(name: "NoodletRuntime", targets: ["NoodletRuntime"]))
package.targets += [
    .target(name: "NoodletRuntime", dependencies: [.product(name: "NoodleBrand", package: "Brand"),
                                                    .product(name: "ProgressText", package: "ProgressText"), "NoodletFormat", "NoodletWeb", surface]),
    .testTarget(name: "NoodletRuntimeTests", dependencies: ["NoodletRuntime"]),
]
#endif
