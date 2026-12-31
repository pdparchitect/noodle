// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// What a computer is and keeps, and what serving computers takes, shared by Noodle Computer on the Mac and ncomputerd
// on Linux, and tested on both.
let package = Package(
    name: "ComputerCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ComputerCore", targets: ["ComputerCore"]),
               .library(name: "ComputerService", targets: ["ComputerService"]),
               // For tests of an SSH client, here and in ncomputerd's.
               .library(name: "ComputerServiceTesting", targets: ["ComputerServiceTesting"])],
    dependencies: [
        .package(path: "../../Shared/Wallpaper"),
        .package(path: "../../Shared/ProgressText"),
        .package(path: "../Bridge"),
        // CryptoKit where there is none, as on Linux.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
        // Computers reached over SSH; the same versions as Noodle Computer's.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.0"),
    ],
    targets: [
        .target(name: "ComputerCore", dependencies: [
            .product(name: "ProgressText", package: "ProgressText"),
            .product(name: "NoodleWallpaperCore", package: "Wallpaper"),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ], resources: [.process("Resources")]),
        // What both hosts run to serve computers: Noodle Computer's provider on the Mac and ncomputerd on Linux.
        .target(name: "ComputerService", dependencies: [
            "ComputerCore", .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .target(name: "ComputerServiceTesting", dependencies: [
            "ComputerCore",
            .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
        ]),
        .testTarget(name: "ComputerCoreTests", dependencies: ["ComputerCore"]),
        .testTarget(name: "ComputerServiceTests", dependencies: [
            "ComputerService", "ComputerServiceTesting", "ComputerCore", .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
