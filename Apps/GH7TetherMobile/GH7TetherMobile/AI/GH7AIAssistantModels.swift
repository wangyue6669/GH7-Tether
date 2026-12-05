import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import GH7MobileWireless
#endif

public enum GH7AIShootingPreset: String, CaseIterable, Identifiable, Sendable {
    case productBRoll = "产品 B-Roll", talkingHead = "人物口播", general = "通用"
    public var id: Self { self }

    public var imagePreviewPrompt: String {
        let lighting: String
        switch self {
        case .productBRoll:
            lighting = "保留暗调，用柔主光和轮廓光分离产品。"
        case .talkingHead:
            lighting = "用柔光塑造面部，保持自然肤色和眼神光。"
        case .general:
            lighting = "改善自然光影层次，突出主体。"
        }
        return """
        以原图做原位布光预演：100% 保留原图主体、外观、位置、透视、构图、画幅和全部文字不变。只优化现场可实现的灯光并清理背景穿帮。\(lighting)
        """
    }

    var reviewBrief: String {
        switch self {
        case .productBRoll:
            return "按暗调科技产品 B-Roll 审片，不要按普通亮调审美盲目提亮。检查金属玻璃高光洁净度、轮廓光分离、线缆指纹灰尘灯架穿帮、水平对称与高光裁切。"
        case .talkingHead:
            return "检查眼神光、面部光比、肤色绿或洋红偏色、头顶留白、视线空间、麦架、眼镜反光和背景杂物。"
        case .general:
            return "中性检查构图、曝光与布光，优先提出最值得立即执行的调整。"
        }
    }
}

public enum GH7AISeverity: String, Sendable { case high, medium, low }

public struct GH7AINormalizedBox: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init?(x: Double, y: Double, width: Double, height: Double) {
        guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else { return nil }
        let left = max(0, x), top = max(0, y)
        let right = min(1, x + width), bottom = min(1, y + height)
        guard right - left >= 0.015, bottom - top >= 0.015 else { return nil }
        self.x = left
        self.y = top
        self.width = right - left
        self.height = bottom - top
    }
}

public enum GH7AIParameter: String, CaseIterable, Hashable, Sendable {
    case iso, shutterSpeed, shutterAngle, aperture, whiteBalance, colorTemperature, peaking

    public var cameraParameter: GH7ControlParameter? {
        switch self {
        case .iso: return .iso
        case .shutterSpeed: return .shutterSpeed
        case .shutterAngle: return .shutterAngle
        case .aperture: return .aperture
        case .whiteBalance: return .whiteBalance
        case .colorTemperature: return .colorTemperature
        case .peaking: return nil
        }
    }

    public func label(_ value: UInt32) -> String {
        guard let cameraParameter else { return value == 0 ? "关闭峰值" : "开启峰值" }
        if cameraParameter == .shutterSpeed, value > 0, value < UInt32.max - 1 {
            if value & 0x8000_0000 != 0 {
                return String(format: "%g s", Double(value & 0x7FFF_FFFF) / 1000)
            }
            return String(format: "1/%g s", Double(value) / 1000)
        }
        return cameraParameter.label(value)
    }
}

public struct GH7AICameraAdjustment: Equatable, Sendable {
    public let parameter: GH7AIParameter
    public let value: UInt32
    public init(parameter: GH7AIParameter, value: UInt32) {
        self.parameter = parameter
        self.value = value
    }
    public var label: String { parameter.label(value) }
}

public struct GH7AIDiagnosisItem: Identifiable, Equatable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let severity: GH7AISeverity
    public let title: String
    public let advice: String
    public let region: GH7AINormalizedBox?
    public let cameraAction: GH7AICameraAdjustment?

    public init(index: Int, severity: GH7AISeverity, title: String, advice: String,
                region: GH7AINormalizedBox?, cameraAction: GH7AICameraAdjustment? = nil) {
        self.index = index
        self.severity = severity
        self.title = title
        self.advice = advice
        self.region = region
        self.cameraAction = cameraAction
    }
}

public struct GH7AIDiagnosisResult: Equatable, Sendable {
    public let items: [GH7AIDiagnosisItem]
    public init(items: [GH7AIDiagnosisItem]) { self.items = Array(items.prefix(3)) }
}

public struct GH7AILumaSummary: Equatable, Sendable {
    public let highlightFraction: Double
    public let shadowFraction: Double
    public let average: Double

    public static func measure(_ image: CGImage) -> Self? {
        let width = min(64, image.width)
        let height = Int(min(64, max(1, (Double(image.height) * Double(width) / Double(image.width)).rounded())))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        var highlights = 0, shadows = 0, total = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let luma = (54 * Int(pixels[offset]) + 183 * Int(pixels[offset + 1]) + 19 * Int(pixels[offset + 2])) >> 8
            highlights += luma > 245 ? 1 : 0
            shadows += luma < 12 ? 1 : 0
            total += luma
        }
        let count = Double(width * height)
        return Self(highlightFraction: Double(highlights) / count, shadowFraction: Double(shadows) / count,
                    average: Double(total) / count)
    }
}

public enum GH7AIDiagnosisComparison: Sendable {
    case liveFrame
    case savedReference(CGImage)
    case generatedTarget(CGImage)

    fileprivate var instructions: String {
        switch self {
        case .liveFrame:
            return "区域坐标相对于当前单帧；没有明确位置可省略 region。"
        case .savedReference:
            return "左边是参考帧，右边是当前帧。比对亮度、色温、机位高度与主体角度；区域坐标仅相对右侧当前帧的实际画幅；没有明确位置可省略 region。"
        case .generatedTarget:
            return """
            左图是实拍原图，右图是刚生成的目标预演图。以右图为唯一目标，只标注右图确实出现的光线和背景变化。逐项比较主光方向、轮廓光位置、被压暗的区域、以及已清理的穿帮位置。方向以镜头和两张图的同一画面坐标为准；严禁建议与右图相反的光向，不确定的变化宁可省略。
            在左图的对应受光或清理位置打 1–3 个标点。每条用大白话说明怎么摆真实灯具、挡光、清穿帮或调整相机参数，把左图拍成右图。所有 region 坐标只以左侧实拍原图为基准，左图左上为 (0,0)，右下为 (1,1)，不使用整张拼图或右图坐标。每条必须填写对应的 region，找不到可核对的位置就省略该条。预设仅用于语气和取舍，不能推翻右图里的可见证据。
            """
        }
    }
}

public struct GH7AISceneContext: Sendable {
    public let metadata: [String: String]
    public let allowedValues: [GH7AIParameter: [UInt32]]

    public init(metadata: [String: String] = [:], allowedValues: [GH7AIParameter: [UInt32]] = [:]) {
        self.metadata = metadata
        self.allowedValues = allowedValues
    }

    public func prompt(preset: GH7AIShootingPreset, luma: GH7AILumaSummary?, comparison: GH7AIDiagnosisComparison) -> String {
        let facts = metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "，")
        let measurements = luma.map {
            String(format: "当前帧高光 >245 占 %.2f%%，暗部 <12 占 %.2f%%，平均亮度 %.1f/255。",
                   $0.highlightFraction * 100, $0.shadowFraction * 100, $0.average)
        } ?? ""
        let allowed = GH7AIParameter.allCases.compactMap { parameter -> String? in
            guard let values = allowedValues[parameter], !values.isEmpty else { return nil }
            return "\(parameter.rawValue): " + values.prefix(128).map { "\($0)=\(parameter.label($0))" }.joined(separator: ", ")
        }.joined(separator: "\n")
        return """
        你是一名片场副导。用简体中文，给出最多 3 条可立即执行的建议。\(preset.reviewBrief)
        优先用 ① 主光、② 轮廓光、③ 穿帮清理组织空间标点。灯位建议写清相对镜头或主体的方位、灯头高度、柔硬和相对强弱；清理建议指出画面哪一处有什么、应移走或遮住什么。不要编造不可见的物件；将虚线框落在受光或需清理的画面区域，而非画外灯具位置。
        \(comparison.instructions)
        机身上下文：\(facts)。\(measurements)
        只回复 JSON 对象 {"items":[{"index":1,"severity":"high","title":"短标题","advice":"具体操作","region":{"x":0.2,"y":0.2,"width":0.3,"height":0.3},"cameraAction":{"parameter":"iso","value":400}}]}。
        编号 1–3 唯一，severity 用 high、medium 或 low，标题不超过 16 字，建议 1–2 句。归一化区域从左上角起算。无明显问题返回 {"items":[]}。
        cameraAction 可省略。只使用下表明确允许的参数和值，value 必须是原始整数。峰值只影响本地监看。
        \(allowed.isEmpty ? "本次没有可写参数。" : allowed)
        """
    }
}

public enum GH7AIFrameEncoding {
    public static func reference(_ image: CGImage) -> CGImage? {
        composite(current: image, reference: nil)
    }

    public static func composite(current: CGImage, reference: CGImage?) -> CGImage? {
        composite(current: current, reference: reference, maxWidth: reference == nil ? 1600 : 800)
    }

    private static func composite(current: CGImage, reference: CGImage?, maxWidth: Int,
                                  sizingFrame: CGImage? = nil) -> CGImage? {
        let sizing = sizingFrame ?? current
        let cellWidth = min(maxWidth, sizing.width)
        let scale = min(Double(cellWidth) / Double(sizing.width), 1600 / Double(sizing.height))
        let width = max(1, Int(Double(sizing.width) * scale))
        let height = max(1, Int(Double(sizing.height) * scale))
        let combinedWidth = reference == nil ? width : width * 2
        guard let context = CGContext(data: nil, width: combinedWidth, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: combinedWidth, height: height))
        context.interpolationQuality = .high
        if let reference, sizingFrame != nil {
            context.draw(reference, in: CGRect(x: 0, y: 0, width: width, height: height))
        } else if let reference {
            let fit = min(Double(width) / Double(reference.width), Double(height) / Double(reference.height))
            let w = Double(reference.width) * fit, h = Double(reference.height) * fit
            context.draw(reference, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        }
        context.draw(current, in: CGRect(x: reference == nil ? 0 : width, y: 0, width: width, height: height))
        return context.makeImage()
    }

    public static func diagnosisJPEG(frame: CGImage, comparison: GH7AIDiagnosisComparison) -> Data? {
        switch comparison {
        case .liveFrame:
            return jpeg(current: frame, reference: nil)
        case .savedReference(let reference):
            return jpeg(current: frame, reference: reference)
        case .generatedTarget(let target):
            // The left panel retains the live frame's geometry. The target fills the same
            // rectangle it occupies as a ghost overlay in the monitor.
            return encodeJPEG(composite(current: target, reference: frame, maxWidth: 800, sizingFrame: frame),
                              quality: 0.82)
        }
    }

    public static func jpeg(current: CGImage, reference: CGImage?) -> Data? {
        encodeJPEG(composite(current: current, reference: reference), quality: 0.82)
    }

    static func jpeg(current: CGImage, reference: CGImage?, maxWidth: Int, quality: Double) -> Data? {
        encodeJPEG(composite(current: current, reference: reference, maxWidth: maxWidth), quality: quality)
    }

    private static func encodeJPEG(_ image: CGImage?, quality: Double) -> Data? {
        guard let image else { return nil }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? buffer as Data : nil
    }
}

public struct GH7AIAdjustmentReceipt: Equatable, Sendable {
    public let adjustment: GH7AICameraAdjustment
    public let originalValue: UInt32

    public init(adjustment: GH7AICameraAdjustment, originalValue: UInt32) {
        self.adjustment = adjustment
        self.originalValue = originalValue
    }

    @MainActor public static func apply(_ adjustment: GH7AICameraAdjustment, originalValue: UInt32,
        write: (GH7AIParameter, UInt32, UInt32) async throws -> Void) async throws -> Self {
        try await write(adjustment.parameter, originalValue, adjustment.value)
        return .init(adjustment: adjustment, originalValue: originalValue)
    }

    @MainActor public func undo(write: (GH7AIParameter, UInt32, UInt32) async throws -> Void) async throws {
        try await write(adjustment.parameter, adjustment.value, originalValue)
    }
}
