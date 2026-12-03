import CoreGraphics
import GH7MacControlKit
import ImageIO
import SwiftUI

struct WirelessCapsuleShowcase {
    let transmitter: Bool
    let peers: [GH7WirelessPeer]
    var expanded = true
    var transmitting = true
}

struct WirelessCapsuleView: View {
    static let railWidth: CGFloat = 30
    static let panelWidth: CGFloat = 276

    let expanded: Bool
    let transmitter: Bool
    let active: Bool
    let transmitting: Bool
    let peers: [GH7WirelessPeer]
    var error: String? = nil
    let toggle: () -> Void
    let toggleTransmission: () -> Void
    let connect: (GH7WirelessPeer) -> Void
    let disconnect: (GH7WirelessPeer) -> Void
    let changePermission: (GH7WirelessPeer) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveringHandle = false
    private let blue = Color(red: 45 / 255, green: 127 / 255, blue: 249 / 255)
    private var roleMotion: Animation { reduceMotion ? CinemaMotion.fade : .spring(response: 0.36, dampingFraction: 0.78) }

    var body: some View {
        HStack(spacing: 4) {
            railButton
            if expanded {
                capsule
                    .transition(reduceMotion ? .opacity : .offset(x: -8)
                        .combined(with: .scale(scale: 0.95, anchor: .leading)).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? CinemaMotion.fade : .spring(response: 0.32, dampingFraction: 0.84), value: expanded)
    }

    private var railButton: some View {
        let emphasized = hoveringHandle || expanded
        let title = expanded ? "收起无线连接" : "展开无线连接"
        return Button(action: toggle) {
            CinemaWirelessSignalDot(tint: blue, active: active, transmitting: transmitter && transmitting,
                                    size: 6, idleOpacity: emphasized ? 0.86 : 0.58)
                .frame(width: 20, height: 46)
                .background(emphasized ? blue.opacity(0.12) : .white.opacity(0.055), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(emphasized ? blue.opacity(0.66) : .white.opacity(0.16), lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hoveringHandle = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: emphasized)
        .help("无线图传")
        .accessibilityLabel(title)
        .accessibilityValue(active ? (transmitter ? "正在发射" : "已连接") : "未连接")
        .frame(width: Self.railWidth)
    }

    private var capsule: some View {
        let compact = peers.isEmpty && error == nil
        return VStack(alignment: .leading, spacing: 12) {
            if transmitter {
                transmissionControl
                    .frame(maxWidth: compact ? nil : .infinity)
            }
            if !peers.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 7) {
                        ForEach(peers) { peer in
                            device(peer)
                        }
                    }
                    .frame(minWidth: 240, alignment: peers.count <= 2 ? .center : .leading)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(peers.count > 3 ? .visible : .hidden)
            } else if !transmitter && error == nil {
                HStack(spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(blue)
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    ProgressView().progressViewStyle(.circular).controlSize(.small).tint(blue)
                }
                .padding(.horizontal, 4)
                .frame(height: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在查找无线主机")
                .help("正在查找无线主机")
            }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(CinemaColor.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 8 : 18)
        .frame(width: compact ? nil : Self.panelWidth)
        .fixedSize(horizontal: compact, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: 22)
                .fill(.ultraThinMaterial)
                .overlay { RoundedRectangle(cornerRadius: 22).fill(Color(red: 16 / 255, green: 18 / 255, blue: 22 / 255).opacity(0.88)) }
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.12), lineWidth: 1) }
                .shadow(color: .black.opacity(0.72), radius: 24, y: 12)
        }
    }

    private var transmissionControl: some View {
        CinemaWirelessTransmissionButton(transmitting: transmitting, tint: blue, hitHeight: 28,
                                         action: toggleTransmission)
    }

    private func device(_ peer: GH7WirelessPeer) -> some View {
        let connected = peer.state == .connected
        let master = peer.permission == .master
        let symbol: String
        switch peer.kind {
        case .iphone: symbol = "iphone"
        case .ipad: symbol = "ipad"
        case .mac: symbol = "laptopcomputer"
        @unknown default: symbol = "display"
        }

        let avatar = Circle().fill(connected ? (master ? blue : CinemaColor.ink) : .white.opacity(0.08))
            .frame(width: 56, height: 56)
            .shadow(color: connected ? (master ? blue.opacity(0.42) : .white.opacity(0.15)) : .clear, radius: 8, y: 4)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(connected && !master ? Color.black : CinemaColor.ink)
            }
            .overlay {
                if peer.state == .connecting {
                    ProgressView().progressViewStyle(.circular).tint(blue)
                        .scaleEffect(1.7).allowsHitTesting(false)
                }
            }
            .animation(roleMotion, value: peer.permission)
            .modifier(WirelessRolePulse(permission: peer.permission, tint: blue, enabled: connected && !reduceMotion))
            .contentShape(Circle())

        let action = CinemaWirelessPeerAction(transmitter: transmitter, state: peer.state)
        return VStack(spacing: 5) {
            switch action {
            case .connect:
                Button { connect(peer) } label: { avatar }
                    .buttonStyle(.plain)
                    .accessibilityLabel("连接 \(peer.name)")
            case .disconnectFromMenu:
                avatar
                    .accessibilityLabel(peer.name)
                    .contextMenu {
                        Button("断开连接", role: .destructive) { disconnect(peer) }
                    }
            case .displayOnly:
                avatar.accessibilityHidden(true)
            }
            Text(peer.name)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .help(peer.name)
            if connected {
                if transmitter {
                    Button { changePermission(peer) } label: { permissionLabel(master, canChange: true) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(master ? "改为监看权限" : "授予主控权限")
                } else {
                    permissionLabel(master, canChange: false)
                }
            } else {
                Text(peer.state == .connecting ? "连接中" : (action == .connect ? "轻点连接" : "等待连接"))
                    .font(.system(size: 9)).foregroundStyle(CinemaColor.muted)
            }
        }
        .frame(width: peers.count == 1 ? 100 : 75)
    }

    private func permissionLabel(_ master: Bool, canChange: Bool) -> some View {
        HStack(spacing: 3) {
            Text(master ? "主控" : "监看").contentTransition(.opacity)
            if canChange {
                Image(systemName: "arrow.left.arrow.right")
                    .rotationEffect(.degrees(master && !reduceMotion ? 180 : 0))
            }
        }
        .font(.system(size: 9.5, weight: .semibold))
        .foregroundStyle(master ? blue : CinemaColor.ink)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(master ? blue.opacity(0.18) : .white.opacity(0.1), in: Capsule())
        .overlay { Capsule().strokeBorder(master ? blue.opacity(0.44) : .white.opacity(0.12), lineWidth: 0.5) }
        .animation(roleMotion, value: master)
    }
}

private struct WirelessRolePulse: ViewModifier {
    let permission: GH7WirelessPermission
    let tint: Color
    let enabled: Bool

    private enum Phase: CaseIterable {
        case idle, rise, dissipate
    }

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.phaseAnimator(Phase.allCases, trigger: permission) { avatar, phase in
                avatar
                    .scaleEffect(phase == .rise ? 1.08 : 1)
                    .overlay {
                        Circle()
                            .strokeBorder(tint.opacity(phase == .rise ? 0.62 : 0), lineWidth: 1.2)
                            .scaleEffect(phase == .dissipate ? 1.32 : 1.04)
                            .allowsHitTesting(false)
                    }
            } animation: { phase in
                switch phase {
                case .idle, .rise: .spring(response: 0.36, dampingFraction: 0.78)
                case .dissipate: .easeOut(duration: 0.24)
                }
            }
        } else {
            content
        }
    }
}

struct WirelessCameraSnapshot: Codable, Sendable {
    let model: String?
    let firmware: String?
    let fps: Double
    let recordingFormat: GH7RecordingFormat?
    let recordingCatalog: GH7RecordingFormatCatalog?
    let recordingFilter: GH7RecordingFilterState?
    let switchingRecordingFormat: Bool
    let recordingFormatNotice: String?
    let canChangeRecordingFormat: Bool
    let jpegBytes: Int?
    let audioLevel: GH7AudioLevel?
    let usbMode: GH7USBMode?
    let cameraMenuSupported: Bool?
    let parameters: [UInt32: UInt32]
    let capabilities: [UInt32: GH7Capability]
    let body: GH7BodyState
    let menu: Bool
    let workflow: GH7WorkflowSnapshot?
    let opticalFocus: GH7OpticalFocusState?
    let opticalMagnifyActive: Bool?
    let switchingQuality: Bool?
    let recordingStart: Date?
    let videoShutterMode: Bool
    let error: String?

    init(_ control: ControlDisplay) {
        model = control.model
        firmware = control.firmware
        fps = control.fps
        recordingFormat = control.recordingFormat
        recordingCatalog = control.recordingCatalog
        recordingFilter = control.recordingFilter
        switchingRecordingFormat = control.switchingRecordingFormat
        recordingFormatNotice = control.recordingFormatNotice
        canChangeRecordingFormat = control.canChangeRecordingFormat
        jpegBytes = control.previewJPEGBytes
        audioLevel = control.audioLevel
        usbMode = control.usbMode
        cameraMenuSupported = control.cameraMenuSupported
        parameters = Dictionary(uniqueKeysWithValues: control.parameters.map { ($0.key.rawValue, $0.value) })
        capabilities = Dictionary(uniqueKeysWithValues: control.capabilities.map { ($0.key.rawValue, $0.value) })
        body = control.body
        menu = control.menu
        workflow = control.workflow
        opticalFocus = control.opticalFocus
        opticalMagnifyActive = control.opticalMagnifyActive
        switchingQuality = control.switchingQuality
        recordingStart = control.recordingStart
        videoShutterMode = control.videoShutterMode
        error = control.error
    }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 512 * 1024, let value = try? JSONDecoder().decode(Self.self, from: data),
              (0...120).contains(value.fps), value.workflow?.valid != false, value.opticalFocus?.valid != false,
              value.capabilities.values.allSatisfy({ $0.choices.count <= 1024 }),
              batteryIsValid(value.body),
              (value.recordingCatalog?.entries.count ?? 0) <= 512,
              value.recordingCatalog?.entries.allSatisfy({
                  (0...8192).contains($0.resolution.width) && (0...8192).contains($0.resolution.height) &&
                      (1...120_000).contains($0.rateRaw & 0x7fff_ffff)
              }) != false else { return nil }
        return value
    }

    private static func batteryIsValid(_ state: GH7BodyState) -> Bool {
        state.batteryPercent.map { (0...100).contains($0) } ?? true
    }

    func display(frame: CGImage?, peer: GH7WirelessPeer) -> ControlDisplay {
        var control = ControlDisplay.empty
        control.phase = .streaming
        control.model = model
        control.firmware = firmware
        control.frame = frame
        control.fps = fps
        control.recordingFormat = recordingFormat
        control.recordingCatalog = recordingCatalog
        control.recordingFilter = recordingFilter
        control.switchingRecordingFormat = switchingRecordingFormat
        control.recordingFormatNotice = recordingFormatNotice
        control.canChangeRecordingFormat = canChangeRecordingFormat && peer.permission == .master
        control.previewRTTMilliseconds = peer.rttMilliseconds
        control.previewJPEGBytes = jpegBytes
        control.audioLevel = audioLevel
        control.usbMode = usbMode
        control.remoteMenuCapability = cameraMenuSupported
        for (tag, value) in parameters {
            if let key = GH7ControlParameter(rawValue: tag) { control.parameters[key] = value }
        }
        for (tag, value) in capabilities {
            if let key = GH7ControlParameter(rawValue: tag) { control.capabilities[key] = value }
        }
        control.body = body
        control.menu = menu
        control.workflow = workflow
        control.opticalFocus = opticalFocus
        control.opticalMagnifyActive = opticalMagnifyActive ?? false
        control.opticalMagnifySupported = opticalMagnifyActive != nil
        control.switchingQuality = switchingQuality ?? false
        control.recordingStart = recordingStart
        control.videoShutterMode = videoShutterMode
        control.error = error.map { GH7UserNotice.plain($0, fallback: "无线连接暂不可用，请检查网络后重试。") }
        return control
    }
}

@MainActor final class WirelessPreview: ObservableObject {
    @Published private(set) var frame: CGImage?
    private(set) var fps = 0.0
    private(set) var jpegBytes: Int?
    private var frameTimes: [TimeInterval] = []
    private var pending: Data?
    private var decoder: Task<Void, Never>?
    private var generation = UUID()

    func receive(_ jpeg: Data) {
        pending = jpeg
        guard decoder == nil else { return }
        let ticket = generation
        decoder = Task { [weak self] in
            while let self, self.generation == ticket, let next = self.pending {
                self.pending = nil
                let decoded = await Task.detached(priority: .userInitiated) { Self.decodeJPEG(next) }.value
                guard self.generation == ticket else { return }
                if let decoded {
                    let time = ProcessInfo.processInfo.systemUptime
                    self.frameTimes.append(time)
                    self.frameTimes.removeAll { time - $0 > 2 }
                    if let first = self.frameTimes.first, time > first {
                        self.fps = Double(self.frameTimes.count - 1) / (time - first)
                    }
                    self.jpegBytes = next.count
                    self.frame = decoded
                }
            }
            if self?.generation == ticket { self?.decoder = nil }
        }
    }

    func reset() {
        generation = UUID()
        pending = nil
        decoder?.cancel()
        decoder = nil
        frameTimes.removeAll()
        fps = 0
        jpegBytes = nil
        frame = nil
    }

    private nonisolated static func decodeJPEG(_ bytes: Data) -> CGImage? {
        guard bytes.count <= 8 * 1024 * 1024, bytes.starts(with: [0xFF, 0xD8]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 8_388_608 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
