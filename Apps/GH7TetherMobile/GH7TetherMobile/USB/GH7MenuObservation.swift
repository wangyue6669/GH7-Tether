import CoreGraphics
import Foundation

struct GH7MenuObservation {
    private(set) var isOpen = false
    private var observedMenuPixels = false
    private var awaitingNormalFrame = false
    private var needsFirstFrame = false

    static func alreadyInRequestedState(open: Bool, code: UInt16) -> Bool {
        code == 0x201d || (!open && code == 0x2002)
    }

    mutating func confirm(open: Bool) {
        if open {
            awaitingNormalFrame = false
            if !isOpen {
                observedMenuPixels = false
                needsFirstFrame = true
            }
        } else {
            observedMenuPixels = false
            awaitingNormalFrame = true
            needsFirstFrame = false
        }
        isOpen = open
    }

    mutating func observe(width: Int, height: Int) -> Bool {
        let hasMenuPixels = width == 960 && height == 640
        if awaitingNormalFrame {
            guard !hasMenuPixels else { return false }
            awaitingNormalFrame = false
        }
        if hasMenuPixels {
            if !isOpen { needsFirstFrame = true }
            isOpen = true
            observedMenuPixels = true
        } else if observedMenuPixels {
            observedMenuPixels = false
            isOpen = false
            needsFirstFrame = false
        }
        guard isOpen && needsFirstFrame else { return false }
        needsFirstFrame = false
        return true
    }
}

public enum GH7MenuGeometry {
    public static func rect(viewport: CGSize, image: CGSize, compact: Bool) -> CGRect? {
        let sizes = [viewport.width, viewport.height, image.width, image.height]
        guard sizes.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let height = min(viewport.height * (compact ? 0.78 : 0.80), viewport.height - (compact ? 42 : 56))
        guard height > 0 else { return nil }
        let scale = min(viewport.width * 0.92 / image.width, height / image.height)
        let fitted = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (viewport.width - fitted.width) / 2, y: (viewport.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// Inclusive edges keep all four menu corners at the correct protocol limits;
    /// nil is the backdrop, which the caller uses as a close target.
    public static func menuPoint(_ location: CGPoint, in rect: CGRect) -> GH7OpticalPoint? {
        guard location.x.isFinite, location.y.isFinite, !rect.isEmpty, !rect.isInfinite,
              location.x >= rect.minX, location.x <= rect.maxX, location.y >= rect.minY, location.y <= rect.maxY else { return nil }
        return GH7OpticalPoint(location: location, in: rect)
    }
}
