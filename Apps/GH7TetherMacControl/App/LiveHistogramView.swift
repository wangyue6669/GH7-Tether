import SwiftUI

@MainActor final class LiveHistogramFeed: ObservableObject {
    @Published private(set) var histogram: CinemaHistogram?
    private struct Sample {
        let frame: CGImage
        let generation: UInt64
    }

    private var queue = CinemaWaveformQueue<Sample>()
    private var generation: UInt64 = 0

    func submit(_ frame: CGImage) {
        if let next = queue.submit(Sample(frame: frame, generation: generation)) {
            measure(next)
        }
    }

    func suspend() {
        generation &+= 1
        queue.discardPending()
        histogram = nil
    }

    private func measure(_ sample: Sample) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = CinemaHistogram.measure(sample.frame)
            await self?.finish(result, generation: sample.generation)
        }
    }

    private func finish(_ result: CinemaHistogram?, generation: UInt64) {
        if self.generation == generation, histogram != result { histogram = result }
        if let next = queue.complete() { measure(next) }
    }
}

struct LiveHistogramView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let histogram: CinemaHistogram?
    let expanded: Bool
    let raised: Bool
    // Nil uses the card's animated size as its layout footprint in the telemetry dock.
    let image: CGRect?
    let showcaseFrame: CinemaIslandFrame?
    let maximumWidth: CGFloat?
    let toggle: () -> Void
    @State private var spring: CinemaIslandSpring
    @State private var lastTick: TimeInterval?

    init(histogram: CinemaHistogram?, expanded: Bool, raised: Bool, image: CGRect? = nil,
         showcaseFrame: CinemaIslandFrame? = nil, maximumWidth: CGFloat? = nil, toggle: @escaping () -> Void) {
        self.histogram = histogram
        self.expanded = expanded
        self.raised = raised
        self.image = image
        self.showcaseFrame = showcaseFrame
        self.maximumWidth = maximumWidth
        self.toggle = toggle
        _spring = State(initialValue: CinemaIslandSpring(expanded: expanded, raised: raised))
    }

    private var target: Targets { Targets(expanded: expanded, raised: raised, reduced: reduceMotion) }

    var body: some View {
        TimelineView(.animation(minimumInterval: CinemaIslandSpring.frameInterval,
                                paused: showcaseFrame != nil || spring.isSettled)) { tick in
            island(frame: showcaseFrame ?? spring.frame)
                .onChange(of: tick.date) { _, _ in step() }
        }
        .onChange(of: target, initial: true) { _, new in
            spring.retarget(expanded: new.expanded, raised: new.raised, reduceMotion: new.reduced)
            if !spring.isSettled && lastTick == nil { lastTick = ProcessInfo.processInfo.systemUptime }
        }
        .onDisappear { lastTick = nil }
    }

    private struct Targets: Equatable {
        let expanded: Bool
        let raised: Bool
        let reduced: Bool
    }

    private func step() {
        guard showcaseFrame == nil, !spring.isSettled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        spring.advance(by: now - (lastTick ?? now))
        lastTick = spring.isSettled ? nil : now
    }

    private enum ScopeSize {
        static let compact = CinemaDockStyle.compact
        static let full = CGSize(width: 430, height: 154)
    }

    @ViewBuilder private func island(frame: CinemaIslandFrame) -> some View {
        let layers = CinemaIslandMorph(frame: frame, reducedMotion: reduceMotion)
        let widthProgress = reduceMotion ? (expanded ? 1.0 : 0.0) : frame.widthProgress
        let heightProgress = reduceMotion ? (expanded ? 1.0 : 0.0) : frame.heightProgress
        let full = CGSize(width: min(ScopeSize.full.width, maximumWidth ?? ScopeSize.full.width), height: ScopeSize.full.height)
        let animatedWidth = max(110, ScopeSize.compact.width + (full.width - ScopeSize.compact.width) * widthProgress)
        let width = min(animatedWidth, maximumWidth ?? animatedWidth)
        let height = max(38, ScopeSize.compact.height + (ScopeSize.full.height - ScopeSize.compact.height) * heightProgress)
        let lift = frame.raisedProgress
        let anchorY = 1 - max(0, min(1, lift))
        let anchor = UnitPoint(x: 0, y: anchorY)
        let shape = CinemaDockStyle.shape
        let button = Button(action: toggle) {
            shape.fill(CinemaDockStyle.fill)
                .overlay(alignment: .topLeading) {
                    WaveformIslandLayer(histogram: histogram, expanded: false, size: ScopeSize.compact).equatable()
                        .fixedSize()
                        .scaleEffect(layers.compactScale, anchor: anchor)
                        .blur(radius: layers.compactBlur)
                        .opacity(layers.compactOpacity)
                        .offset(y: (height - ScopeSize.compact.height) * anchorY)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    WaveformIslandLayer(histogram: histogram, expanded: true, size: full).equatable()
                        .fixedSize()
                        .scaleEffect(layers.fullScale, anchor: anchor)
                        .blur(radius: layers.fullBlur)
                        .opacity(layers.fullOpacity)
                        .offset(y: (height - ScopeSize.full.height) * anchorY)
                        .allowsHitTesting(false)
                }
                .frame(width: width, height: height)
                .clipShape(shape)
                .overlay { shape.strokeBorder(CinemaDockStyle.border, lineWidth: 0.5).allowsHitTesting(false) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "收起亮度波形图" : "展开亮度波形图")
        .accessibilityValue(histogram?.waveformClipped == true ? "高光过曝" : "")
        if let image {
            let low = image.maxY - height / 2 - 13
            let high = image.minY + height / 2 + 38
            button.position(x: image.minX + width / 2 + 16, y: low + (high - low) * lift)
        } else {
            button
        }
    }
}

private struct WaveformIslandLayer: View, Equatable {
    let histogram: CinemaHistogram?
    let expanded: Bool
    let size: CGSize
    private static let majorLevels = [1023, 896, 768, 640, 512, 384, 256, 128, 0]
    private let rulerGold = Color(red: 218 / 255, green: 158 / 255, blue: 56 / 255)
    private let warning = Color(red: 248.0 / 255, green: 113.0 / 255, blue: 113.0 / 255)

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text("WFM").fontWeight(.bold).foregroundStyle(.white.opacity(0.78))
                Text("LUMA").foregroundStyle(.white.opacity(0.45))
                Spacer(minLength: 0)
                if histogram?.waveformClipped == true {
                    Circle().fill(warning).frame(width: 5, height: 5)
                }
                Text(expanded ? "收起 ↙" : "展开 ↗").foregroundStyle(.white.opacity(0.52))
            }
            .font(.system(size: expanded ? 10 : 9, weight: .medium, design: .monospaced))
            .padding(.horizontal, 1)
            HStack(spacing: 4) {
                if expanded { levelRuler }
                plot
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }

    private var plot: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        return shape.fill(.black)
            .overlay {
                ZStack {
                    if let raster = histogram?.waveformImage() {
                        Image(decorative: raster, scale: 1)
                            .resizable()
                            .interpolation(.high)
                    }
                    graticule
                }
                .padding(1)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.13)) }
    }

    private var graticule: some View {
        Canvas { context, size in
            guard size.width > 2, size.height > 2 else { return }
            var majors = Path()
            let marks = expanded ? Self.majorLevels : [1023, 512]
            for mark in marks {
                let y = levelPosition(mark, height: size.height, inset: 0.25)
                majors.move(to: CGPoint(x: 0, y: y))
                majors.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(majors, with: .color(rulerGold.opacity(0.28)), lineWidth: 0.5)
            if expanded {
                var ticks = Path()
                for mark in stride(from: 32, to: 1023, by: 32) where !mark.isMultiple(of: 128) {
                    let y = levelPosition(mark, height: size.height, inset: 0.25)
                    let length: CGFloat = mark.isMultiple(of: 64) ? 5 : 2.5
                    ticks.move(to: CGPoint(x: 0, y: y))
                    ticks.addLine(to: CGPoint(x: length, y: y))
                }
                for division in 0...32 {
                    let x = 0.25 + (size.width - 0.5) * CGFloat(division) / 32
                    let length: CGFloat = division.isMultiple(of: 4) ? 5 : 2.5
                    ticks.move(to: CGPoint(x: x, y: size.height - 0.25))
                    ticks.addLine(to: CGPoint(x: x, y: size.height - length))
                }
                context.stroke(ticks, with: .color(rulerGold.opacity(0.46)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    private var levelRuler: some View {
        GeometryReader { ruler in
            ForEach(Self.majorLevels, id: \.self) { mark in
                let y = levelPosition(mark, height: ruler.size.height, inset: 1.25)
                Text(String(mark))
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(rulerGold.opacity(0.86))
                    .frame(width: 24, alignment: .trailing)
                    .position(x: 12, y: min(ruler.size.height - 4.5, max(4.5, y)))
            }
        }
        .frame(width: 24)
    }

    private func levelPosition(_ level: Int, height: CGFloat, inset: CGFloat) -> CGFloat {
        inset + (height - 2 * inset) * (1 - CGFloat(level) / 1023)
    }
}
