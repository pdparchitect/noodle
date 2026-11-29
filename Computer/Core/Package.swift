// swift-tools-version: 6.0
import PackageDescription

// What a computer is and keeps, shared by Noodle Computer on the Mac and ncomputerd on Linux, and tested on both.
let package = Package(
    name: "ComputerCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ComputerCore", targets: ["ComputerCore"])],
    dependencies: [
        .package(path: "../../Shared/Wallpaper"),
        // CryptoKit where there is none, as on Linux.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: [
        .target(name: "ComputerCore", dependencies: [
            .product(name: "NoodleWallpaperCore", package: "Wallpaper"),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ], resources: [.process("Resources")]),
        .testTarget(name: "ComputerCoreTests", dependencies: ["ComputerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
