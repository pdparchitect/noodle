// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

let package = Package(name: "BrowserProtocol", platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrowserBridge", targets: ["BrowserBridge"]),
        .library(name: "BrowserService", targets: ["BrowserService"]),
    ],
    dependencies: [.package(path: "../../Shared/Surface"), .package(path: "../../Shared/Wallpaper")],
    targets: [
        .target(name: "BrowserBridge", dependencies: [.product(name: "SurfaceWire", package: "Surface"),
            .product(name: "Surface", package: "Surface", condition: .when(platforms: [.macOS, .iOS]))]),
        /// The system's SQLite on Linux, where the SDK has no module for it.
        .systemLibrary(name: "CBrowserSQLite", providers: [.apt(["libsqlite3-dev"])]),
        /// What runs browsers on any host, Noodle Browser on a Mac or a server: their library, records and
        /// downloads, who may use them, and the dispatcher that answers every request on the host's own engine.
        .target(name: "BrowserService", dependencies: ["BrowserBridge",
            .target(name: "CBrowserSQLite", condition: .when(platforms: [.linux])),
            .product(name: "NoodleWallpaperCore", package: "Wallpaper")],
            resources: [.copy("Resources")],
            linkerSettings: [.linkedLibrary("sqlite3", .when(platforms: [.linux]))]),
        .testTarget(name: "BrowserServiceTests", dependencies: ["BrowserService"]),
    ], swiftLanguageModes: [.v5])

#if os(Windows)
// Payload files pass between Noodle and Noodle Browser on a Mac or Linux, and need POSIX file calls.
package.targets.first { $0.name == "BrowserBridge" }?.exclude = ["TransferFiles.swift"]
package.targets.removeAll { ["BrowserService", "BrowserServiceTests", "CBrowserSQLite"].contains($0.name) }
package.products.removeAll { $0.name == "BrowserService" }
#endif
