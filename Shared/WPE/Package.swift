// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// WPE WebKit on a server, headless, for every Server host that shows web pages: nappletd's noodlets and nbrowserd's
// browsers. Each host adds only what its pages are given and allowed.
let package = Package(
    name: "WPE",
    products: [
        .library(name: "NoodleWPE", targets: ["NoodleWPE"]),
    ],
    dependencies: [.package(path: "../../Applet/Protocol"), .package(path: "../Surface")],
    targets: [
        /// WPE WebKit, from the system's or the bundled build's pkg-config: wpewebkit, or libwpewebkit-2.0-dev.
        .systemLibrary(name: "CWPE", pkgConfig: "wpe-webkit-2.0"),
        /// WebKit on a thread of its own, behind calls any thread may make; and PNG through libpng, which WebKit
        /// carries too.
        .target(name: "CNoodleWPE", dependencies: ["CWPE"], linkerSettings: [.linkedLibrary("png16")]),
        .target(name: "NoodleWPE", dependencies: ["CNoodleWPE", .product(name: "NoodletWeb", package: "Protocol"),
                                                  .product(name: "SurfaceWire", package: "Surface")]),
        .testTarget(name: "NoodleWPETests", dependencies: ["NoodleWPE", .product(name: "NoodletWeb", package: "Protocol")]),
    ],
    swiftLanguageModes: [.v5]
)
