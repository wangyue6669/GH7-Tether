// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FlowPlaybackProbe",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GH7FlowPlaybackProbe", targets: ["GH7FlowPlaybackProbe"])],
    dependencies: [
        .package(path: "../../../GH7TetherMobile"),
        .package(path: "../../../GH7TetherMacLabA2R")
    ],
    targets: [
        .target(name: "FlowPlaybackKit", dependencies: [.product(name: "GH7TetherCore", package: "GH7TetherMobile")]),
        .executableTarget(name: "GH7FlowPlaybackProbe", dependencies: [
            "FlowPlaybackKit", .product(name: "GH7MacLabKit", package: "GH7TetherMacLabA2R")
        ]),
        .testTarget(name: "FlowPlaybackProbeTests", dependencies: [
            "FlowPlaybackKit", .product(name: "GH7TetherCore", package: "GH7TetherMobile")
        ])
    ]
)
