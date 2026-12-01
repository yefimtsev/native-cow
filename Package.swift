// swift-tools-version: 6.2
import PackageDescription

/// The pre-commit hook and CI stop on a lint warning; a compiler warning has to stop them too.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "NativeCow",
    platforms: [.macOS(.v26)],
    targets: [
        // Everything lives in the library so tests and Xcode previews can reach it.
        .target(name: "NativeCowKit", swiftSettings: strict),
        .executableTarget(name: "NativeCow", dependencies: ["NativeCowKit"], swiftSettings: strict),
        .testTarget(
            name: "NativeCowKitTests",
            dependencies: ["NativeCowKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: strict
        )
    ]
)
