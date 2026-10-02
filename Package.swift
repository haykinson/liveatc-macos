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
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "0.18.0")
    ],
    targets: [
        .executableTarget(
            name: "LiveATC",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift")
            ],
            path: "Sources/LiveATC",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
