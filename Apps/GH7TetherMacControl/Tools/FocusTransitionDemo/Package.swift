// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FocusTransitionDemo",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GH7FocusTransitionDemo", targets: ["GH7FocusTransitionDemo"])],
    targets: [
        .target(name: "FocusDemoCore"),
        .executableTarget(name: "GH7FocusTransitionDemo", dependencies: ["FocusDemoCore"]),
        .testTarget(name: "FocusTransitionDemoTests", dependencies: ["FocusDemoCore"])
    ]
)
