// swift-tools-version: 6.0
import PackageDescription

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
        // The wire types Noodle Push takes, which need nothing but swift-crypto.
        .package(path: "../../Push/Wire"),
        // CryptoKit's API where there is no CryptoKit; Push/Wire already takes it.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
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
        /// msquic, loaded when first used, behind the little the link needs: Linux's and Windows's QUIC,
        /// where Apple platforms use Network.framework. Its headers are vendored in `msquic/`, under their MIT
        /// licence. scripts/build-msquic.cmake builds the private TLS dependency for both hosts.
        .target(name: "CNoodleQUIC", exclude: ["msquic/LICENSE"],
                linkerSettings: [.linkedLibrary("bcrypt", .when(platforms: [.windows]))]),
        .target(name: "HubLink", dependencies: ["HubWire", .product(name: "X509", package: "swift-certificates"),
                                                .product(name: "Surface", package: "Surface"),
                                                .product(name: "SurfaceWire", package: "Surface"),
                                                .product(name: "PushWire", package: "Wire"),
                                                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux, .windows])),
                                                .target(name: "CNoodleQUIC", condition: .when(platforms: [.linux, .windows]))]),
        // Written for the Swift 6 language mode, as the apps that show it are.
        .target(name: "HubClient", dependencies: ["HubLink"], swiftSettings: [.swiftLanguageMode(.v6)]),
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
