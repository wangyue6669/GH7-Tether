// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReadonlyCardProbe",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GH7ReadOnlyCardProbe", targets: ["GH7ReadOnlyCardProbe"])],
    dependencies: [
        .package(path: "../../../GH7TetherMobile"),
        .package(path: "../../../GH7TetherMacLabA2R")
    ],
    targets: [
        .target(name: "CardProbeKit", dependencies: [.product(name: "GH7TetherCore", package: "GH7TetherMobile")]),
        .executableTarget(name: "GH7ReadOnlyCardProbe", dependencies: [
            "CardProbeKit", .product(name: "GH7MacLabKit", package: "GH7TetherMacLabA2R")
        ]),
        .testTarget(name: "CardProbeKitTests", dependencies: [
            "CardProbeKit", .product(name: "GH7TetherCore", package: "GH7TetherMobile")
        ])
    ],
    swiftLanguageVersions: [.v5]
)
