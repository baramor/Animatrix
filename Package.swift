// swift-tools-version:5.9
// This package exists so the engine logic can be unit-tested without an iPad.
// The app itself is built from project.yml and compiles the same Core sources.
import PackageDescription

let package = Package(
    name: "AnimatrixCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "AnimatrixCore", path: "Core"),
        .testTarget(name: "AnimatrixCoreTests", dependencies: ["AnimatrixCore"], path: "CoreTests"),
    ]
)
