// swift-tools-version:6.0
import PackageDescription

let mode: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Corefin",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.1")],
    targets: [
        .target(name: "JellyfinCore", swiftSettings: mode),
        .executableTarget(name: "Corefin",
                          dependencies: ["JellyfinCore", .product(name: "MPVKit", package: "MPVKit")],
                          swiftSettings: mode),
        .testTarget(name: "JellyfinCoreTests", dependencies: ["JellyfinCore"], swiftSettings: mode),
    ]
)
