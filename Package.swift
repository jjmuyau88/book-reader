// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BookReader",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "BookReaderCore",
            targets: ["BookReaderCore"]
        ),
        .executable(
            name: "BookReader",
            targets: ["BookReaderApp"]
        )
    ],
    targets: [
        .target(
            name: "BookReaderCore",
            path: "Sources/BookReaderCore"
        ),
        .executableTarget(
            name: "BookReaderApp",
            dependencies: ["BookReaderCore"],
            path: "Sources/BookReaderApp"
        ),
        .testTarget(
            name: "BookReaderCoreTests",
            dependencies: ["BookReaderCore"],
            path: "Tests/BookReaderCoreTests"
        )
    ]
)
