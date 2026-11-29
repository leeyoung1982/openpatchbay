// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Patchbay",
    platforms: [.macOS("14.4")],
    products: [
        .library(name: "PatchbayCore", targets: ["PatchbayCore"]),
        .executable(name: "patchbay", targets: ["patchbay"]),
    ],
    targets: [
        .target(name: "PatchbayCore"),
        .executableTarget(name: "patchbay", dependencies: ["PatchbayCore"]),
        .testTarget(name: "PatchbayCoreTests", dependencies: ["PatchbayCore"]),
    ]
)
