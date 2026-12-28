// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Linux computers' images and disks, and their clients' shells, the same in Noodle Computer on the Mac and ncomputerd
// on Linux.
let package = Package(
    name: "ComputerContainers",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ComputerContainers", targets: ["ComputerContainers"])],
    dependencies: [
        .package(path: "../Core"),
        .package(path: "../Bridge"),
        // Apple's 0.43.0 with one fix so it builds on Linux, until Noodle Computer moves to a release that has it.
        // Its vminit and the overlay’s paths are those of 0.43.0. Switching back is #397.
        .package(url: "https://github.com/pdparchitect/containerization.git", revision: "a60687f2425d7c193b3a5e92561733a6f8d2bbca"),
    ],
    targets: [
        .target(name: "ComputerContainers", dependencies: [
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerBridge", package: "Bridge"),
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationArchive", package: "containerization"),
            .product(name: "ContainerizationEXT4", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization"),
        ]),
        .testTarget(name: "ComputerContainersTests", dependencies: [
            "ComputerContainers", .product(name: "ComputerCore", package: "Core"),
            .product(name: "ContainerizationOCI", package: "containerization"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
