// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReadonlyFlowProbe",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GH7ReadOnlyFlowProbe", targets: ["GH7ReadOnlyFlowProbe"])],
    dependencies: [
        .package(path: "../../../GH7TetherMobile"),
        .package(path: "../../../GH7TetherMacLabA2R")
    ],
    targets: [
        .target(name: "FlowProbeKit", dependencies: [.product(name: "GH7TetherCore", package: "GH7TetherMobile")]),
        .executableTarget(name: "GH7ReadOnlyFlowProbe", dependencies: [
            "FlowProbeKit", .product(name: "GH7MacLabKit", package: "GH7TetherMacLabA2R")
        ]),
        .testTarget(name: "FlowProbeKitTests", dependencies: [
            "FlowProbeKit", .product(name: "GH7TetherCore", package: "GH7TetherMobile")
        ])
    ]
)
