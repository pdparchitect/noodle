// swift-tools-version: 6.0
import PackageDescription

// Noodle Computer on Linux: ncomputerd, the service that runs computers and serves them over the Bridge protocol, and
// ncomputer, which adds, lists and removes them. NComputerKit is their logic, tested on Linux.
let package = Package(
    name: "ComputerLinux",
    products: [
        .executable(name: "ncomputerd", targets: ["ncomputerd"]),
        .executable(name: "ncomputer", targets: ["ncomputer"]),
    ],
    dependencies: [
        .package(path: "../Core"),
        // Linux computers' images, disks and shells, as the Mac makes them.
        .package(path: "../Containers"),
        .package(path: "../Bridge"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
        // As ComputerContainers pins it (#397).
        .package(url: "https://github.com/pdparchitect/containerization.git", revision: "ce3d6ba7212c3238b130691e8c4cfdda42104351"),
    ],
    targets: [
        /// What Swift cannot call itself, as prctl.
        .target(name: "CNComputer"),
        .target(name: "NComputerKit", dependencies: [
            "CNComputer",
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
            "NComputerKit", .product(name: "ComputerService", package: "Core"), .product(name: "ComputerCore", package: "Core"),
        ]),
        .testTarget(name: "NComputerKitTests", dependencies: [
            "NComputerKit",
            .product(name: "ComputerCore", package: "Core"),
            .product(name: "ComputerService", package: "Core"),
            .product(name: "ComputerServiceTesting", package: "Core"),
            .product(name: "ComputerBridge", package: "Bridge"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
