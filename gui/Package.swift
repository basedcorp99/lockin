// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LockinGUI",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "LockinCore", targets: ["LockinCore"]),
        .executable(name: "LockinApp", targets: ["LockinApp"])
    ],
    targets: [
        .target(
            name: "LockinCore",
            path: "Sources/LockinCore"
        ),
        .executableTarget(
            name: "LockinApp",
            dependencies: ["LockinCore"],
            path: "Sources/LockinApp"
        ),
        .testTarget(
            name: "LockinCoreTests",
            dependencies: ["LockinCore"],
            path: "Tests/LockinCoreTests"
        )
    ]
)
