import Foundation
import SwiftUI

extension MobileGenieTiming {
    static func animation(opening: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.18) }
        if opening { return .easeInOut(duration: duration(opening: true)) }
        return .timingCurve(0.42, 0.0, 0.28, 1.0, duration: duration(opening: false))
    }
}

typealias MobileFormatPanelState = MobileFormatPanelIdentity<GH7RecordingFormatCatalog, GH7RecordingFilterState>

extension MobileFormatPanelIdentity where Catalog == GH7RecordingFormatCatalog, Filter == GH7RecordingFilterState {
    init(_ snapshot: GH7MobileWirelessSnapshot?) {
        self.init(catalog: snapshot?.recordingCatalog, filter: snapshot?.recordingFilter,
                  switching: snapshot?.switchingRecordingFormat == true, notice: snapshot?.recordingFormatNotice,
                  summary: snapshot?.recordingFormat?.summary, recording: snapshot?.recordingStart != nil)
    }
}

enum MobileCinemaParameter: String, Equatable {
    case shutter, iris, iso, whiteBalance

    var label: String {
        switch self {
        case .shutter: "快门"
        case .iris: "光圈"
        case .iso: "感光度"
        case .whiteBalance: "白平衡"
        }
    }

    func key(_ snapshot: GH7MobileWirelessSnapshot?) -> GH7ControlParameter {
        switch self {
        case .shutter:
            if snapshot?.videoShutterMode == true { return .shutterAngle }
            if snapshot?.parameters[GH7ControlParameter.shutterSpeed.rawValue] != nil ||
                snapshot?.capabilities[GH7ControlParameter.shutterSpeed.rawValue]?.choices.isEmpty == false {
                return .shutterSpeed
            }
            return .shutterAngle
        case .iris: return .aperture
        case .iso: return .iso
        case .whiteBalance: return .whiteBalance
        }
    }

    func readout(_ snapshot: GH7MobileWirelessSnapshot?) -> String {
        guard let snapshot, let raw = snapshot.parameters[key(snapshot).rawValue] else { return "—" }
        let key = key(snapshot)
        if self == .whiteBalance, (0x8010...0x8013).contains(raw),
           let temperature = snapshot.parameters[GH7ControlParameter.colorTemperature.rawValue],
           (1..<0xfffe).contains(temperature) {
            return MobileCinemaReadout.value(.colorTemperature, temperature)
        }
        return MobileCinemaReadout.value(key, raw)
    }
}

enum MobileCinemaReadout {
    static func value(_ key: GH7ControlParameter, _ raw: UInt32) -> String {
        switch key {
        case .shutterSpeed: return MobileCinemaText.shutterSpeed(raw)
        case .shutterAngle: return (1...36_000).contains(raw) ? key.label(raw) : "—"
        case .aperture: return (1..<0xfffe).contains(raw) ? String(format: "f/%.1f", Double(raw) / 10) : "—"
        case .whiteBalance: return key.label(raw).replacingOccurrences(of: "色温", with: "")
        case .iso: return raw == UInt32.max ? "AUTO" : String(raw)
        case .colorTemperature: return key.label(raw)
        }
    }
}

enum MobileCinemaOptics {
    static let apertureBladeCount = 9
    static let whiteBalanceAnchor = (5600.0 - 2500) / 7500

    static func inverseRank(index: Int?, count: Int) -> Double {
        guard let index, count > 1 else { return 1 }
        return 1 - max(0, min(1, Double(index) / Double(count - 1)))
    }

    static func aperture(value: UInt32?, choices: [UInt32]) -> Double {
        GH7DialValueDomain.apertureOpening(value: value, choices: choices)
    }

    static func shutter(angle: UInt32?, speed: UInt32?, choices: [UInt32]) -> Double {
        if let angle { return min(357, max(11, Double(angle) / 100)) }
        let durations = choices.compactMap(exposureDuration)
        let rank = speed.flatMap(exposureDuration).map { duration in durations.reduce(0) { $0 + ($1 > duration ? 1 : 0) } }
        return 11 + 346 * inverseRank(index: rank, count: durations.count)
    }

    private static func exposureDuration(_ raw: UInt32) -> Double? {
        guard raw > 0, raw < UInt32.max - 1 else { return nil }
        return raw & 0x8000_0000 != 0 ? Double(raw & 0x7fff_ffff) / 1_000 : 1_000 / Double(raw)
    }

    static func temperature(_ kelvin: UInt32) -> Double {
        max(0, min(1, (Double(kelvin) - 2500) / 7500))
    }
}

