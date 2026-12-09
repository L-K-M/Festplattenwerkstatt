// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Festplattenwerkstatt",
    platforms: [.macOS(.v26)],
    products: [.library(name: "StorageCore", targets: ["StorageCore"])],
    targets: [
        .target(name: "ToolProcess"),
        .target(name: "StorageCore", dependencies: ["ToolProcess"]),
        .testTarget(name: "StorageCoreTests", dependencies: ["StorageCore", "ToolProcess"])
    ]
)
