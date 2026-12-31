// swift-tools-version: 6.2
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription
// The provider and Noodle share the versioned Computer/Bridge protocol.

// Development-only launch checks are compiled into debug builds, and into release builds that ask for them.
var appSettings: [SwiftSetting] = [.define("NOODLE_DEV_HOOKS", .when(configuration: .debug))]
if Context.environment["NOODLE_DEV_HOOKS"] == "1" { appSettings.append(.define("NOODLE_DEV_HOOKS")) }

let package = Package(
    name: "NoodleComputer",
    platforms: [.macOS("26.0")],
    products: [.library(name: "NeptuneTransport", targets: ["NeptuneTransport"]),
        .executable(name: "NoodleWindowsRenderer", targets: ["NoodleWindowsRenderer"]),
        .executable(name: "NoodleComputer", targets: ["NoodleComputer"]),
        .executable(name: "noodle-computer", targets: ["NoodleComputerCLI"]),
        .library(name: "ComputerExternal", targets: ["ComputerExternal"]),
        .library(name: "ComputerEngine", targets: ["ComputerEngine"])],
    dependencies: [
        .package(path: "../Shared/ExternalTools"),
        .package(path: "../Shared/LaunchChecks"),
        .package(path: "../Shared/SettingsUI"),
        .package(path: "../Shared/Wallpaper"),
        .package(path: "../Shared/Product"),
        .package(path: "../Shared/ProgressText"),
        .package(path: "Bridge"),
        // What a computer is, shared with ncomputerd on Linux.
        .package(path: "Core"),
        // Containers' images and disks, shared with ncomputerd.
        .package(path: "Containers"),
        .package(path: "LocalMac"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4"),
        // Apple's 0.43.0 with a fix for Linux, as ComputerContainers needs it (#397).
        .package(url: "https://github.com/pdparchitect/containerization.git", revision: "a60687f2425d7c193b3a5e92561733a6f8d2bbca"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.0")
    ],
    targets: [
        .target(name: "NeptunePOSIX"),
        .target(name: "NeptuneTransport", dependencies: ["NeptunePOSIX"]),
        .executableTarget(name: "NoodleWindowsRenderer", dependencies: ["NeptuneTransport", .product(name: "ProductIdentity", package: "Product")]),
        // What the app and its command-line tool share to serve apps outside Noodle.
        .target(name: "ComputerExternal", dependencies: [.product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "NoodleExternalTools", package: "ExternalTools")]),
        .executableTarget(name: "NoodleComputerCLI", dependencies: [.product(name: "BuildInformation", package: "Product"), "ComputerExternal", .product(name: "ComputerTool", package: "Bridge")]),
        // Runs computers: Linux, macOS, Windows, SSH and Local Mac, their files and terminals, and serves
        // them to Noodle. Every app that hosts computers builds on it; Noodle Computer adds its windows.
        .target(name: "ComputerEngine", dependencies: [
            "NeptuneTransport",
            .product(name: "ProductIdentity", package: "Product"),
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerContainers", package: "Containers"),
            .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "LocalMacCore", package: "LocalMac"),
            .product(name: "SwiftTerm", package: "SwiftTerm"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationArchive", package: "containerization"),
            .product(name: "ContainerizationEXT4", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization")
        ], swiftSettings: appSettings),
        .executableTarget(name: "NoodleComputer", dependencies: [
            .product(name: "ProgressText", package: "ProgressText"),
            "ComputerEngine",
            "NeptuneTransport",
            .product(name: "ComputerCore", package: "Core"),
            "ComputerExternal",
            .product(name: "NoodleExternalToolsUI", package: "ExternalTools"),
            .product(name: "NoodleLaunchChecks", package: "LaunchChecks"),
            .product(name: "NoodleSettingsUI", package: "SettingsUI"),
            .product(name: "NoodleWallpaper", package: "Wallpaper"),
            .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "LocalMacCore", package: "LocalMac"),
            .product(name: "SwiftTerm", package: "SwiftTerm"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationEXT4", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization")
        ], swiftSettings: appSettings),
        // Development only: boots linked Linux pods through the engine to try out networking. Never shipped.
        .executableTarget(name: "ComputerLab", dependencies: [
            "ComputerEngine",
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationEXT4", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization")
        ]),
        .testTarget(name: "NeptuneTransportTests", dependencies: ["NeptuneTransport"]),
        .testTarget(name: "ComputerExternalTests", dependencies: ["ComputerExternal"]),
        .testTarget(name: "ComputerStorageTests", dependencies: ["ComputerEngine", "NoodleComputer", "ComputerExternal",
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerContainers", package: "Containers"),
            .product(name: "NIOCore", package: "swift-nio"), .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh")])
    ],
    swiftLanguageModes: [.v5]
)
