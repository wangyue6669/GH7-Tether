import CoreGraphics
import Foundation

extension AIShowcase {
    static func mobile(frame: CGImage, open: Bool, opacity: Double) -> Self {
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "左前高位柔光",
                  advice: "把柔光箱移至镜头左前 45°，略高于主体，让罐盖左沿先亮起来。",
                  region: .init(x: 0.34, y: 0.49, width: 0.27, height: 0.29),
                  cameraAction: .init(parameter: .iso, value: 400)),
            .init(index: 2, severity: .medium, title: "右后轮廓光",
                  advice: "用窄束灯从右后方擦亮轮廓，避免照到后景。",
                  region: .init(x: 0.67, y: 0.41, width: 0.14, height: 0.34)),
            .init(index: 3, severity: .low, title: "压暗后景",
                  advice: "在灯与右上背景之间加一面黑旗，让背景退回暗处。",
                  region: .init(x: 0.76, y: 0.19, width: 0.16, height: 0.19))
        ])
        return .init(result: result, ghostFrame: relight(frame), ghostOpacity: opacity, initiallyEnabled: open)
    }

    private static func relight(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let shade = CGGradient(colorsSpace: space, colors: [
            CGColor(gray: 0, alpha: 0), CGColor(red: 0.01, green: 0.03, blue: 0.08, alpha: 0.58)
        ] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(shade, start: CGPoint(x: CGFloat(width) * 0.45, y: 0),
                                       end: CGPoint(x: width, y: 0), options: [.drawsAfterEndLocation])
        }
        if let key = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 1, green: 0.83, blue: 0.67, alpha: 0.30), CGColor(gray: 1, alpha: 0)
        ] as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: CGFloat(width) * 0.38, y: CGFloat(height) * 0.60)
            context.drawRadialGradient(key, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: CGFloat(width) * 0.45, options: [])
        }
        return context.makeImage()
    }
}
