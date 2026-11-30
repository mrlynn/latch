// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Latch",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Latch", targets: ["Latch"])
    ],
    targets: [
        .executableTarget(
            name: "Latch",
            path: "Sources/Latch"
        ),
        .testTarget(
            name: "LatchTests",
            dependencies: ["Latch"],
            path: "Tests/LatchTests"
        )
    ]
)
