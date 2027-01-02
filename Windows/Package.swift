// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import PackageDescription

// Noodle for Windows: a WinUI 3 app over a Noodle Hub, through HubClient (or a store folder, through NoodleCore).
// The WinRT projections under Bindings/Generated come from generate-bindings.ps1; run it before building.
let bindings = "Bindings/Generated"
// The generated projections are written for the Swift 5 language mode.
let generated: [SwiftSetting] = [.swiftLanguageMode(.v5)]
// The app's icon and version as Windows resources, from generate-resources.ps1.
let resources = Context.packageDirectory + "/Bindings/Noodle.res"
// Development hooks, such as a local update feed, are compiled into debug builds, and into any build made with
// NOODLE_DEV_HOOKS=1; package-windows-release.ps1 refuses to pack one.
let developmentHooks: [SwiftSetting] = [.define("NOODLE_DEV_HOOKS", .when(configuration: .debug))]
    + (Context.environment["NOODLE_DEV_HOOKS"] == "1" ? [.define("NOODLE_DEV_HOOKS")] : [])

// The same NuGet SDK used by generate-bindings.ps1. Link its loader into the app.
let webViewSDK = Context.packageDirectory + "/Bindings/Packages/Microsoft.Web.WebView2.1.0.3179.45/build/native"
#if arch(arm64)
let webViewArch = "arm64"
#else
let webViewArch = "x64"
#endif

let package = Package(
    name: "Windows",
    products: [
        .executable(name: "NoodleWindows", targets: ["NoodleWindows"]),
        .executable(name: "NoodleWindowsMessenger", targets: ["NoodleWindowsMessenger"]),
    ],
    dependencies: [
        // Named, so it does not matter what the checkout folder is called.
        .package(name: "Noodle", path: ".."),
        .package(path: "../Applet/Protocol"),
        .package(path: "../Shared/Brand"),
        .package(path: "../Shared/Document"),
        .package(path: "../Shared/HubLink"),
        .package(path: "../Shared/Patch"),
        .package(path: "../Shared/Product"),
        .package(path: "../Shared/ProgressText"),
        .package(path: "../Shared/Wallpaper"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"),
    ],
    targets: [
        .testTarget(name: "NoodleWindowsTests", dependencies: ["NoodleWindowsApp", "CXInput", "StrictHandles", "UWP", "WindowsFoundation", .product(name: "NoodlePatch", package: "Patch")]),
        // Strict handle checks for the test process: a handle closed twice raises where it happens.
        .target(name: "StrictHandles", path: "Tests/StrictHandles", linkerSettings: [.linkedLibrary("dbghelp")]),
        .executableTarget(name: "NoodleWindowsMessenger", dependencies: [.product(name: "BuildInformation", package: "Product"), .product(name: "NoodleCore", package: "Noodle")]),
        .systemLibrary(name: "CXInput"),
        .target(name: "CVoiceCapture", linkerSettings: [.linkedLibrary("ole32")]),
        // Only the codec identifiers are linked. Media Foundation itself is optional on Windows N.
        .target(name: "CLiveVideo", linkerSettings: [.linkedLibrary("mfuuid"), .linkedLibrary("wmcodecdspuuid"), .linkedLibrary("ole32")]),
        .target(name: "CNoodletPlayer",
                cxxSettings: [.unsafeFlags(["-I", webViewSDK + "/include", "-std=c++17"])],
                linkerSettings: [.unsafeFlags([webViewSDK + "/" + webViewArch + "/WebView2LoaderStatic.lib"]),
                                 .linkedLibrary("ole32"), .linkedLibrary("user32"), .linkedLibrary("version"),
                                 .linkedLibrary("shlwapi"), .linkedLibrary("advapi32"), .linkedLibrary("shell32")]),
        .target(name: "CTerminalCanvas", linkerSettings: [.linkedLibrary("gdi32")]),
        .target(name: "CWinRT", path: "\(bindings)/CWinRT"),
        .target(name: "WindowsFoundation", dependencies: ["CWinRT"], path: "\(bindings)/WindowsFoundation",
                swiftSettings: generated),
        .target(name: "UWP", dependencies: ["CWinRT", "WindowsFoundation"], path: "\(bindings)/UWP", swiftSettings: generated),
        .target(name: "WinAppSDK", dependencies: ["CWinRT", "WindowsFoundation", "UWP"], path: "\(bindings)/WinAppSDK",
                swiftSettings: generated),
        .target(name: "WinUI", dependencies: ["CWinRT", "WindowsFoundation", "UWP", "WinAppSDK"], path: "\(bindings)/WinUI",
                swiftSettings: generated),
        .target(
            name: "NoodleWindowsApp",
            dependencies: [
                "WinUI", "WinAppSDK", "UWP", "WindowsFoundation", "CLiveVideo", "CTerminalCanvas", "CNoodletPlayer", "CXInput", "CVoiceCapture",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "NoodleCore", package: "Noodle"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NoodleRuntime", package: "Noodle"),
                .product(name: "NoodleHarnessExecution", package: "Noodle"),
                .product(name: "HubCore", package: "Noodle"),
                .product(name: "NoodleToolConnections", package: "Noodle"),
                .product(name: "HubLink", package: "HubLink"),
                .product(name: "HubClient", package: "HubLink"),
                .product(name: "NoodletFormat", package: "Protocol"),
                .product(name: "NoodletWeb", package: "Protocol"),
                .product(name: "ProductIdentity", package: "Product"),
                .product(name: "ProgressText", package: "ProgressText"),
                .product(name: "NoodleWallpaperCore", package: "Wallpaper"),
                .product(name: "NoodleBrand", package: "Brand"),
                .product(name: "NoodleDocument", package: "Document"),
                .product(name: "NoodlePatch", package: "Patch"),
            ],
            path: "Sources/NoodleWindows",
            swiftSettings: [.swiftLanguageMode(.v5)] + developmentHooks,
            linkerSettings: [.linkedLibrary("ws2_32"), .linkedLibrary("winmm"), .linkedLibrary("crypt32"), .linkedLibrary("version")]
        ),
        // Keep the GUI entry point out of the test DLL.
        .executableTarget(
            name: "NoodleWindows",
            dependencies: ["NoodleWindowsApp"],
            path: "Sources/Launcher",
            // A window app, without a console, in release builds; debug builds keep the console for print. Its icon and
            // version, from generate-resources.ps1, once built.
            linkerSettings: [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"],
                                          .when(configuration: .release))]
                + (FileManager.default.fileExists(atPath: resources) ? [.unsafeFlags(["-Xlinker", resources])] : [])
        ),
    ]
)
