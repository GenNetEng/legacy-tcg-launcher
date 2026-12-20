// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PTCGOLauncher",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LauncherCore", targets: ["LauncherCore"]),
    ],
    targets: [
        .target(name: "LauncherCore"),
        .executableTarget(name: "CoreChecks", dependencies: ["LauncherCore"]),
        .executableTarget(name: "BumpVersion", dependencies: ["LauncherCore"]),
        .executableTarget(name: "PTCGOLauncher", dependencies: ["LauncherCore"]),
    ]
)
