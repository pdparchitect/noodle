// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription
let package = Package(name: "ComputerBridge", platforms: [.macOS(.v15)],
    products: [.library(name: "ComputerBridge", targets: ["ComputerBridge"]),
               // The command-line tool's logic, ncomputer on every system, with its MCP server.
               .library(name: "ComputerTool", targets: ["ComputerTool"])],
    dependencies: [.package(path: "../../Shared/Surface"), .package(path: "../../Shared/WindowsPOSIX"),
                   .package(path: "../../Shared/ExternalTools"),
                   // What the command line prints for scripts with --json, as every Noodle command line does.
                   .package(path: "../../Shared/CommandOutput")],
    targets: [.target(name: "ComputerBridge", dependencies: [.product(name: "SurfaceWire", package: "Surface"),
                  .product(name: "Surface", package: "Surface", condition: .when(platforms: [.macOS, .iOS])),
                  .product(name: "WindowsPOSIX", package: "WindowsPOSIX", condition: .when(platforms: [.windows]))]),
              .target(name: "ComputerTool", dependencies: ["ComputerBridge", .product(name: "NoodleExternalTools", package: "ExternalTools"),
                                                           .product(name: "CommandOutput", package: "CommandOutput")]),
              .executableTarget(name: "ComputerBridgeProbe", dependencies: ["ComputerBridge"]),
              .testTarget(name: "ComputerBridgeTests", dependencies: ["ComputerBridge"]),
              .testTarget(name: "ComputerToolTests", dependencies: ["ComputerTool", "ComputerBridge"])],
    swiftLanguageModes: [.v5])
