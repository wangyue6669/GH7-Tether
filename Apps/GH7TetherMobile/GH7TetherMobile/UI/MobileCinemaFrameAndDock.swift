import Combine
import CoreGraphics
import SwiftUI
import UIKit

@MainActor protocol MobileCinemaFrameSource: ObservableObject {
    var frame: CGImage? { get }
}

extension GH7MobileFrameFeed: MobileCinemaFrameSource {}
extension GH7MobileUSBFrameFeed: MobileCinemaFrameSource {}

@MainActor struct MobileLiveFrameCanvas<Feed: MobileCinemaFrameSource>: View {
    @ObservedObject var feed: Feed
    @ObservedObject var scope: MobileWaveformFeed
    let fallback: CGImage?
    let layout: MobileCinemaLayout
    let opticalFlight: CinemaOpticalRevealFlight?
    let gateFrame: CinemaGateFrame?
    let recording: Bool
    let guide: CinemaGuide
    let peaking: Bool
    let clean: Bool
    let menu: Bool
    let menuIntent: Bool?
    let outlet: CGPoint?
    let menuShowcase: MobileMenuShowcase?
    let tallyShowcaseProgress: Double?
    let focusPoint: CGPoint?
    let focusMarkID: UUID
    let shutterOpacity: Double
    let buildsLoupe: Bool
    let workflow: GH7WorkflowSnapshot?
    let levelEnabled: Bool
    let swapLevelAxes: Bool
    let flipLevelRoll: Bool
    let flipLevelPitch: Bool
    let localLog: GH7MonitorLog?
    @StateObject private var monitorLUT = GH7MonitorLUT()
    let magnified: Bool
    let magnifyPoint: GH7OpticalPoint
    let canMoveMagnification: Bool
    let opticalFocus: GH7OpticalFocusState?
    let selectAssist: (GH7OpticalMagnificationCommands.Assist) -> Void
    let stepRatio: (GH7OpticalMagnificationCommands.RatioDirection) -> Void
    let magnifyPan: (CGSize, CGRect, Bool, Bool) -> Void
    let magnifyJump: (GH7OpticalPoint, Bool) -> Void
    let togglePeaking: () -> Void
    let endMagnification: () -> Void
    let sizeChanged: (CGSize) -> Void
    let tap: (CGPoint, CGRect, Bool) -> Bool
    let toggleFullscreen: () -> Void

    private var frame: CGImage? { fallback ?? feed.frame ?? lastLive }
    private var size: CGSize { frame.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }
    private var menuPixels: Bool { size.width == 960 && size.height == 640 }
    private var displayingMenu: Bool { menuShowcase != nil || (menuIntent ?? menu) }
    private var menuImage: CGImage? { menuShowcase?.image ?? (menu || menuPixels ? frame : nil) }
    private var monitorSource: CGImage? { peaking && !displayingMenu ? scope.peakedFrame ?? frame : frame }
    private var monitorLog: GH7MonitorLog? { displayingMenu || menuPixels ? nil : localLog }
    @State private var lastLive: CGImage?
    @State private var menuTap: CGPoint?
    @State private var menuTapID = UUID()
    @State private var loupePoint: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let sceneSize = menuPixels && !displayingMenu
                ? lastLive.map { CGSize(width: $0.width, height: $0.height) } ?? size : size
            let fitted = layout.fittedImage(in: geometry.size, frame: sceneSize)
            let menuRect = menuImage.flatMap {
                GH7MenuGeometry.rect(viewport: geometry.size, image: CGSize(width: $0.width, height: $0.height),
                                     compact: layout.compactHUD)
            }
            let rect = gateFrame?.fittedRect(in: geometry.size) ?? fitted
            let origin = geometry.frame(in: .named("mobile.monitor")).origin
            let localOutlet = outlet.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
            ZStack {
                Color.black
                if !displayingMenu || lastLive != nil || fallback != nil {
                    let background = (displayingMenu || menu || menuPixels) ? (lastLive ?? fallback) : frame
                    if let background {
                        liveImage(background, viewport: geometry.size, rect: rect)
                    }
                }
                if !displayingMenu && !menuPixels && !magnified && !rect.isEmpty {
                    MobileFramingGuidesOverlay(guide: guide, image: rect)
                    if !clean {
                        GH7WorkflowOverlay(state: workflow, image: rect, levelEnabled: levelEnabled,
                                           swap: swapLevelAxes, flipRoll: flipLevelRoll, flipPitch: flipLevelPitch)
                    }
                }
                if !displayingMenu {
                    MobileCinemaLaserTally(image: rect, active: recording, showcaseProgress: tallyShowcaseProgress)
                }
                if let gateFrame, !displayingMenu {
                    CinemaGateTransition(frame: gateFrame)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
                MobileCinemaMenuLayer(visible: displayingMenu,
                                      source: displayingMenu ? menuImage : nil, viewport: geometry.size,
                                      outlet: localOutlet, layout: layout, showcase: menuShowcase)
                MobileViewfinderGestures(allowsGestures: !displayingMenu && !menuPixels && gateFrame == nil,
                    allowsHold: !magnified,
                    canPanFrom: { magnified && canMoveMagnification && rect.contains($0) },
                    pan: { translation, began, final in magnifyPan(translation, rect, began, final) },
                    single: { point in
                        if displayingMenu {
                            guard menu || menuShowcase != nil, let menuRect else { return }
                            if tap(point, menuRect, true), GH7MenuGeometry.menuPoint(point, in: menuRect) != nil {
                                menuTap = point
                                menuTapID = UUID()
                            }
                        } else if !menuPixels, gateFrame == nil { _ = tap(point, rect, false) }
                    },
                    double: {
                        if magnified && canMoveMagnification { endMagnification() }
                        else { toggleFullscreen() }
                    },
                    hold: { point in
                        guard !displayingMenu && !magnified else { loupePoint = nil; return }
                        if let point, rect.contains(point) {
                            if loupePoint == nil {
                                withAnimation(loupeMotion) { loupePoint = point }
                            } else { loupePoint = point }
                        } else { withAnimation(loupeMotion) { loupePoint = nil } }
                    })
                if shutterOpacity > 0 {
                    Color.black.opacity(shutterOpacity)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
                if !displayingMenu && !magnified, let picture = frame, let point = loupePoint ?? (buildsLoupe
                        ? CGPoint(x: rect.midX - rect.width * 0.16, y: rect.midY) : nil), !rect.isEmpty {
                    MobileOpticalLoupe(image: picture, imageRect: rect, sampledPoint: point, viewport: geometry.size)
                       .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
                       .allowsHitTesting(false)
                }
                if displayingMenu, let menuRect {
                    GH7MenuHint(compact: layout.compactHUD)
                        .position(x: menuRect.midX, y: max(10, menuRect.minY - 12))
                    if let menuTap {
                        MobileFocusReticle().id(menuTapID)
                            .scaleEffect(0.55).position(menuTap)
                            .allowsHitTesting(false)
                    }
                } else if magnified && !displayingMenu && !clean {
                    let focus = opticalFocus ?? GH7OpticalFocusState()
                    GH7OpticalFocusHint(compact: layout.compactHUD, focus: focus)
                        .padding(.top, 8).padding(.leading, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if focus.assist == .zoom {
                        GH7OpticalFocusMinimap(backdrop: lastLive, point: magnifyPoint, zoomFactor: focus.zoomFactor,
                                               compact: layout.compactHUD, enabled: canMoveMagnification, onJump: magnifyJump)
                            .padding(.trailing, 10).padding(.bottom, layout.compactHUD ? 52 : 48)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                    GH7OpticalFocusToolbar(compact: layout.compactHUD, enabled: canMoveMagnification,
                                           peaking: peaking, focus: opticalFocus,
                                           selectAssist: selectAssist, stepRatio: stepRatio,
                                           center: { magnifyJump(.center, true) },
                                           togglePeaking: togglePeaking,
                                           exit: endMagnification)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else if let focusPoint {
                    MobileFocusReticle()
                        .id(focusMarkID)
                        .position(focusPoint)
                        .transition(.opacity).allowsHitTesting(false)
                }
            }
            .animation(MobileGenieTiming.animation(opening: displayingMenu, reduceMotion: reduceMotion),
                       value: displayingMenu)
        }
        .onChange(of: frame.map(ObjectIdentifier.init), initial: true) { _, _ in
            guard let frame, !displayingMenu, !menuPixels, !magnified else { return }
            lastLive = frame
        }
        .onChange(of: monitorSource.map(ObjectIdentifier.init), initial: true) { _, _ in
            monitorLUT.submit(monitorSource, mode: monitorLog)
        }
        .onChange(of: monitorLog) { _, mode in monitorLUT.submit(monitorSource, mode: mode) }
        .onChange(of: magnified) { _, active in
            if active { loupePoint = nil }
        }
        .onChange(of: displayingMenu) { _, open in
            if open { loupePoint = nil }
        }
        .task(id: menuTapID) {
            guard menuTap != nil else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            menuTap = nil
        }
        .onChange(of: size, initial: true) { _, new in
            if !menuPixels { sizeChanged(new) }
        }
        .accessibilityIdentifier("mobile-live-frame-canvas")
    }

    private var loupeMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.26, dampingFraction: 0.8)
    }

    private func liveImage(_ image: CGImage, viewport: CGSize, rect: CGRect) -> some View {
        let drawn = displayingMenu
            ? layout.fittedImage(in: viewport, frame: CGSize(width: image.width, height: image.height))
            : rect
        let source = !displayingMenu ? monitorSource ?? image : image
        let tuned = monitorLog != nil ? monitorLUT.image ?? source : source
        return CinemaOpticalRevealVideo(flight: opticalFlight) {
            Image(decorative: tuned, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: drawn.width, height: drawn.height)
                .scaleEffect(displayingMenu ? 1 : (gateFrame?.scale ?? 1))
                .blur(radius: displayingMenu ? 18 : (gateFrame?.blur ?? 0))
                .brightness(displayingMenu ? -0.13 : (gateFrame?.brightness ?? 0))
                .opacity(displayingMenu ? 0.73 : (gateFrame?.imageOpacity ?? 1))
                .clipped()
                .overlay {
                    if displayingMenu { GH7MenuBackdropShade() }
                    else if !clean && !recording {
                        Rectangle().strokeBorder(.white.opacity(0.11), lineWidth: 0.5)
                            .blendMode(.difference)
                    }
                }
        }
            .position(x: drawn.midX, y: drawn.midY)
            .allowsHitTesting(false)
    }

}

private struct MobileFramingGuidesOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let guide: CinemaGuide
    let image: CGRect

    var body: some View {
        let frame = CGRect(origin: .zero, size: image.size)
        ZStack {
            if guide == .scope {
                curtains(in: frame)
            }
            if guide != .off {
                let active = guide
                Canvas { context, _ in
                    let lines = guideLines(active, in: frame)
                    context.stroke(lines, with: .color(.black.opacity(0.42)), lineWidth: 2)
                    context.stroke(lines, with: .color(.white.opacity(0.52)), lineWidth: 0.75)
                }
                .id(active)
                .transition(.opacity)
            }
        }
        .frame(width: image.width, height: image.height)
        .clipped()
        .position(x: image.midX, y: image.midY)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.46, dampingFraction: 0.84), value: guide)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func curtains(in frame: CGRect) -> some View {
        let scope = CinemaGuide.scope.area(in: frame)
        let height = scope.minY
        let width = scope.minX
        if height > 0 {
            curtain(width: frame.width, height: height, x: frame.midX, y: height / 2, travelY: -height)
            curtain(width: frame.width, height: height, x: frame.midX, y: frame.maxY - height / 2, travelY: height)
        }
        if width > 0 {
            curtain(width: width, height: frame.height, x: width / 2, y: frame.midY, travelX: -width)
            curtain(width: width, height: frame.height, x: frame.maxX - width / 2, y: frame.midY, travelX: width)
        }
    }

    private func curtain(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat,
                         travelX: CGFloat = 0, travelY: CGFloat = 0) -> some View {
        Rectangle().fill(.black.opacity(0.62))
            .frame(width: width, height: height)
            .position(x: x, y: y)
            .transition(reduceMotion ? .opacity : .offset(x: travelX, y: travelY).combined(with: .opacity))
    }

    private func guideLines(_ guide: CinemaGuide, in frame: CGRect) -> Path {
        Path { lines in
            switch guide {
            case .off: break
            case .thirds:
                for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                    let x = frame.width * fraction
                    let y = frame.height * fraction
                    lines.move(to: CGPoint(x: x, y: 0))
                    lines.addLine(to: CGPoint(x: x, y: frame.maxY))
                    lines.move(to: CGPoint(x: 0, y: y))
                    lines.addLine(to: CGPoint(x: frame.maxX, y: y))
                }
            case .scope, .safe, .cross, .video:
                let area = guide.area(in: frame)
                if guide != .cross { lines.addRect(area) }
                lines.move(to: CGPoint(x: area.midX - 10, y: area.midY))
                lines.addLine(to: CGPoint(x: area.midX + 10, y: area.midY))
                lines.move(to: CGPoint(x: area.midX, y: area.midY - 10))
                lines.addLine(to: CGPoint(x: area.midX, y: area.midY + 10))
            }
        }
    }
}

struct MobileDockBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(red: 0.035, green: 0.039, blue: 0.046),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(0.13), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

@MainActor final class MobileLinkCadence: ObservableObject {
    @Published private(set) var fps: Double?
    private var timingStart: TimeInterval?
    private var frames = 0

    func markFrame(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let start = timingStart else { timingStart = now; return }
        frames += 1
        let elapsed = now - start
        guard elapsed >= 1 else { return }
        fps = Double(frames) / elapsed
        timingStart = now
        frames = 0
    }

    func reset() {
        fps = nil
        timingStart = nil
        frames = 0
    }
}

@MainActor struct MobileDockLampRows: View {
    let face: MobileDockMeterFace
    let latency: Double?
    let sourceFPS: Double?
    let audio: GH7AudioLevel?

    var body: some View {
        Group {
            if face == .audio {
                CinemaAudioMeterRows(left: audio?.leftMeterLevel,
                                     right: audio?.rightMeterLevel,
                                     rowSpacing: 2, rowHeight: MobileDockMeterFace.rowHeight, segmentSpacing: 2,
                                     labelColor: .white.opacity(0.6))
                    .transition(.identity)
            } else {
                VStack(spacing: 2) {
                    row(0, lit: MobileLinkHealth.litSegments(pressure: latency.map { $0 / 100 }))
                    row(1, lit: MobileLinkHealth.litSegments(pressure: sourceFPS.flatMap {
                        $0.isFinite && $0 > 0 ? 1 - $0 / 30 : nil
                    }))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func row(_ index: Int, lit: Int) -> some View {
        HStack(spacing: 2) {
            Text(face.rowLabels[index])
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: MobileDockMeterFace.labelWidth, height: MobileDockMeterFace.rowHeight, alignment: .leading)
                .contentTransition(.opacity)
            ForEach(0..<MobileDockMeterFace.lampCount, id: \.self) { segment in
                RoundedRectangle(cornerRadius: 1)
                    .fill(tint(segment).opacity(segment < lit ? 0.95 : 0.23))
                    .frame(height: MobileDockMeterFace.lampHeight)
            }
        }
    }

    private func tint(_ index: Int) -> Color {
        if index < 6 { return Color(red: 0.20, green: 0.82, blue: 0.41) }
        if index < 9 { return Color(red: 1, green: 0.61, blue: 0.19) }
        return Color(red: 1, green: 0.27, blue: 0.27)
    }
}


@MainActor private struct MobileViewfinderGestures: UIViewRepresentable {
    let allowsGestures: Bool
    let allowsHold: Bool
    let canPanFrom: (CGPoint) -> Bool
    let pan: (CGSize, Bool, Bool) -> Void
    let single: (CGPoint) -> Void
    let double: () -> Void
    let hold: (CGPoint?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let surface = UIView()
        surface.backgroundColor = .clear

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.didTap(_:)))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.didDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator

        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.didHold(_:)))
        press.minimumPressDuration = 0.36
        press.allowableMovement = 13
        press.delegate = context.coordinator

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.didPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        tap.require(toFail: pan)
        tap.require(toFail: doubleTap)
        tap.require(toFail: press)
        doubleTap.require(toFail: press)
        for recognizer in [tap, doubleTap, press, pan] { surface.addGestureRecognizer(recognizer) }
        return surface
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.view = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var view: MobileViewfinderGestures
        init(_ view: MobileViewfinderGestures) { self.view = view }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard view.allowsGestures else { return false }
            if gestureRecognizer is UILongPressGestureRecognizer { return view.allowsHold }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let point = pan.location(in: pan.view)
                let displacement = pan.translation(in: pan.view)
                return view.canPanFrom(CGPoint(x: point.x - displacement.x, y: point.y - displacement.y))
            }
            return true
        }

        @objc func didPan(_ recognizer: UIPanGestureRecognizer) {
            let delta = recognizer.translation(in: recognizer.view)
            let translation = CGSize(width: delta.x, height: delta.y)
            switch recognizer.state {
            case .began: view.pan(translation, true, false)
            case .changed: view.pan(translation, false, false)
            case .ended: view.pan(translation, false, true)
            default: break
            }
        }

        @objc func didTap(_ recognizer: UITapGestureRecognizer) {
            view.single(recognizer.location(in: recognizer.view))
        }

        @objc func didDoubleTap(_ recognizer: UITapGestureRecognizer) {
            if view.allowsGestures { view.double() }
        }

        @objc func didHold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                view.hold(view.allowsGestures ? recognizer.location(in: recognizer.view) : nil)
            case .ended, .cancelled, .failed:
                view.hold(nil)
            default: break
            }
        }
    }
}

private struct MobileOpticalLoupe: View {
    let image: CGImage
    let imageRect: CGRect
    let sampledPoint: CGPoint
    let viewport: CGSize

    var body: some View {
        let diameter = max(56, min(144, min(viewport.width, viewport.height) * 0.45))
        let radius = diameter / 2
        let x = min(viewport.width - radius, max(radius, sampledPoint.x))
        let y = min(viewport.height - radius, max(radius, sampledPoint.y - diameter * 0.73))
        let zoom: CGFloat = 2.5
        ZStack {
            Color.black
            Image(decorative: image, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: imageRect.width * zoom, height: imageRect.height * zoom)
                .position(x: radius + (imageRect.midX - sampledPoint.x) * zoom,
                          y: radius + (imageRect.midY - sampledPoint.y) * zoom)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                var cross = Path()
                cross.move(to: CGPoint(x: center.x - 8, y: center.y))
                cross.addLine(to: CGPoint(x: center.x + 8, y: center.y))
                cross.move(to: CGPoint(x: center.x, y: center.y - 8))
                cross.addLine(to: CGPoint(x: center.x, y: center.y + 8))
                context.stroke(cross, with: .color(.black.opacity(0.65)), lineWidth: 2)
                context.stroke(cross, with: .color(.white.opacity(0.88)), lineWidth: 0.75)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.black.opacity(0.9), lineWidth: 3) }
        .overlay { Circle().inset(by: 2).strokeBorder(.white.opacity(0.46), lineWidth: 0.75) }
        .overlay(alignment: .bottom) {
            Text("2.5×")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.68), in: Capsule())
                .padding(.bottom, 7)
        }
        .shadow(color: .black.opacity(0.7), radius: 9, y: 3)
        .position(x: x, y: y)
        .accessibilityHidden(true)
    }
}

private struct MobileFocusReticle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var locked = false
    @State private var glowing = false

    var body: some View {
        Canvas { context, size in
            var corners = Path()
            for x in [1.0, size.width - 1] {
                for y in [1.0, size.height - 1] {
                    let dx = x == 1 ? 8.0 : -8.0
                    let dy = y == 1 ? 8.0 : -8.0
                    corners.move(to: CGPoint(x: x, y: y + dy))
                    corners.addLine(to: CGPoint(x: x, y: y))
                    corners.addLine(to: CGPoint(x: x + dx, y: y))
                }
            }
            context.stroke(corners, with: .color(.black.opacity(0.6)), lineWidth: 2.5)
            context.stroke(corners, with: .color(locked ? .green : .yellow), lineWidth: 1.1)
        }
        .frame(width: 48, height: 44)
        .scaleEffect(reduceMotion || locked ? 1 : 1.24)
        .shadow(color: .green.opacity(glowing ? 0.85 : 0.12), radius: glowing ? 7 : 2)
        .task {
            if reduceMotion { locked = true; return }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.73)) { locked = true; glowing = true }
            do { try await Task.sleep(for: .milliseconds(190)) } catch { return }
            withAnimation(.easeOut(duration: 0.3)) { glowing = false }
        }
    }
}

struct MobileCinemaButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .brightness(configuration.isPressed ? 0.05 : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.22, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

extension View {
    func cinemaNumeric(_ value: String) -> some View {
        modifier(MobileNumericChange(value: value))
    }
}

private struct MobileNumericChange: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: String

    func body(content: Content) -> some View {
        content.contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.24), value: value)
    }
}
