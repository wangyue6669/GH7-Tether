import AppKit
import SwiftUI

public struct PresentedPreviewFrame {
    public let sequence: Int
    public let image: CGImage
}
/// Exactly one pending frame plus one displayed frame. No detached task per frame.
@MainActor public final class PreviewMailbox: ObservableObject {
    @Published public private(set) var current: PresentedPreviewFrame?
    private var pending: PresentedPreviewFrame?
    private var pump: Task<Void,Never>?
    private var offered = 0, replaced = 0, assigned = 0
    private var maximumSequences = 600
    private var drawn: [(Int,Double,Bool)] = []
    public init() {}
    public func begin(maximumSequences: Int = 600) {
        pump?.cancel(); current = nil; pending = nil; offered = 0; replaced = 0; assigned = 0; drawn = []
        self.maximumSequences = max(1, maximumSequences)
        pump = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(100)) } catch { break }
                self?.publishPending()
            }
        }
    }
    public func offer(sequence: Int, image: CGImage) {
        guard offered < maximumSequences else { return }
        offered += 1; if pending != nil { replaced += 1 }
        pending = PresentedPreviewFrame(sequence:sequence,image:image)
    }
    public func publishPending() {
        if let next = pending { current = next; pending = nil; assigned += 1 }
    }
    public func didDraw(_ sequence: Int, visible: Bool = false, frontmost: Bool = false) {
        guard drawn.last?.0 != sequence, drawn.count < maximumSequences else { return }
        drawn.append((sequence,ProcessInfo.processInfo.systemUptime,visible && frontmost))
    }
    public func finish() async {
        publishPending(); pump?.cancel(); pump = nil
        // Give the final native draw an opportunity, without extending camera acquisition.
        try? await Task.sleep(for:.milliseconds(100))
    }
    public func metrics(observationSeconds: Double) -> PreviewPresentationMetrics {
        PreviewPresentationMetrics(offered:offered,replacedBeforeAssignment:replaced,assigned:assigned,
            nativeDrawCount:drawn.count,nativeDrawFPS:observationSeconds > 0 ? Double(drawn.count)/observationSeconds : 0,
            foregroundVisibleDrawCount:drawn.filter(\.2).count,
            foregroundVisibleDrawFPS:observationSeconds > 0 ? Double(drawn.filter(\.2).count)/observationSeconds : 0,
            drawSequences:drawn.map(\.0),drawUptimes:drawn.map(\.1),pendingCapacity:1,
            note:"NSView draw callbacks with new frame sequence; not GPU scanout or operator scene-change verification")
    }
}
public struct PreviewPresentationMetrics: Codable {
    public let offered: Int
    public let replacedBeforeAssignment: Int
    public let assigned: Int
    public let nativeDrawCount: Int
    public let nativeDrawFPS: Double
    public let foregroundVisibleDrawCount: Int
    public let foregroundVisibleDrawFPS: Double
    public let drawSequences: [Int]
    public let drawUptimes: [Double]
    public let pendingCapacity: Int
    public let note: String
}
@MainActor public struct PreviewCanvas: NSViewRepresentable {
    @ObservedObject var mailbox: PreviewMailbox
    public init(mailbox: PreviewMailbox) { self.mailbox = mailbox }
    public func makeNSView(context: Context) -> PreviewRasterView { PreviewRasterView() }
    public func updateNSView(_ view: PreviewRasterView, context: Context) {
        view.frameToDraw = mailbox.current
        view.onDraw = { sequence,visible,active in mailbox.didDraw(sequence,visible:visible,frontmost:active) }
        view.needsDisplay = true
    }
}
@MainActor public final class PreviewRasterView: NSView {
    var frameToDraw: PresentedPreviewFrame?
    var onDraw: ((Int,Bool,Bool)->Void)?
    public override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        guard let frameToDraw, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let image = frameToDraw.image
        let scale = min(bounds.width/CGFloat(image.width),bounds.height/CGFloat(image.height))
        let size = CGSize(width:CGFloat(image.width)*scale,height:CGFloat(image.height)*scale)
        let rect = CGRect(x:(bounds.width-size.width)/2,y:(bounds.height-size.height)/2,width:size.width,height:size.height)
        ctx.draw(image,in:rect)
        onDraw?(frameToDraw.sequence,window?.isVisible == true && window?.occlusionState.contains(.visible) == true,NSApplication.shared.isActive)
    }
}
