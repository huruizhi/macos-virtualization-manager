// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VirtualizationManager",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "VirtualizationManager", targets: ["VMBar"])],
    targets: [
        .target(name: "VMCore"),
        .executableTarget(name: "VMBar", dependencies: ["VMCore"]),
        .testTarget(name: "VMCoreTests", dependencies: ["VMCore"])
    ]
)
