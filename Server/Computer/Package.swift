// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Noodle Server Computer: ncomputerd, the service that runs computers and serves them over the Bridge protocol, and
// ncomputerctl, which adds, lists and removes them. NComputerKit is their logic, tested on Linux.
let package = Package(
    name: "ServerComputer",
    products: [
        .executable(name: "ncomputerd", targets: ["ncomputerd"]),
        .executable(name: "ncomputerctl", targets: ["ncomputerctl"]),
        .executable(name: "ncomputer", targets: ["ncomputer"]),
    ],
    dependencies: [
        .package(path: "../../Computer/Core"),
        // Linux computers' images, disks and shells, as the Mac makes them.
        .package(path: "../../Computer/Containers"),
        .package(path: "../../Computer/Bridge"),
        .package(path: "../../Shared/ExternalTools"),
        .package(path: "../../Shared/TrustedFiles"),
        // What the command lines print for scripts with --json, as every Noodle command line does.
        .package(path: "../../Shared/CommandOutput"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        // As ComputerContainers pins it (#397).
        .package(url: "https://github.com/pdparchitect/containerization.git", revision: "a60687f2425d7c193b3a5e92561733a6f8d2bbca"),
    ],
    targets: [
        /// What Swift cannot call itself, as prctl.
        .target(name: "CNComputer"),
        /// H.264 for live views and JPEG for previews. H.264 is Cisco's openh264, loaded at run time once ncomputerd
        /// has downloaded it (OpenH264), with its headers kept here; JPEG is libjpeg-turbo, as the system installs it:
        /// libjpeg-turbo or libturbojpeg0-dev.
        .target(name: "CSurfaceEncoding", cSettings: [.headerSearchPath("openh264")],
                linkerSettings: [.linkedLibrary("dl"), .linkedLibrary("turbojpeg")]),
        .target(name: "NComputerKit", dependencies: [
            .product(name: "Yams", package: "Yams"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
            "CNComputer", "CSurfaceEncoding",
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "ComputerContainers", package: "Containers"),
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationNetlink", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization"),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "NIOCore", package: "swift-nio"),
        ]),
        .executableTarget(name: "ncomputerd", dependencies: ["NComputerKit", .product(name: "ComputerBridge", package: "Bridge")]),
        .executableTarget(name: "ncomputer", dependencies: [
            "NComputerKit", .product(name: "ComputerBridge", package: "Bridge"), .product(name: "ComputerTool", package: "Bridge"),
            .product(name: "NoodleExternalTools", package: "ExternalTools"),
        ]),
        .executableTarget(name: "ncomputerctl", dependencies: [
            "NComputerKit", .product(name: "ComputerService", package: "Core"), .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerBridge", package: "Bridge"), .product(name: "CommandOutput", package: "CommandOutput"),
        ]),
        .testTarget(name: "NComputerKitTests", dependencies: [
            "NComputerKit",
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerServiceTesting", package: "Core"),
            .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "ComputerContainers", package: "Containers"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
