import Metal
import SwiftUI

enum MenuOutletPreference: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) {
        value = nextValue() ?? value
    }
}

struct MobileMenuShowcase {
    let image: CGImage
    let progress: Double
}

struct MobileCinemaMenuLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let visible: Bool
    let source: CGImage?
    let viewport: CGSize
    let outlet: CGPoint?
    let layout: MobileCinemaLayout
    var showcase: MobileMenuShowcase?
    @StateObject private var feed = MenuRetinaFeed()
    @State private var progress = 0.0
    @State private var departure: CGImage?
    @State private var closingID: UUID?

    init(visible: Bool, source: CGImage?, viewport: CGSize, outlet: CGPoint?, layout: MobileCinemaLayout,
         showcase: MobileMenuShowcase? = nil) {
        self.visible = visible
        self.source = source
        self.viewport = viewport
        self.outlet = outlet
        self.layout = layout
        self.showcase = showcase
    }

    private var picture: CGImage? { showcase?.image ?? feed.image(for: source) ?? source }
    private var exit: CGPoint {
        if let outlet, outlet.x >= viewport.width - 2 {
            return CGPoint(x: outlet.x, y: min(viewport.height, max(0, outlet.y)))
        }
        return CGPoint(x: viewport.width, y: viewport.height * 0.22)
    }
    private var surfaceWidth: CGFloat { max(viewport.width, exit.x + 8) }

    var body: some View {
        Color.clear
            .frame(width: viewport.width, height: viewport.height)
            .overlay(alignment: .topLeading) {
                if let frame = (visible ? (picture ?? departure) : (departure ?? picture)) ?? feed.lastPicture,
                   let rect = GH7MenuGeometry.rect(viewport: viewport,
                        image: CGSize(width: frame.width, height: frame.height), compact: layout.compactHUD) {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        Image(decorative: frame, scale: 1).resizable().scaledToFit()
                            .frame(width: rect.width, height: rect.height)
                            .mask { GH7MenuFeather() }
                            .position(x: rect.midX, y: rect.midY)
                    }
                    .frame(width: surfaceWidth, height: viewport.height, alignment: .topLeading)
                    .modifier(MenuGenie(progress: showcase?.progress ?? progress, rect: rect,
                                        size: CGSize(width: surfaceWidth, height: viewport.height),
                                        outlet: exit, reduceMotion: reduceMotion))
                }
            }
            .onChange(of: source.map(ObjectIdentifier.init), initial: true) { _, _ in
                if visible && showcase == nil, let source { feed.submit(source) }
            }
            .task(id: visible) {
                guard showcase == nil else { return }
                // On initial insertion, commit the idle surface before opening it.
                await Task.yield()
                guard !Task.isCancelled else { return }
                animateVisibility()
            }
            .onDisappear { feed.clear() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func animateVisibility() {
        guard progress != (visible ? 1 : 0) else { return }
        let id = UUID()
        if visible {
            closingID = nil
            if let source { feed.submit(source) }
        } else {
            departure = picture ?? departure ?? feed.lastPicture
            closingID = id
        }
        withAnimation(MobileGenieTiming.animation(opening: visible, reduceMotion: reduceMotion),
                      completionCriteria: .removed) {
            progress = visible ? 1 : 0
        } completion: {
            if closingID == id {
                closingID = nil
                departure = nil
                feed.clear()
            }
        }
    }
}

private struct MenuGenie: AnimatableModifier {
    var progress: Double
    let rect: CGRect
    let size: CGSize
    let outlet: CGPoint
    let reduceMotion: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private static let shaderAvailable = MTLCreateSystemDefaultDevice()
        .flatMap { try? $0.makeDefaultLibrary(bundle: .main) }?.makeFunction(name: "menuGenie") != nil

    func body(content: Content) -> some View {
        let enabled = MobileGenieTiming.usesShader(progress: progress, reducedMotion: reduceMotion)
        return content.layerEffect(
            ShaderLibrary.default.menuGenie(.float2(size), .float(progress),
                                            .float(outlet.y / max(1, size.height)), .float(outlet.x),
                                            .float4(rect.minX, rect.minY, rect.width, rect.height), .float(0.25)),
            maxSampleOffset: size,
            isEnabled: enabled && Self.shaderAvailable
        )
        .scaleEffect(enabled && !Self.shaderAvailable ? max(0.01, progress) : 1, anchor: .trailing)
        .offset(y: enabled && !Self.shaderAvailable ? (outlet.y - rect.midY) * (1 - progress) : 0)
        .opacity(reduceMotion ? progress : (progress <= 0.001 ? 0 : 1))
    }
}

@MainActor private final class MenuRetinaFeed: ObservableObject {
    private let enhancer = MenuRetinaEnhancer()
    private var latest: CGImage?
    private var pending: CGImage?
    private var worker: Task<Void, Never>?
    @Published private var rendered: (source: CGImage, enhanced: CGImage)?
    var lastPicture: CGImage? { image(for: latest) ?? latest }

    func image(for source: CGImage?) -> CGImage? {
        guard let rendered, rendered.source === source else { return nil }
        return rendered.enhanced
    }

    func submit(_ image: CGImage) {
        guard image !== latest else { return }
        latest = image
        pending = image
        guard worker == nil else { return }
        worker = Task { [weak self, enhancer] in
            while !Task.isCancelled, let image = self?.pending {
                self?.pending = nil
                let result = await enhancer.enhance(image)
                if let self, !Task.isCancelled, image === latest, let result {
                    rendered = (image, result)
                }
            }
            if !Task.isCancelled { self?.worker = nil }
        }
    }

    func clear() {
        worker?.cancel()
        worker = nil
        pending = nil
        latest = nil
        rendered = nil
    }
}

/// The alpha is the product of independent horizontal and vertical ramps.
private struct GH7MenuFeather: View {
    private func stops(_ edge: CGFloat) -> [Gradient.Stop] {
        let marks: [(CGFloat, Double)] = [(0, 0), (0.25, 0.156), (0.5, 0.50), (0.75, 0.844), (1, 1)]
        return marks.map { .init(color: .white.opacity($0.1), location: $0.0 * edge) }
            + marks.reversed().map { .init(color: .white.opacity($0.1), location: 1 - $0.0 * edge) }
    }

    var body: some View {
        LinearGradient(stops: stops(0.03), startPoint: .leading, endPoint: .trailing)
            .mask {
                LinearGradient(stops: stops(0.03), startPoint: .top, endPoint: .bottom)
            }
    }
}

struct GH7MenuHint: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(.orange).frame(width: 5, height: 5)
            Text("GH7 机身菜单 · 直接点击操作 · 点空白处退出")
                .font(.system(size: compact ? 9 : 11, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.70)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 3 : 5)
        .background(.black.opacity(0.76), in: Capsule())
        .allowsHitTesting(false)
    }
}

struct GH7MenuBackdropShade: View {
    var body: some View {
        RadialGradient(colors: [.black.opacity(0.47), .black.opacity(0.25), .black.opacity(0.42)],
                       center: .center, startRadius: 0, endRadius: 540)
            .allowsHitTesting(false)
    }
}
