// swift-tools-version: 6.0
import PackageDescription

// Which product an app is, for the code apps share: its name, the identifier its own ones derive from, and its log.
let package = Package(
    name: "Product",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [.library(name: "ProductIdentity", targets: ["ProductIdentity"])],
    targets: [
        .target(name: "ProductIdentity"),
        .testTarget(name: "ProductIdentityTests", dependencies: ["ProductIdentity"]),
    ]
)
