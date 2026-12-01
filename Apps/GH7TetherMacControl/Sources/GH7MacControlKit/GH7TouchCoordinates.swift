import CoreGraphics
import Foundation

public struct GH7TouchPoint: Equatable, Sendable {
    public let x: UInt16
    public let y: UInt16
}

public extension GH7TouchPoint {
    init(menuPoint: GH7OpticalPoint) {
        self.init(x: menuPoint.x, y: menuPoint.y)
    }
}

public enum GH7TouchCoordinates {
    public static func imageRect(in view: CGSize, image: CGSize) -> CGRect? {
        let sizes = [view.width, view.height, image.width, image.height]
        guard sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let scale = min(view.width / image.width, view.height / image.height)
        let fitted = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (view.width - fitted.width) / 2, y: (view.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// The GH7 menu uses a top-left origin and independent normalized axes.
    /// Sending 960×640 image pixels directly made lower menu targets land higher on the camera.
    public static func map(_ point: CGPoint, view: CGSize, image: CGSize) -> GH7TouchPoint? {
        guard let rect = imageRect(in: view, image: image), rect.contains(point),
              image.width >= 1, image.height >= 1 else { return nil }
        let x = min(999, Int((point.x - rect.minX) / rect.width * 1000))
        let y = min(999, Int((point.y - rect.minY) / rect.height * 1000))
        return GH7TouchPoint(x: UInt16(x), y: UInt16(y))
    }
}
