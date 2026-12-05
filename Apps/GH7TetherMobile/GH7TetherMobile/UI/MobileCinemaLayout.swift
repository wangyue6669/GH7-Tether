import CoreGraphics
import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

struct MobileCinemaLayout: Equatable {
    let tablet: Bool
    let containerSize: CGSize
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let topInset: CGFloat

    init(tablet: Bool, size: CGSize? = nil, leadingInset: CGFloat = 0,
         trailingInset: CGFloat = 0, topInset: CGFloat = 0) {
        self.tablet = tablet
        self.containerSize = size ?? CGSize(width: tablet ? 1376 : 750, height: tablet ? 1032 : 402)
        self.leadingInset = max(0, leadingInset)
        self.trailingInset = max(0, trailingInset)
        self.topInset = max(0, topInset)
    }

    var monitorWidth: CGFloat { max(0, containerSize.width - cameraRailWidth - navigatorRailWidth) }
    var twoRowHUD: Bool { monitorWidth < 590 }
    var compactHUD: Bool { monitorWidth < 820 }
    var hudSpacing: CGFloat { compactHUD ? 3 : 12 }
    var hudHeight: CGFloat { twoRowHUD ? 70 : tablet ? 48 : 40 }
    var dockHeight: CGFloat { tablet ? 60 : 48 }
    var bezelWidth: CGFloat { 30 }
    var cameraRailWidth: CGFloat { tablet && containerSize.width >= 620 ? 54 : 48 }
    var navigatorRailWidth: CGFloat { tablet && containerSize.width >= 620 ? 50 : 44 }
    var restoreTopPadding: CGFloat { max(12, topInset) }
    var restoreTrailingPadding: CGFloat { max(12, trailingInset) }

    struct Dock: Equatable {
        let waveformWidth: CGFloat
        let storageWidth: CGFloat
        let linkWidth: CGFloat
        let waveformHeight: CGFloat
        let cardHeight: CGFloat
        let inset: CGFloat
        let gap: CGFloat

        var minimumWidth: CGFloat { waveformWidth + storageWidth + linkWidth + inset * 2 + gap * 2 }
    }

    func dock(expanded: Bool) -> Dock {
        let comfortable = monitorWidth >= 820
        let inset: CGFloat = comfortable ? 15 : monitorWidth >= 440 ? 9 : 5
        let gap: CGFloat = comfortable ? 20 : monitorWidth >= 440 ? 8 : 4
        let budget = max(0, monitorWidth - inset * 2 - gap * 2)
        let storage = min(comfortable ? 174 : 132, budget * 0.29)
        let link = min(comfortable ? 178 : 132, budget * 0.34)
        let waveform = min(expanded ? (tablet ? 430 : 233) : (comfortable ? 178 : 132),
                           max(0, budget - storage - link))
        return Dock(waveformWidth: waveform, storageWidth: storage, linkWidth: link,
                    waveformHeight: expanded ? (tablet ? 154 : 96) : dockHeight,
                    cardHeight: dockHeight, inset: inset, gap: gap)
    }

    func fittedImage(in viewport: CGSize, frame: CGSize) -> CGRect {
        guard viewport.width > 0, viewport.height > 0, frame.width > 0, frame.height > 0 else { return .zero }
        let factor = min(viewport.width / frame.width, viewport.height / frame.height)
        let width = frame.width * factor
        let height = frame.height * factor
        return CGRect(x: (viewport.width - width) / 2, y: (viewport.height - height) / 2, width: width, height: height)
    }

    func focus(at location: CGPoint, in image: CGRect) -> (x: UInt16, y: UInt16)? {
        guard !image.isEmpty, image.contains(location) else { return nil }
        return (quantize((location.x - image.minX) / image.width), quantize((location.y - image.minY) / image.height))
    }

    private func quantize(_ unit: CGFloat) -> UInt16 {
        UInt16(min(999, max(0, (unit * 999).rounded())))
    }
}

enum MobileCinemaHero: String, CaseIterable {
    case redOrb, cameraGlyph, connectBattery, transport
}

enum MobileCinemaTransport: String, CaseIterable {
    case cable, wifi

    var symbol: String { self == .cable ? "cable.connector" : "wifi" }

    static func quality(forHeight height: Int?) -> String {
        guard let height, height > 0 else { return "—" }
        if height >= 700 { return "720p" }
        if height >= 480 { return "540p" }
        return "360p"
    }

    static func latency(_ milliseconds: Double?) -> String {
        guard let milliseconds, milliseconds.isFinite, (0...60_000).contains(milliseconds) else { return "—" }
        return String(format: "%.0f ms", milliseconds)
    }
}

enum MobileLinkHealth {
    static func litSegments(pressure: Double?) -> Int {
        guard let pressure, pressure.isFinite else { return 0 }
        return Int((min(1, max(0, pressure)) * 12).rounded())
    }

    static func reserves(remaining: UInt32?, reference: UInt32) -> CGFloat {
        guard let remaining, remaining < UInt32.max - 1, reference > 0 else { return 0 }
        return min(1, CGFloat(remaining) / CGFloat(reference))
    }
}

struct MobileFormatPanelIdentity<Catalog: Equatable, Filter: Equatable>: Equatable {
    let catalog: Catalog?
    let filter: Filter?
    let switching: Bool
    let notice: String?
    let summary: String?
    let recording: Bool
}

enum CinemaDialStep: Int {
    case previous = -1
    case next = 1


}

struct CinemaExposureDial {
    let choices: [UInt32]
    let selected: UInt32?

    let domain: GH7DialValueDomain

    init(choices: [UInt32], selected: UInt32?, domain: GH7DialValueDomain = .discrete) {
        self.choices = choices
        self.selected = selected
        self.domain = domain
    }

    func index(of value: UInt32?) -> Int? {
        domain.nearestIndex(to: value, in: choices)
    }

    func value(at fraction: Double) -> UInt32? {
        guard fraction.isFinite, !choices.isEmpty else { return nil }
        let position = min(1, max(0, fraction)) * Double(choices.count - 1)
        return choices[Int(position.rounded())]
    }

    func commit(_ value: UInt32?) -> UInt32? {
        guard let value, value != selected, choices.contains(value) else { return nil }
        return value
    }

    func slider(at fraction: Double, released: Bool) -> (preview: UInt32?, write: UInt32?) {
        let target = value(at: fraction)
        return released ? (nil, commit(target)) : (target, nil)
    }

    func step(_ direction: CinemaDialStep) -> UInt32? {
        guard let index = index(of: selected) else {
            guard domain == .discrete else { return nil }
            return direction == .next ? choices.first : choices.last
        }
        let next = index + direction.rawValue
        return choices.indices.contains(next) ? choices[next] : nil
    }


}

enum CinemaWhiteBalanceMode: String, CaseIterable {
    case kelvin = "色温 K"
    case preset = "预设"

    static func resolved(current: UInt32?, kelvin: Bool, preset: Bool) -> Self {
        let effectiveKelvin = current.map { (0x8010...0x8013).contains($0) } ?? false
        if kelvin && (effectiveKelvin || !preset) { return .kelvin }
        return .preset
    }
}

struct CinemaBarrelMotion {
    static let pointsPerStop = 88.0
    static let maximumGlideStops = 2.5
    private(set) var position: Double
    private(set) var editing = false

    private(set) var hasReference: Bool

    init(index: Int?) {
        position = Double(index ?? 0)
        hasReference = index != nil
    }

    func detent(count: Int) -> Int? {
        guard hasReference, count > 0 else { return nil }
        return Int(max(0, min(Double(count - 1), position.rounded())))
    }

    mutating func preview(_ proposed: Double, count: Int) {
        guard hasReference, count > 0, proposed.isFinite else { return }
        let maximum = Double(count - 1)
        position = Self.rubberBand(proposed, maximum: maximum)
        editing = true
    }

    static func rubberBand(_ proposed: Double, maximum: Double) -> Double {
        let edge = min(maximum, max(0, proposed))
        let excess = proposed - edge
        return edge + 0.66 * excess / (1.7 + abs(excess))
    }

    static func glideTravel(from position: Double, projectedPoints: Double) -> Double? {
        GH7DialKinetics.coastTravel(from: position, projectedPoints: projectedPoints, pointsPerStop: pointsPerStop,
                                   maximumStops: maximumGlideStops)
    }

    static func glidePosition(start: Double, projectedTravel: Double, elapsed: Double) -> Double {
        start + projectedTravel * (1 - exp(-5.4 * max(0, elapsed)))
    }

    mutating func snap(using dial: CinemaExposureDial) -> UInt32? {
        guard editing, let index = detent(count: dial.choices.count) else { return nil }
        editing = false
        position = Double(index)
        return dial.commit(dial.choices[index])
    }

    mutating func synchronize(index: Int?, count: Int = .max) {
        guard !editing, count > 0 else { return }
        if let index {
            position = Double(index)
            hasReference = true
        }
        position = min(Double(count - 1), max(0, position))
    }

    mutating func reset(index: Int?, count: Int) {
        editing = false
        synchronize(index: index, count: count)
    }

    static func projection(delta: Double) -> (x: Double, y: Double, rotation: Double, scale: Double, opacity: Double) {
        let angle = max(-68, min(68, delta * 24))
        let focus = GH7DialKinetics.barrelFocus(delta: delta)
        return (sin(angle * .pi / 180) * 168, 0, angle, focus.scale, focus.opacity)
    }
}

enum MobileCinemaText {
    static func shutterSpeed(_ raw: UInt32) -> String {
        guard raw != 0, raw < UInt32.max - 1 else { return "—" }
        let value = (Double(raw & 0x7fff_ffff) / 1_000)
            .formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...3)))
        return raw & 0x8000_0000 == 0 ? "1/\(value)" : "\(value)″"
    }
}

struct MobileDialDimensions {
    let compact: Bool
    var maximumWidth: CGFloat { compact ? 376 : 492 }
    var opticalGauge: CGFloat { compact ? 40 : 54 }
    var divider: CGFloat { compact ? 34 : 46 }
    var track: CGFloat { compact ? 54 : 74 }
    var labelType: CGFloat { 22 }
    var baseline: CGFloat { compact ? 42 : 58 }
    var needle: CGFloat { compact ? 13 : 16 }
}

enum MobileLaserGeometry {
    static func vertices(in image: CGRect, inset: CGFloat = 1.25) -> [[CGPoint]] {
        let rect = image.insetBy(dx: inset, dy: inset)
        let origin = CGPoint(x: rect.maxX, y: rect.midY)
        let end = CGPoint(x: rect.minX, y: rect.midY)
        return [rect.minY, rect.maxY].map { y in
            [origin, CGPoint(x: rect.maxX, y: y), CGPoint(x: rect.minX, y: y), end]
        }
    }
}

enum CinemaGuide: Int, CaseIterable {
    case off, thirds, scope, safe, cross, video

    var next: Self { Self(rawValue: (rawValue + 1) % 4) ?? .off }

    var label: String {
        switch self {
        case .off: return "参考线已关闭"
        case .thirds: return "三分构图线"
        case .scope: return "2.39:1 电影遮幅"
        case .safe: return "90% 安全框"
        case .cross: return "中心十字"
        case .video: return "16:9 取景框"
        }
    }

    func area(in image: CGRect) -> CGRect {
        switch self {
        case .off, .thirds, .cross:
            return image
        case .scope:
            let width = min(image.width, image.height * 2.39)
            let height = width / 2.39
            return CGRect(x: image.midX - width / 2, y: image.midY - height / 2, width: width, height: height)
        case .video:
            let width = min(image.width, image.height * (16.0 / 9))
            let height = width * (9.0 / 16)
            return CGRect(x: image.midX - width / 2, y: image.midY - height / 2, width: width, height: height)
        case .safe:
            return image.insetBy(dx: image.width * 0.05, dy: image.height * 0.05)
        }
    }
}

enum MobileWirelessAvatarRole: Equatable {
    case receiving, transmitting
    var offersDisconnectMenu: Bool { self == .transmitting }
}

enum MobileDockMeterFace: Hashable {
    case link, audio

    static let titleHeight: CGFloat = 12
    static let labelWidth: CGFloat = 18
    static let rowHeight: CGFloat = 8
    static let lampHeight: CGFloat = 3.5
    static let lampCount = 12

    var rowLabels: [String] {
        switch self {
        case .link: return ["ms", "fps"]
        case .audio: return ["L", "R"]
        }
    }
}

enum MobileGenieTiming {
    static let showcase = 0.46
    static func duration(opening: Bool) -> TimeInterval { opening ? 0.48 : 0.42 }
    static func usesShader(progress: Double, reducedMotion: Bool) -> Bool {
        !reducedMotion && progress > 0.001 && progress < 0.999
    }
}

enum MobilePeakingColor: String, CaseIterable, Identifiable {
    case red = "红"
    case amber = "黄"
    case blue = "蓝"
    case green = "绿"
    case white = "白"

    var id: Self { self }

    var rgba: SIMD4<Float> {
        switch self {
        case .green: return SIMD4(48.0 / 255, 209.0 / 255, 88.0 / 255, 0.89)
        case .red: return SIMD4(1, 59.0 / 255, 48.0 / 255, 0.89)
        case .amber: return SIMD4(245.0 / 255, 184.0 / 255, 46.0 / 255, 0.89)
        case .blue: return SIMD4(45.0 / 255, 127.0 / 255, 249.0 / 255, 0.89)
        case .white: return SIMD4(1, 1, 1, 0.89)
        }
    }
}

struct MobileMonitorPresentation: Equatable {
    var clean = false
    var showsChrome: Bool { !clean }
    var showsRestore: Bool { clean }
}

enum MobileDisplayWakePolicy {
    static func shouldHold(enabled: Bool, offline: Bool, foreground: Bool,
                           monitoring: Bool, recording: Bool, transmitting: Bool) -> Bool {
        enabled && !offline && foreground && (monitoring || recording || transmitting)
    }
}


enum MobileMediaRoute {
    static func showsMonitor(connected: Bool, showcaseLive: Bool, mediaOpen: Bool) -> Bool {
        connected || showcaseLive || mediaOpen
    }

    static func showsConnectionRail(connected: Bool, showcaseLive: Bool) -> Bool {
        connected || showcaseLive
    }
}

enum MobileCacheLabels {
    static func size(_ bytes: Int64) -> String {
        bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "0 KB"
    }

    static func recordedAt(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

enum MobileMonitorKey: String {
    case guides = "g", peaking = "p", menu = "m", fullscreen = "h", record = "r", space = " "

    func allowed(canWrite: Bool, menuOpen: Bool, overlayOpen: Bool) -> Bool {
        guard !overlayOpen else { return false }
        switch self {
        case .record, .space: return canWrite && !menuOpen
        case .menu: return canWrite
        default: return !menuOpen
        }
    }
}


enum MobileCinemaDemoLaunch {
    static func requested(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--demo") || environment["GH7_CONTROL_DEMO"] == "1"
    }
    static func canEnter(usbIdle: Bool, wirelessActive: Bool, awaitingConnection: Bool) -> Bool {
        usbIdle && !wirelessActive && !awaitingConnection
    }

    static func cameraName(_ value: String?) -> String {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              !["LUMIX", "PANASONIC", "PANASONIC LUMIX"].contains(value.uppercased()) else { return "相机" }
        if let model = value.range(of: #"\bDC-[A-Z0-9]+(?:-[A-Z0-9]+)*\b"#,
                                   options: [.regularExpression, .caseInsensitive]) {
            return value[model].uppercased()
        }
        return value
    }
}
