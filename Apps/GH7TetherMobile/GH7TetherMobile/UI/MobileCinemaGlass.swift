import SwiftUI

enum MobileCinemaGlass {
    static let blue = Color(red: 52 / 255, green: 148 / 255, blue: 1)
    static let red = Color(red: 1, green: 45 / 255, blue: 45 / 255)
    static let fade = Animation.easeInOut(duration: 0.16)
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.88)
}

extension View {
    func mobileCinemaGlass<S: InsettableShape>(_ shape: S, tint: Color = .clear, shadow: Bool = true) -> some View {
        background {
            shape.fill(.ultraThinMaterial)
                .overlay {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.14), .black.opacity(0.24), .black.opacity(0.54)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay { shape.fill(tint) }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.08), .white.opacity(0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: shadow ? .black.opacity(0.35) : .clear, radius: 10, y: 4)
    }
}
