// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiveATC",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "LiveATC", targets: ["LiveATC"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "LiveATC",
            dependencies: [],
            path: "Sources/LiveATC",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
