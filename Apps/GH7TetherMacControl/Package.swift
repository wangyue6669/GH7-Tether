// swift-tools-version: 5.9
import PackageDescription

let appOnlySources = [
    "AIAssistantOverlayView.swift", "AISettingsView.swift",
    "CinemaActionRail.swift", "CinemaBootSplashView.swift", "CinemaHUD.swift",
    "CinemaMenuLayer.swift", "CinemaStyle.swift", "ControlAppAudit.swift", "ControlShowcase.swift",
    "ControlView.swift", "DiagnosticsDrawer.swift", "FocusRockerBar.swift", "FramingGuidesOverlay.swift",
    "MacControlApp.swift", "MacFlowPlaybackView.swift", "MacStandbyUSBProbe.swift", "MenuGenieEffect.metal", "ParameterDialBar.swift", "MenuGenieSnapshot.swift",
    "FocusPeaking.metal", "OpticalLoupeOverlay.swift", "LiveHistogramView.swift", "LaserTallyOverlay.swift",
    "ShutterCaptureOverlay.swift", "OpticalGauges.swift", "WirelessCapsuleView.swift", "RecordingFormatSheet.swift", "RecordingFormatFixtures"
]

let package = Package(
    name: "GH7TetherMacControl",
    platforms: [.macOS(.v14)],
    products: [.library(name: "GH7MacControlKit", targets: ["GH7MacControlKit"])],
    dependencies: [
        .package(path: "../GH7TetherMobile"),
        .package(path: "../GH7TetherMacLabA2R")
    ],
    targets: [
        .target(name: "GH7MacControlKit", dependencies: [
            .product(name: "GH7TetherCore", package: "GH7TetherMobile"),
            .product(name: "GH7MacLabKit", package: "GH7TetherMacLabA2R")
        ]),
        .target(name: "GH7ControlPresentation", dependencies: ["GH7MacControlKit"], path: "App",
                exclude: appOnlySources + ["MenuRetinaEnhancer.swift"], sources: ["Presentation", "CinemaGateTransition.swift", "GH7WorkflowViews.swift"]),
        .target(name: "GH7MenuRendering", path: "App",
                exclude: appOnlySources + ["Presentation", "CinemaGateTransition.swift", "GH7WorkflowViews.swift"], sources: ["MenuRetinaEnhancer.swift"]),
        .testTarget(name: "GH7ControlPresentationTests", dependencies: [
            "GH7ControlPresentation", "GH7MacControlKit", "GH7MenuRendering"
        ]),
        .testTarget(name: "GH7MacControlKitTests", dependencies: [
            "GH7MacControlKit", "GH7ControlPresentation",
            .product(name: "GH7TetherCore", package: "GH7TetherMobile")
        ])
    ],
    swiftLanguageVersions: [.v5]
)
