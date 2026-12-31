// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Noodle Server Browser: nbrowserd, the service that runs the Hub's browsers in WPE WebKit and serves them over Browser's
// protocol, as Noodle Browser does on a Mac. NBrowserKit is its logic, tested on Linux.
let package = Package(
    name: "ServerBrowser",
    products: [
        .executable(name: "nbrowserd", targets: ["nbrowserd"]),
    ],
    dependencies: [
        .package(path: "../../Shared/Product"),
        .package(path: "../../Browser/BrowserProtocol"),
        // The rules that keep a page off this machine's network, as noodlets are kept.
        .package(path: "../../Applet/Protocol"),
        .package(path: "../../Shared/TrustedFiles"),
        .package(path: "../../Shared/WPE"),
        // Live views and previews, encoded as ncomputerd and nappletd encode theirs.
        .package(path: "../../Shared/SurfaceEncoding"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
    ],
    targets: [
        .plugin(name: "BuildFrames", capability: .buildTool()),
        .systemLibrary(name: "CPangoCairo", pkgConfig: "pangocairo", providers: [.apt(["libpango1.0-dev"])]),
        .target(name: "NBrowserKit", dependencies: [
            "CPangoCairo",
            .product(name: "BrowserService", package: "BrowserProtocol"),
            .product(name: "BrowserBridge", package: "BrowserProtocol"),
            .product(name: "NoodletFormat", package: "Protocol"),
            .product(name: "NoodleWPE", package: "WPE"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
            .product(name: "SurfaceEncoding", package: "SurfaceEncoding"),
            .product(name: "Yams", package: "Yams"),
        ], plugins: ["BuildFrames"]),
        .executableTarget(name: "nbrowserd", dependencies: [
            .product(name: "BuildInformation", package: "Product"),
            "NBrowserKit",
            .product(name: "NoodleWPE", package: "WPE"),
            .product(name: "SurfaceEncoding", package: "SurfaceEncoding"),
        ]),
        .testTarget(name: "NBrowserKitTests", dependencies: [
            "NBrowserKit", .product(name: "BrowserService", package: "BrowserProtocol"), .product(name: "TrustedFiles", package: "TrustedFiles"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
