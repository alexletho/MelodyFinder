// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "MelodyCore"),
    .executableTarget(name: "melodycheck", dependencies: ["MelodyCore"]),
    .testTarget(name: "MelodyCoreTests", dependencies: ["MelodyCore"]),
]
#if os(macOS)
targets.append(.executableTarget(name: "MelodyFinder", dependencies: ["MelodyCore"]))
#endif

let package = Package(name: "MelodyFinder", platforms: [.macOS(.v14)], targets: targets)
