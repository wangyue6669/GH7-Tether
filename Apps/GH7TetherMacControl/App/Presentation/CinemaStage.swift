import Foundation
import GH7MacControlKit
import SwiftUI

struct CinemaStandbyEntrance: Equatable {
    static let hold = 0.74
    let began: TimeInterval
    let motion: CinemaBootMotion

    var duration: TimeInterval { motion == .reduced ? 1.2 : 2.6 }
    var deadline: TimeInterval { began + duration }

    func progress(at uptime: TimeInterval) -> Double {
        if uptime >= deadline { return Self.hold }
        return Self.hold * min(1, max(0, (uptime - began) / duration))
    }
}

struct CinemaStandbyState {
    private(set) var entrance: CinemaStandbyEntrance?
    private(set) var monitorVisible: Bool

    init(monitorVisible: Bool = false) { self.monitorVisible = monitorVisible }

    func standbyArtwork(at uptime: TimeInterval) -> CinemaBootFrame {
        CinemaBootFrame(progress: entrance?.progress(at: uptime) ?? CinemaStandbyEntrance.hold,
                        motion: entrance?.motion ?? .cinematic)
    }

    func usesSharedOrb(heroAvailable: Bool, flightActive: Bool) -> Bool {
        heroAvailable && (monitorVisible || flightActive)
    }

    mutating func replay(at uptime: TimeInterval, motion: CinemaBootMotion) {
        guard !monitorVisible else { return }
        entrance = CinemaStandbyEntrance(began: uptime, motion: motion)
    }

    mutating func finish(_ expected: CinemaStandbyEntrance? = nil) {
        if expected == nil || entrance == expected { entrance = nil }
    }

    mutating func observe(phase: StandbyPhase, hasFrame: Bool) {
        switch phase {
        case .streaming where hasFrame:
            entrance = nil
            monitorVisible = true
        case .disconnected:
            monitorVisible = false
        default: break
        }
    }
}

enum StandbyPhase {
    case disconnected, startingOrStopping, streaming
}

enum CinemaGenie {
    static let midframe = 0.46

    static func duration(opening: Bool) -> TimeInterval { opening ? 0.48 : 0.42 }

    static func usesShader(progress: Double, reducedMotion: Bool) -> Bool {
        !reducedMotion && progress > 0.001 && progress < 0.999
    }
}

enum CinemaCameraIdentity {
    static func modelLabel(_ model: String?) -> String? {
        guard let name = model?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if let model = name.range(of: #"\bDC-[A-Z0-9]+(?:-[A-Z0-9]+)*\b"#,
                                  options: [.regularExpression, .caseInsensitive]) {
            return name[model].uppercased()
        }
        return ["LUMIX", "PANASONIC", "PANASONIC LUMIX"].contains(name.uppercased()) ? nil : name
    }
}

enum CinemaStandbyLayout {
    static let ruleOffset: CGFloat = 16

    static func connectOffset(unit: CGFloat) -> CGFloat { ruleOffset * unit + 18 }
}

struct CinemaStandbyConnection: Identifiable, Equatable {
    var peerID: UUID?
    var name = "相机"

    var id: String { peerID?.uuidString ?? "usb" }
    var transport: CinemaLinkTransport { peerID == nil ? .usb : .wifi }

    static func rows(usbPresent: Bool, usbProductName: String? = nil, peers: [GH7WirelessPeer]) -> [Self] {
        let usb = usbPresent ? [Self(name: CinemaCameraIdentity.modelLabel(usbProductName) ?? "相机")] : []
        return usb + peers.map { Self(peerID: $0.id, name: CinemaCameraIdentity.modelLabel($0.cameraModel) ?? "相机") }
    }
}

enum CinemaWirelessPeerAction: Equatable {
    case connect, disconnectFromMenu, displayOnly

    init(transmitter: Bool, state: GH7WirelessPeerState) {
        if transmitter {
            self = state == .connected ? .disconnectFromMenu : .displayOnly
        } else {
            self = state == .discovered ? .connect : .displayOnly
        }
    }
}

enum CinemaLinkTransport: String, CaseIterable {
    case usb = "cable.connector"
    case wifi

    static func resolution(for height: Int?) -> String {
        guard let height, height > 0 else { return "—" }
        if height >= 720 { return "720p" }
        if height >= 540 { return "540p" }
        return "360p"
    }

    static func latency(for milliseconds: Double?) -> String {
        guard let milliseconds, milliseconds.isFinite, milliseconds >= 0 else { return "—" }
        return String(format: "%.0f ms", milliseconds)
    }
}

struct CinemaLinkHealth {
    static let segmentCount = 12
    let latencySegments: Int
    let cadenceSegments: Int

    init(latency: Double?, framesPerSecond: Double?) {
        latencySegments = Self.segments(pressure: latency.flatMap {
            $0.isFinite && $0 >= 0 ? $0 / 100 : nil
        })
        cadenceSegments = Self.segments(pressure: framesPerSecond.flatMap {
            $0.isFinite && $0 > 0 ? 1 - $0 / 30 : nil
        })
    }

    private static func segments(pressure: Double?) -> Int {
        guard let pressure else { return 0 }
        return max(1, Int((min(1, max(0, pressure)) * Double(segmentCount)).rounded(.up)))
    }
}

enum CinemaConnectionHero: String, CaseIterable {
    case record = "heroRedOrb"
    case camera = "heroModelLabel"
    case cameraGlyph = "heroCameraGlyph"
    case battery = "heroConnectBattery"
    case transport = "heroConnectionTransport"
}

enum CinemaCapsulePrompt: Equatable {
    case connect, devices, connecting(model: String?), recover

    var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .connect, .devices: return "连接"
        case .connecting(let model):
            if let model = CinemaCameraIdentity.modelLabel(model) { return "正在连接 \(model)…" }
            return "正在连接相机…"
        case .recover: return "再试安全断开"
        }
    }

    var glyph: String { self == .recover ? "power" : "cable.connector" }
}

struct CinemaStandbyCapsuleButton<Label: View>: View {
    static var idleWidth: CGFloat { 146 }
    static var height: CGFloat { 42 }
    let label: Label
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            label.contentShape(Capsule())
        }
    }
}

struct CinemaConnectCapsuleFlight {
    let progress: Double
    let reducedMotion: Bool

    private var p: Double { max(0, min(1, progress)) }
    private var exiting: Double { CinemaBootFrame.ease(p, from: 0, to: 0.60) }
    private var entering: Double { CinemaBootFrame.ease(p, from: 0.14, to: 0.72) }
    var connectX: Double { reducedMotion ? 0 : 52 * exiting }
    var connectScale: Double { reducedMotion ? 1 : 1 - 0.08 * exiting }
    var connectOpacity: Double { reducedMotion ? 1 - p : 1 - CinemaBootFrame.ease(p, from: 0.08, to: 0.64) }
    var connectBlur: Double { reducedMotion ? 0 : 3.5 * exiting }
    var batteryX: Double { reducedMotion ? 0 : -48 * (1 - entering) }
    var batteryScale: Double { reducedMotion ? 1 : 0.90 + 0.10 * entering }
    var batteryOpacity: Double { reducedMotion ? p : CinemaBootFrame.ease(p, from: 0.20, to: 0.62) }
    var batteryBlur: Double { reducedMotion ? 0 : 3.5 * (1 - entering) }
    var fill: Double { reducedMotion ? 1 : 0.15 + 0.85 * CinemaBootFrame.ease(p, from: 0.36, to: 0.94) }
    var outlineOpacity: Double { 0.24 - 0.11 * p }
    var backgroundOpacity: Double { 0.055 + 0.010 * p }

    func frame(from start: CGRect, to end: CGRect, horizontalLift: Double = 18,
               verticalLift: Double = 26) -> CGRect {
        let bend = reducedMotion || p == 0 || p == 1 ? 0 : sin(p * .pi)
        let x = start.midX + (end.midX - start.midX) * p - horizontalLift * bend
        let y = start.midY + (end.midY - start.midY) * p - verticalLift * bend
        let width = start.width + (end.width - start.width) * p
        let height = start.height + (end.height - start.height) * p
        return CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }
}
