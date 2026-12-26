// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SettingsUI",
    platforms: [.macOS(.v15)],
    products: [.library(name: "NoodleSettingsUI", targets: ["NoodleSettingsUI"])],
    dependencies: [.package(path: "../Product")],
    targets: [
        .target(name: "NoodleSettingsUI", dependencies: [.product(name: "ProductIdentity", package: "Product")]),
        .testTarget(name: "NoodleSettingsUITests", dependencies: ["NoodleSettingsUI"])
    ],
    swiftLanguageModes: [.v5]
)
