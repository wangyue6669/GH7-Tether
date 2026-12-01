import Foundation
import SwiftUI
#if os(macOS)
import GH7TetherCore
#endif

private let cinemaOpticalShaders = ShaderLibrary.bundle(.main)

/// Apply to the fitted image before positioning it in the viewport.
@MainActor struct CinemaOpticalRevealVideo<Content: View>: View {
    let flight: CinemaOpticalRevealFlight?
    private let content: Content

    init(flight: CinemaOpticalRevealFlight?, @ViewBuilder content: () -> Content) {
        self.flight = flight
        self.content = content()
    }

    var body: some View {
        if let flight {
            TimelineView(.animation) { _ in
                let sample = flight.sample(at: ProcessInfo.processInfo.systemUptime)
                if flight.reducedMotion {
                    content.opacity(sample.mediaOpacity)
                } else {
                    content.visualEffect { image, geometry in
                        image.colorEffect(cinemaOpticalShaders.cinemaOpticalReveal(
                            .float2(geometry.size), .float(sample.progress), .float(2.95), .float(1.42)))
                    }
                    .scaleEffect(CGFloat(sample.mediaScale))
                }
            }
        } else {
            content
        }
    }
}

/// Animate chrome independently from the video clock. Shared hero views stay outside.
@MainActor struct CinemaOpticalRevealHUD<Content: View>: View {
    let flight: CinemaOpticalRevealFlight?
    private let content: Content
    @State private var opacity: Double

    init(flight: CinemaOpticalRevealFlight?, @ViewBuilder content: () -> Content) {
        self.flight = flight
        self.content = content()
        _opacity = State(initialValue: flight?.direction == .opening ? 0 : 1)
    }

    var body: some View {
        content.opacity(opacity)
            .onChange(of: flight, initial: true) { _, flight in
                guard let flight else {
                    opacity = 1
                    return
                }
                if flight.direction == .opening {
                    withAnimation(flight.reducedMotion ? .easeInOut(duration: flight.duration)
                                  : .easeOut(duration: 0.42).delay(0.28)) { opacity = 1 }
                } else {
                    withAnimation(flight.reducedMotion ? .easeInOut(duration: flight.duration)
                                  : .easeIn(duration: 0.22)) { opacity = 0 }
                }
            }
    }
}
