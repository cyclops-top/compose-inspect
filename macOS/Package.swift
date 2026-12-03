// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ComposeInspect",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ComposeInspectLauncher", targets: ["ComposeInspectApp"]),
        .library(name: "ComposeInspectCore", targets: ["ComposeInspectCore"]),
    ],
    dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.31.1")],
    targets: [
        .target(name: "ComposeInspectCore", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")], resources: [.copy("Collector")]),
        .executableTarget(name: "ComposeInspectApp", dependencies: ["ComposeInspectCore"]),
        .testTarget(name: "ComposeInspectCoreTests", dependencies: ["ComposeInspectCore"]),
        .testTarget(name: "ComposeInspectAppTests", dependencies: ["ComposeInspectApp"]),
    ]
)
