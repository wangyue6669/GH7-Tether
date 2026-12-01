import CoreGraphics
import Foundation
#if SWIFT_PACKAGE
import GH7TetherCore
#endif

public struct GH7OpticalPoint: Equatable, Sendable {
    public let x: UInt16
    public let y: UInt16

    public init(x: UInt16, y: UInt16) {
        self.x = min(x, 1000)
        self.y = min(y, 1000)
    }

    public init?(location: CGPoint, in image: CGRect) {
        guard !image.isEmpty, !image.isInfinite, location.x.isFinite, location.y.isFinite else { return nil }
        let x = min(1, max(0, (location.x - image.minX) / image.width))
        let y = min(1, max(0, (location.y - image.minY) / image.height))
        self.init(x: UInt16((x * 1000).rounded()), y: UInt16((y * 1000).rounded()))
    }

    public static let center = Self(x: 500, y: 500)

    /// Clamp a normalized center coordinate inside the reachable sensor box for `zoomFactor`.
    public func clamped(zoomFactor: CGFloat = 4) -> GH7OpticalPoint {
        let factor = max(1, zoomFactor)
        let half = UInt16((500 / factor).rounded())
        return GH7OpticalPoint(
            x: min(1000 - half, max(half, x)),
            y: min(1000 - half, max(half, y))
        )
    }

    /// Natural photo-panning: dragging right/down pulls the image right/down, shifting
    /// the camera's sampled sensor center left/up proportionally to the zoomed field of view.
    public func panned(by translation: CGSize, in image: CGRect, zoomFactor: CGFloat = 4) -> GH7OpticalPoint {
        guard !image.isEmpty, !image.isInfinite,
              translation.width.isFinite, translation.height.isFinite else { return self }
        let factor = max(1, zoomFactor)
        let dx = (translation.width / image.width) * (1000 / factor)
        let dy = (translation.height / image.height) * (1000 / factor)
        let nextX = max(0, min(1000, Int((CGFloat(x) - dx).rounded())))
        let nextY = max(0, min(1000, Int((CGFloat(y) - dy).rounded())))
        return GH7OpticalPoint(x: UInt16(nextX), y: UInt16(nextY)).clamped(zoomFactor: factor)
    }

    /// Viewport rectangle inside a panoramic minimap of `size`.
    public func minimapRect(in size: CGSize, zoomFactor: CGFloat = 4) -> CGRect {
        let factor = max(1, zoomFactor)
        let w = size.width / factor
        let h = size.height / factor
        let c = clamped(zoomFactor: factor)
        let cx = CGFloat(c.x) / 1000 * size.width
        let cy = CGFloat(c.y) / 1000 * size.height
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }
}

public enum GH7OpticalMagnificationMode: Equatable, Sendable {
    case lvMag, mfAssist
}

public enum GH7OpticalMagnificationCommands {
    public enum Assist: UInt16, Codable, Sendable {
        case zoom = 1, pictureInPicture = 2
    }

    // The official set{LvMag,Mf}_magnify setters pass dir 0 (wide) or 1 (tele)
    // and the absolute magnification change ×100. MF Assist inserts a zero word.
    public enum RatioDirection: UInt16, Codable, Sendable {
        case decrease = 0, increase = 1
    }

    public static func setRatio(_ mode: GH7OpticalMagnificationMode, direction: RatioDirection,
                                differenceHundredths: UInt16) throws -> GH7CommandRecipe {
        guard (1...2000).contains(differenceHundredths) else {
            throw GH7CameraError.malformed("检焦倍率差超出范围。")
        }
        return try recipe(mode == .lvMag ? 0x030000D2 : 0x03000052, mode == .lvMag
            ? [direction.rawValue, differenceHundredths] : [direction.rawValue, 0, differenceHundredths])
    }

    static let readFocusFrame = GH7CommandRecipe(opcode: 0x9402, parameters: [0x020001d0], isReadOnly: true)

    // D2[4] is the active assist mode and D2[5] is magnification ×100.
    static func readRatio(_ data: Data, assist: Assist) -> UInt16? {
        guard let fields = try? VendorTLV.parseAll(data),
              let point = fields.first(where: { $0.tag == 0x020001d2 })?.value, point.count >= 12,
              (try? PTPCodec.uint16(point, at: 8)) == assist.rawValue,
              let ratio = try? PTPCodec.uint16(point, at: 10), (100...2000).contains(ratio) else { return nil }
        return ratio
    }

    enum AssistSwitchResult: Equatable {
        case applied, restored(UInt16), ended(UInt16)
    }

    @MainActor static func switchAssist(_ mode: GH7OpticalMagnificationMode, from previous: Assist, to next: Assist,
                                        point: GH7OpticalPoint, send: (GH7CommandRecipe) async throws -> Void)
        async throws -> AssistSwitchResult {
        try await send(end(mode))
        do {
            try await send(start(mode, point: point, assist: next))
            return .applied
        } catch GH7CameraError.responseCode(let code) {
            do {
                try await send(start(mode, point: point, assist: previous))
                return .restored(code)
            } catch GH7CameraError.responseCode {
                return .ended(code)
            }
        }
    }

    public static func start(_ mode: GH7OpticalMagnificationMode, point: GH7OpticalPoint,
                             assist: Assist = .zoom) throws -> GH7CommandRecipe {
        let fields: [UInt16] = mode == .lvMag
            ? [assist.rawValue, point.x, point.y]
            : [assist.rawValue, 0, point.x, point.y, 0]
        return try recipe(mode == .lvMag ? 0x030000D1 : 0x03000051, fields)
    }

    public static func move(_ mode: GH7OpticalMagnificationMode, point: GH7OpticalPoint) throws -> GH7CommandRecipe {
        try recipe(mode == .lvMag ? 0x030000D3 : 0x03000053, [point.x, point.y])
    }

    public static func resetLV() throws -> GH7CommandRecipe {
        try recipe(0x030000D5, [])
    }

    public static func end(_ mode: GH7OpticalMagnificationMode) throws -> GH7CommandRecipe {
        try recipe(mode == .lvMag ? 0x030000D6 : 0x03000054, [])
    }

    @MainActor static func finish(_ mode: GH7OpticalMagnificationMode,
                                  send: (GH7CommandRecipe) async throws -> Void) async throws {
        let other: GH7OpticalMagnificationMode = mode == .lvMag ? .mfAssist : .lvMag
        for recipe in try [end(mode), end(other), resetLV()] {
            do {
                try await send(recipe)
                return
            } catch GH7CameraError.responseCode(let code) where code == 0x201d || code == 0x2002 {
                // Already stopped or the other protocol family owns magnification.
            }
        }
    }

    /// A PTP refusal allows one photo-mode fallback. A missing or failed
    /// transport response does not establish that video-mode Start was rejected.
    @MainActor static func startWithFallback(point: GH7OpticalPoint, canRetry: () -> Bool = { true },
                                            send: (GH7CommandRecipe) async throws -> Void) async throws -> GH7OpticalMagnificationMode {
        do {
            try await send(start(.lvMag, point: point))
            return .lvMag
        } catch GH7CameraError.responseCode(_) where canRetry() {
            try await send(start(.mfAssist, point: point))
            return .mfAssist
        }
    }

    private static func recipe(_ tag: UInt32, _ fields: [UInt16]) throws -> GH7CommandRecipe {
        var payload = Data()
        for field in fields { PTPCodec.append(field, to: &payload) }
        return GH7CommandRecipe(opcode: 0x9416, parameters: [tag],
            outData: try PTPCodec.tlv(tag: tag, value: payload), isReadOnly: false)
    }
}

public struct GH7OpticalFocusState: Codable, Equatable, Sendable {
    public let assist: GH7OpticalMagnificationCommands.Assist
    public let ratioHundredths: UInt16
    public let ratioConfirmed: Bool

    private static let estimates: [UInt16] = [300, 400, 500, 600, 800, 1000]

    public init(assist: GH7OpticalMagnificationCommands.Assist = .zoom, ratioHundredths: UInt16 = 400,
                ratioConfirmed: Bool = false) {
        self.assist = assist
        self.ratioHundredths = ratioHundredths
        self.ratioConfirmed = ratioConfirmed
    }

    public var valid: Bool { (100...2000).contains(ratioHundredths) }
    public var zoomFactor: CGFloat { valid ? CGFloat(ratioHundredths) / 100 : 4 }

    public var label: String {
        let marker = ratioConfirmed ? "" : "≈"
        let number = ratioHundredths.isMultiple(of: 100)
            ? String(ratioHundredths / 100) : String(format: "%.2f", zoomFactor)
        return "\(marker)\(number)×"
    }

    public func estimate(_ direction: GH7OpticalMagnificationCommands.RatioDirection) -> UInt16? {
        switch direction {
        case .decrease: return Self.estimates.last { $0 < ratioHundredths }
        case .increase: return Self.estimates.first { $0 > ratioHundredths }
        }
    }
}

public struct GH7OpticalMoveThrottle {
    private var pending: GH7OpticalPoint?
    private var lastPoint: GH7OpticalPoint?
    private var lastSubmission: TimeInterval = -.infinity

    public init() {}

    public mutating func offer(_ point: GH7OpticalPoint) { pending = point == lastPoint ? nil : point }

    public mutating func take(at uptime: TimeInterval) -> GH7OpticalPoint? {
        guard let pending, uptime >= lastSubmission + 0.100 else { return nil }
        self.pending = nil
        lastSubmission = uptime
        lastPoint = pending
        return pending
    }
}
