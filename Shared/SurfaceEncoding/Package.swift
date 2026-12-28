// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Live views, recordings and still pictures of a surface on Linux, where the Mac's VideoToolbox is not: H.264 through
// Cisco's OpenH264, Opus through libopus and JPEG through libjpeg-turbo, for ncomputerd's computers and nappletd's
// noodlets alike.
let package = Package(
    name: "SurfaceEncoding",
    products: [
        .library(name: "SurfaceEncoding", targets: ["SurfaceEncoding"]),
        // Recordings as MP4 files, apart, so only what records links Opus.
        .library(name: "SurfaceRecording", targets: ["SurfaceRecording"]),
    ],
    dependencies: [
        .package(path: "../Surface"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: [
        /// H.264 is Cisco's openh264, loaded at run time once it has been downloaded (OpenH264), with its headers kept
        /// here; JPEG is libjpeg-turbo, as the system installs it: libjpeg-turbo or libturbojpeg0-dev.
        .target(name: "CSurfaceEncoding", cSettings: [.headerSearchPath("openh264")],
                linkerSettings: [.linkedLibrary("dl"), .linkedLibrary("turbojpeg")]),
        .target(name: "SurfaceEncoding", dependencies: [
            "CSurfaceEncoding",
            .product(name: "SurfaceWire", package: "Surface"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        /// Opus, as the system installs it: libopus, or libopus-dev.
        .target(name: "CSurfaceRecording", linkerSettings: [.linkedLibrary("opus")]),
        .target(name: "SurfaceRecording", dependencies: ["SurfaceEncoding", "CSurfaceRecording"]),
        .testTarget(name: "SurfaceEncodingTests", dependencies: ["SurfaceEncoding"]),
        .testTarget(name: "SurfaceRecordingTests", dependencies: ["SurfaceRecording", "SurfaceEncoding"]),
    ],
    swiftLanguageModes: [.v5]
)
