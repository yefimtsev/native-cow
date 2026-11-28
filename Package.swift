// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NativeCow",
    platforms: [.macOS(.v26)],
    targets: [
        // Everything lives in the library so tests and Xcode previews can reach it.
        .target(name: "NativeCowKit"),
        .executableTarget(name: "NativeCow", dependencies: ["NativeCowKit"]),
        .testTarget(
            name: "NativeCowKitTests",
            dependencies: ["NativeCowKit"],
            resources: [.copy("Fixtures")]
        )
    ]
)
