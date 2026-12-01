// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "GH7TetherMacLab", platforms: [.macOS(.v14)],
    products: [.library(name: "GH7MacLabKit", targets: ["GH7MacLabKit"]),
               .executable(name: "gh7-mac-lab", targets: ["GH7MacLabCLI"])],
    dependencies: [.package(path: "../GH7TetherMobile")],
    targets: [.target(name: "GH7MacLabKit", dependencies: [.product(name: "GH7TetherCore", package: "GH7TetherMobile")]),
              .executableTarget(name: "GH7MacLabCLI", dependencies: ["GH7MacLabKit"]),
              .testTarget(name: "GH7MacLabKitTests", dependencies: ["GH7MacLabKit"])],
    swiftLanguageVersions: [.v5])
