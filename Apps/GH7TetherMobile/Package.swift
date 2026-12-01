// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GH7TetherCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "GH7TetherCore", targets: ["GH7TetherCore"])],
    targets: [
        .target(name: "GH7TetherCore", path: "GH7TetherMobile/Core"),
        .testTarget(name: "GH7TetherCoreTests", dependencies: ["GH7TetherCore"], path: "CoreTests"),
        .target(name: "GH7MobileWireless", dependencies: ["GH7TetherCore"], path: "GH7TetherMobile",
                exclude: ["Core", "Platform", "UI", "Info.plist", "GH7TetherMobileApp.swift",
                          "Wireless/WaveformScope.metal", "Wireless/CinemaOpticalReveal.metal", "Wireless/FocusPeaking.metal", "Wireless/MenuGenieEffect.metal"],
                sources: ["Wireless", "USB"]),
        .testTarget(name: "GH7MobileUSBTests", dependencies: ["GH7MobileWireless", "GH7TetherCore"],
                    path: "USBTests"),
        .testTarget(name: "GH7MobileWirelessTests", dependencies: ["GH7MobileWireless"], path: "WirelessTests"),
        .target(name: "GH7MobilePresentation", dependencies: ["GH7TetherCore"], path: "GH7TetherMobile/UI",
                sources: ["MobileCinemaLayout.swift", "MobileCinemaBootTimeline.swift"]),
        .testTarget(name: "GH7MobilePresentationTests", dependencies: ["GH7MobilePresentation"], path: "PresentationTests")
    ],
    swiftLanguageVersions: [.v5]
)
