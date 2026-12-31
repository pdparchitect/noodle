// swift-tools-version: 6.0
// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import PackageDescription

// Noodle Server: a Hub for Linux and macOS, `noodled`, configured by a YAML file; on Linux it runs as a service.
// ServerCore is the server's logic, tested on macOS and Linux alike; `noodled` only puts it behind a command.
// Devices reach it through the Hub's link: msquic on Linux, and on a Mac Noodle Hub's own listener.
// Where there is no CryptoKit.
let withoutCryptoKit = TargetDependencyCondition.when(platforms: [.linux, .windows])

let package = Package(
    name: "Server",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "noodled", targets: ["noodled"]), .executable(name: "noodlectl", targets: ["noodlectl"])],
    dependencies: [
        // Named, so it does not matter what the checkout folder is called.
        .package(name: "Noodle", path: ".."),
        .package(path: "../Shared/HubLink"),
        .package(path: "../Shared/WindowsPOSIX"),
        // The connection to Noodle Computer on the same machine, ncomputerd, on Linux.
        .package(path: "../Computer/Bridge"),
        // Whether noodled.yaml is noodled's own to trust.
        .package(path: "../Shared/TrustedFiles"),
        // Who is at the other end of the control socket, as the kernel says.
        .package(path: "../Shared/Surface"),
        // What noodlectl prints for scripts with --json, as every Noodle command line does.
        .package(path: "../Shared/CommandOutput"),
        .package(path: "../Shared/Product"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        .package(url: "https://github.com/apple/swift-certificates", from: "1.10.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
        // Invitations' QR codes, where Core Image is not.
        .package(url: "https://github.com/fwcd/swift-qrcode-generator", from: "2.0.2"),
    ],
    targets: [
        .target(name: "ServerCore", dependencies: [
            .product(name: "CommandOutput", package: "CommandOutput"),
            .product(name: "HubCore", package: "Noodle"),
            .product(name: "HubCompanions", package: "Noodle", condition: .when(platforms: [.linux])),
            .product(name: "ComputerBridge", package: "Bridge", condition: .when(platforms: [.linux])),
            .product(name: "NoodleCore", package: "Noodle"),
            .product(name: "NoodleToolConnections", package: "Noodle"),
            .product(name: "NoodleRuntime", package: "Noodle"),
            .product(name: "NoodleHarnessExecution", package: "Noodle"),
            .product(name: "HubWire", package: "HubLink"),
            .product(name: "HubLink", package: "HubLink"),
            .product(name: "Yams", package: "Yams"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
            .product(name: "SurfaceWire", package: "Surface", condition: .when(platforms: [.linux, .macOS])),
            .product(name: "X509", package: "swift-certificates"),
            .product(name: "QRCodeGenerator", package: "swift-qrcode-generator"),
            .product(name: "Crypto", package: "swift-crypto", condition: withoutCryptoKit),
            .product(name: "WindowsPOSIX", package: "WindowsPOSIX", condition: .when(platforms: [.windows])),
        ], linkerSettings: [.linkedLibrary("iphlpapi", .when(platforms: [.windows])), .linkedLibrary("ws2_32", .when(platforms: [.windows]))]),
        .executableTarget(name: "noodled", dependencies: [
            .product(name: "BuildInformation", package: "Product"),
            "ServerCore", .product(name: "NoodleHarnessExecution", package: "Noodle"), .product(name: "HubWire", package: "HubLink"), .product(name: "NoodleCore", package: "Noodle"),
            .product(name: "WindowsPOSIX", package: "WindowsPOSIX", condition: .when(platforms: [.windows])),
        ]),
        // The administrator's tool, asking a running noodled through its control socket.
        .executableTarget(name: "noodlectl", dependencies: [.product(name: "BuildInformation", package: "Product"), "ServerCore", .product(name: "CommandOutput", package: "CommandOutput")]),
        .testTarget(name: "ServerCoreTests", dependencies: [
            "ServerCore",
            .product(name: "NoodleToolConnections", package: "Noodle"),
            .product(name: "TrustedFiles", package: "TrustedFiles"),
            .product(name: "ComputerBridge", package: "Bridge", condition: .when(platforms: [.linux])),
            .product(name: "HubCore", package: "Noodle"),
            .product(name: "NoodleCore", package: "Noodle"),
            .product(name: "NoodleRuntime", package: "Noodle"),
            .product(name: "NoodleHarnessExecution", package: "Noodle"),
            .product(name: "HubWire", package: "HubLink"),
            .product(name: "X509", package: "swift-certificates"),
            .product(name: "HubLink", package: "HubLink"),
            .product(name: "ProductIdentity", package: "Product"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)

#if os(Linux)
// Bots' noodlets, packed for nappletd, and the browsers nbrowserd runs, which only Linux has. Left out of the package
// elsewhere: a platform condition alone still had Windows compile noodlets' code, which doesn't build there.
package.dependencies.append(.package(path: "../Applet/Protocol"))
package.dependencies.append(.package(path: "../Browser/BrowserProtocol"))
for target in package.targets where ["ServerCore", "ServerCoreTests"].contains(target.name) {
    target.dependencies.append(.product(name: "AppletService", package: "Protocol"))
    target.dependencies.append(.product(name: "BrowserBridge", package: "BrowserProtocol"))
}
#endif
