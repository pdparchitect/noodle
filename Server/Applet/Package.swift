// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Noodle Server Applet: nappletd, the service that runs bots' noodlets in WPE WebKit and serves them over Applet's
// protocol, as Noodle Applet does on a Mac. NAppletKit is its logic, tested on Linux.
let package = Package(
    name: "ServerApplet",
    products: [
        .executable(name: "nappletd", targets: ["nappletd"]),
    ],
    dependencies: [
        .package(path: "../../Shared/Product"),
        .package(path: "../../Applet/Protocol"),
        .package(path: "../../Shared/TrustedFiles"),
        // WPE WebKit, headless, as nbrowserd runs it too.
        .package(path: "../../Shared/WPE"),
        // Live views, encoded as ncomputerd encodes computers'.
        .package(path: "../../Shared/SurfaceEncoding"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
    ],
    targets: [
        .target(name: "NAppletKit", dependencies: [
            .product(name: "NoodleWPE", package: "WPE"),
            .product(name: "AppletService", package: "Protocol"),
            .product(name: "NoodletWeb", package: "Protocol"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
            .product(name: "SurfaceEncoding", package: "SurfaceEncoding"),
            .product(name: "SurfaceRecording", package: "SurfaceEncoding"),
            .product(name: "Yams", package: "Yams"),
        ]),
        .executableTarget(name: "nappletd", dependencies: [
            .product(name: "BuildInformation", package: "Product"),
            "NAppletKit",
            .product(name: "NoodleWPE", package: "WPE"),
            .product(name: "SurfaceEncoding", package: "SurfaceEncoding"),
        ]),
        .testTarget(name: "NAppletKitTests", dependencies: [
            "NAppletKit", .product(name: "NoodletWeb", package: "Protocol"), .product(name: "SurfaceEncoding", package: "SurfaceEncoding"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
