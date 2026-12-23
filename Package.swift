// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DiskMap",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CBulkScan"),
        .target(name: "DiskCore", dependencies: ["CBulkScan"]),
        .executableTarget(name: "DiskMap", dependencies: ["DiskCore"]),
        .executableTarget(name: "scanbench", dependencies: ["DiskCore"]),
        .testTarget(name: "DiskCoreTests", dependencies: ["DiskCore"]),
    ]
)
