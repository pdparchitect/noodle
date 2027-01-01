// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Apple builds use CryptoKit for ML-DSA. Containerization in the Mac apps requires swift-crypto 3.x.
#if os(macOS)
let cryptoVersions: Range<Version> = "3.0.0" ..< "6.0.0"
#else
let cryptoVersions: Range<Version> = "4.5.2" ..< "6.0.0"
#endif

let package = Package(
    name: "HubLink",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "HubLink", targets: ["HubLink"]),
               .library(name: "LinkNetworkIO", targets: ["CLinkNetwork"]),
               // The messages alone, which need no Apple framework.
               .library(name: "HubWire", targets: ["HubWire"]),
               // A client's model of the Hubs it joined, their bots, groups and conversations, with no UI.
               .library(name: "HubClient", targets: ["HubClient"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-certificates", from: "1.10.0"),
        .package(path: "../Surface"),
        .package(path: "../WindowsPOSIX"),
        // The wire types Noodle Push takes, which need nothing but swift-crypto.
        .package(path: "../../Push/Wire"),
        // CryptoKit's API where there is no CryptoKit; Push/Wire already takes it.
        .package(url: "https://github.com/apple/swift-crypto.git", cryptoVersions),
    ],
    targets: [
        .target(name: "CLinkNetwork", linkerSettings: [.linkedLibrary("ws2_32", .when(platforms: [.windows])),
                                                       .linkedLibrary("iphlpapi", .when(platforms: [.windows]))]),
        .target(name: "HubWire", dependencies: [.product(name: "PushWire", package: "Wire"),
                                                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows])),
                                                .product(name: "SurfaceWire", package: "Surface")],
                linkerSettings: [.linkedLibrary("shlwapi", .when(platforms: [.windows])),
                                 .linkedLibrary("iphlpapi", .when(platforms: [.windows])),
                                 .linkedLibrary("ws2_32", .when(platforms: [.windows]))]),
        // Linux links the private archive built by scripts/build-msquic.cmake. Windows loads the
        // bundled DLL. Apple uses Network.framework. The vendored MsQuic headers are MIT-licensed.
        .target(name: "CNoodleQUIC", exclude: ["msquic/LICENSE"],
                linkerSettings: [.unsafeFlags(["-Xlinker", Context.packageDirectory + "/../../.build/msquic/lib/libnoodle-quic.a"],
                                              .when(platforms: [.linux])),
                                 .linkedLibrary("bcrypt", .when(platforms: [.windows]))]),
        .target(name: "HubLink", dependencies: ["HubWire", .product(name: "X509", package: "swift-certificates"),
                                                .product(name: "Surface", package: "Surface"),
                                                .product(name: "SurfaceWire", package: "Surface"),
                                                .product(name: "PushWire", package: "Wire"),
                                                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows])),
                                                .product(name: "WindowsPOSIX", package: "WindowsPOSIX", condition: .when(platforms: [.windows])),
                                                .target(name: "CNoodleQUIC", condition: .when(platforms: [.linux, .windows]))]),
        // Written for the Swift 6 language mode, as the apps that show it are.
        .target(name: "HubClient", dependencies: ["HubLink"], swiftSettings: [.swiftLanguageMode(.v6)],
                linkerSettings: [.linkedLibrary("windowscodecs", .when(platforms: [.windows])),
                                 .linkedLibrary("ole32", .when(platforms: [.windows])),
                                 .linkedLibrary("user32", .when(platforms: [.windows]))]),
        .testTarget(name: "HubLinkTests", dependencies: ["HubLink", "HubWire", .product(name: "X509", package: "swift-certificates")]),
        // The link on Linux and Windows, over msquic, and what all platforms share of it.
        .testTarget(name: "HubLinkQUICTests", dependencies: ["HubLink", "HubWire", .product(name: "X509", package: "swift-certificates"),
                                                             .target(name: "CNoodleQUIC", condition: .when(platforms: [.linux, .windows]))]),
        // Against a Hub on this computer's loopback, over the link each system uses.
        .testTarget(name: "HubClientTests", dependencies: ["HubClient", "HubLink"], swiftSettings: [.swiftLanguageMode(.v6)]),
        // The wire alone, which also runs where HubLink cannot.
        .testTarget(name: "HubWireTests", dependencies: ["HubWire", .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows]))],
                    exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v5]
)

#if os(Linux) || os(Windows)
// HubLinkTests exercise the Apple transport, which Linux and Windows do not have.
package.targets.removeAll { $0.name == "HubLinkTests" }
#endif
