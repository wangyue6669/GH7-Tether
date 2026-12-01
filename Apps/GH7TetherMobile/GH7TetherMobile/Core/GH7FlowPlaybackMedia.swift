@preconcurrency import AVFoundation
import Foundation
import ImageIO

public struct GH7FlowVideoFrame: Sendable {
    public let image: CGImage
    public let pts: UInt64

    public init(image: CGImage, pts: UInt64) {
        self.image = image
        self.pts = pts
    }

    public static func decode(_ data: Data) throws -> Self {
        let malformed = GH7CameraError.malformed("Flow 视频包的 JPEG 边界或 PTS 无效。")
        var position = 0
        var offset: Int?
        var size: Int?
        var hasFramingLength = false
        var timestamp: UInt64?
        while position < (offset ?? data.count) {
            let end = offset ?? data.count
            guard end <= data.count, end - position >= 8,
                  let tag = data.flowU32(position), tag >> 24 == 0x17,
                  let rawLength = data.flowU32(position + 4),
                  Int(rawLength) <= end - position - 8 else { break }
            let start = position + 8
            let length = Int(rawLength)
            switch tag {
            case 0x17000001:
                guard offset == nil, length == 4 || length >= 8,
                      let scalar = data.flowU32(start + (length == 4 ? 0 : 4)),
                      Int(scalar) >= start + length, Int(scalar) < data.count else { throw malformed }
                offset = Int(scalar)
            case 0x17000002:
                guard size == nil, length == 4 || length >= 8,
                      let scalar = data.flowU32(start + (length == 4 ? 0 : 4)) else { throw malformed }
                size = Int(scalar)
                hasFramingLength = length >= 8
            case 0x17000007:
                guard timestamp == nil, length == 8 || length == 12 else { throw malformed }
                timestamp = data.flowU64(start + (length == 12 ? 4 : 0))
            default: break
            }
            position = start + length
        }
        guard let offset, let size, let timestamp else { throw malformed }
        let candidates = hasFramingLength && size >= 12 ? [size - 12, size] : [size]
        for count in candidates where count >= 4 && count <= min(4 * 1024 * 1024, data.count - offset) {
            let jpeg = data.flowSlice(offset..<(offset + count))
            guard jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]),
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(width), (1...8192).contains(height), width * height <= 33_554_432,
                  let image = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { continue }
            return Self(image: image, pts: timestamp)
        }
        throw malformed
    }
}

public struct GH7FlowAudioMeter: Equatable, Sendable {
    public let leftPeakDBFS: Double
    public let rightPeakDBFS: Double
    public let leftRMSDBFS: Double
    public let rightRMSDBFS: Double

    public init(leftPeakDBFS: Double, rightPeakDBFS: Double, leftRMSDBFS: Double, rightRMSDBFS: Double) {
        self.leftPeakDBFS = leftPeakDBFS
        self.rightPeakDBFS = rightPeakDBFS
        self.leftRMSDBFS = leftRMSDBFS
        self.rightRMSDBFS = rightRMSDBFS
    }

    public static let silence = Self(leftPeakDBFS: -120, rightPeakDBFS: -120, leftRMSDBFS: -120, rightRMSDBFS: -120)
}

public struct GH7FlowAudioPacket: Sendable {
    public let pts: UInt64
    public let sampleRate: UInt32
    public let sourceChannels: UInt16
    public let sourceBitDepth: UInt16
    public let left: [Float]
    public let right: [Float]
    public let meter: GH7FlowAudioMeter

    public var frameCount: Int { left.count }
    public var durationSeconds: Double { Double(frameCount) / Double(sampleRate) }

    public static func decode(_ data: Data) throws -> Self {
        let malformed = GH7CameraError.malformed("Flow 音频包的声道、位深或载荷不符。")
        guard data.count >= 20, let channels = data.flowU16(0), [1, 2, 4].contains(channels),
              let rate = data.flowU32(2), (1...384_000).contains(rate),
              let bits = data.flowU16(6), [8, 16, 24, 32].contains(bits),
              let pts = data.flowU64(8), let length = data.flowU32(16),
              length > 0, Int(length) <= min(4 * 1024 * 1024, data.count - 20) else { throw malformed }
        let payload = data.flowSlice(20..<(20 + Int(length)))
        var bytesPerSample = Int(bits / 8)
        if bits == 24, payload.count.isMultiple(of: Int(channels) * 4),
           !payload.count.isMultiple(of: Int(channels) * 3)
            || stride(from: payload.startIndex, to: payload.endIndex, by: 4).allSatisfy({ payload[$0] == 0 }) {
            bytesPerSample = 4
        }
        let strideBytes = Int(channels) * bytesPerSample
        guard payload.count.isMultiple(of: strideBytes) else { throw malformed }

        let count = payload.count / strideBytes
        return payload.withUnsafeBytes { bytes in
            func sample(_ index: Int) -> Float {
                switch (bits, bytesPerSample) {
                case (8, _):
                    let inverted = ~bytes[index]
                    let magnitude = ((Int(inverted & 0x0f) << 3) + 0x84) << Int((inverted >> 4) & 7)
                    let pcm = inverted & 0x80 == 0 ? magnitude - 0x84 : 0x84 - magnitude
                    return Float(pcm) / 32_768
                case (16, _):
                    let pcm = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: Int16.self))
                    return Float(pcm) / 32_768
                case (24, 3):
                    // Left align the three signed bytes before interpreting the sign bit.
                    let raw = UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 24
                    return Float(Int32(bitPattern: raw)) / 2_147_483_648
                default:
                    let pcm = Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: Int32.self))
                    return Float(pcm) / 2_147_483_648
                }
            }
            func clamp(_ value: Float) -> Float { max(-1, min(1, value)) }
            func db(_ value: Double) -> Double { 20 * log10(max(0.000_001, value)) }
            var left = [Float]()
            var right = [Float]()
            left.reserveCapacity(count)
            right.reserveCapacity(count)
            var lPeak: Float = 0
            var rPeak: Float = 0
            var lPower: Double = 0
            var rPower: Double = 0
            for frame in 0..<count {
                let index = frame * strideBytes
                var l = sample(index)
                var r = channels > 1 ? sample(index + bytesPerSample) : l
                if channels == 4 {
                    l = (l + sample(index + 2 * bytesPerSample)) * 0.707
                    r = (r + sample(index + 3 * bytesPerSample)) * 0.707
                }
                l = clamp(l)
                r = clamp(r)
                left.append(l)
                right.append(r)
                lPeak = max(lPeak, abs(l))
                rPeak = max(rPeak, abs(r))
                lPower += Double(l) * Double(l)
                rPower += Double(r) * Double(r)
            }
            let meter = GH7FlowAudioMeter(leftPeakDBFS: db(Double(lPeak)), rightPeakDBFS: db(Double(rPeak)),
                                          leftRMSDBFS: db(sqrt(lPower / Double(count))),
                                          rightRMSDBFS: db(sqrt(rPower / Double(count))))
            return Self(pts: pts, sampleRate: rate, sourceChannels: channels, sourceBitDepth: bits,
                        left: left, right: right, meter: meter)
        }
    }
}

public struct GH7FlowVideoQueue {
    private let capacity: Int
    private var frames: [GH7FlowVideoFrame] = []
    private var presentedPTS: UInt64?

    public init(capacity: Int = 8) { self.capacity = max(1, capacity) }

    public var count: Int { frames.count }

    public mutating func enqueue(_ frame: GH7FlowVideoFrame) {
        guard presentedPTS.map({ frame.pts > $0 }) ?? true else { return }
        let index = frames.firstIndex { $0.pts >= frame.pts } ?? frames.endIndex
        if index < frames.endIndex, frames[index].pts == frame.pts { frames[index] = frame }
        else { frames.insert(frame, at: index) }
        if frames.count > capacity { frames.removeLast() }
    }

    public mutating func take(through masterPTS: UInt64, tolerance: UInt64 = 1800) -> GH7FlowVideoFrame? {
        let (sum, overflow) = masterPTS.addingReportingOverflow(tolerance)
        let deadline: UInt64 = overflow ? .max : sum
        guard let last = frames.lastIndex(where: { $0.pts <= deadline }) else { return nil }
        let frame = frames[last]
        frames.removeFirst(last + 1)
        presentedPTS = frame.pts
        return frame
    }

    public mutating func reset() {
        frames.removeAll(keepingCapacity: true)
        presentedPTS = nil
    }
}

@MainActor public protocol GH7FlowAudioOutput: AnyObject {
    var masterPTS: UInt64? { get }
    var bufferedSeconds: Double { get }
    var volume: Float { get set }
    var muted: Bool { get set }
    func enqueue(_ packet: GH7FlowAudioPacket) throws
    func flush()
    func reset()
}

public extension GH7FlowAudioOutput {
    func flush() { reset() }
}

@MainActor public final class GH7FlowAudioPlayer: GH7FlowAudioOutput {
    public static let ticksPerSecond = 45_000.0
    public var volume: Float = 1 {
        didSet {
            volume = volume.isFinite ? max(0, min(1, volume)) : 0
            updateVolume()
        }
    }
    public var muted = false { didSet { updateVolume() } }

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var anchorPTS: UInt64?
    private var sampleRate: UInt32 = 0
    private var submittedFrames: Int64 = 0
    private var lastPacketPTS: UInt64?
    #if os(iOS)
    private struct SavedAudioSession {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let routePolicy: AVAudioSession.RouteSharingPolicy
        let options: AVAudioSession.CategoryOptions
    }
    private var savedAudioSession: SavedAudioSession?
    #endif

    public init() {}

    deinit {
        node?.stop()
        engine?.stop()
        #if os(iOS)
        if let savedAudioSession { Self.restoreAudioSession(savedAudioSession) }
        #endif
    }

    public var masterPTS: UInt64? {
        guard let anchorPTS, sampleRate > 0 else { return nil }
        let elapsedTicks = Double(renderedFrames) / Double(sampleRate) * Self.ticksPerSecond
        guard elapsedTicks < Double(UInt64.max) else { return .max }
        let ticks = UInt64(elapsedTicks)
        let (result, overflow) = anchorPTS.addingReportingOverflow(ticks)
        return overflow ? .max : result
    }

    public var bufferedSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(submittedFrames - renderedFrames) / Double(sampleRate)
    }

    public func enqueue(_ packet: GH7FlowAudioPacket) throws {
        if let lastPacketPTS, packet.pts <= lastPacketPTS, sampleRate == packet.sampleRate { return }
        if format == nil || sampleRate != packet.sampleRate {
            reset()
            try configure(sampleRate: packet.sampleRate)
        }
        guard let format, let node, let count = AVAudioFrameCount(exactly: packet.frameCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channels = buffer.floatChannelData else {
            throw GH7CameraError.transport("无法分配 Flow 音频缓冲区。")
        }
        if submittedFrames > 0 && renderedFrames == submittedFrames {
            // After an underrun reset the player time before anchoring the next available packet.
            node.stop()
            submittedFrames = 0
            anchorPTS = nil
        }
        if anchorPTS == nil { anchorPTS = packet.pts }
        buffer.frameLength = count
        packet.left.withUnsafeBufferPointer { input in
            if let base = input.baseAddress { channels[0].update(from: base, count: input.count) }
        }
        packet.right.withUnsafeBufferPointer { input in
            if let base = input.baseAddress { channels[1].update(from: base, count: input.count) }
        }
        node.scheduleBuffer(buffer)
        submittedFrames += Int64(count)
        lastPacketPTS = packet.pts
        if !node.isPlaying { node.play() }
    }

    public func flush() {
        node?.stop()
        anchorPTS = nil
        submittedFrames = 0
        lastPacketPTS = nil
    }

    public func reset() {
        flush()
        engine?.stop()
        node = nil
        engine = nil
        format = nil
        sampleRate = 0
        #if os(iOS)
        if let savedAudioSession { Self.restoreAudioSession(savedAudioSession) }
        savedAudioSession = nil
        #endif
    }

    private var renderedFrames: Int64 {
        guard let node, let time = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: time),
              playerTime.isSampleTimeValid else { return 0 }
        return max(0, min(submittedFrames, playerTime.sampleTime))
    }

    private func configure(sampleRate: UInt32) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2) else {
            throw GH7CameraError.malformed("Flow 音频采样率不可用。")
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        #if os(iOS)
        try activateAudioSession()
        #endif
        do { try engine.start() }
        catch {
            #if os(iOS)
            if let savedAudioSession { Self.restoreAudioSession(savedAudioSession) }
            savedAudioSession = nil
            #endif
            throw error
        }
        self.engine = engine
        self.node = node
        self.format = format
        self.sampleRate = sampleRate
        updateVolume()
    }

    #if os(iOS)
    private func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        let original = SavedAudioSession(category: session.category, mode: session.mode,
                                         routePolicy: session.routeSharingPolicy, options: session.categoryOptions)
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            savedAudioSession = original
        } catch {
            Self.restoreAudioSession(original)
            throw error
        }
    }

    private nonisolated static func restoreAudioSession(_ state: SavedAudioSession) {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(state.category, mode: state.mode, policy: state.routePolicy, options: state.options)
    }
    #endif

    private func updateVolume() { node?.volume = muted ? 0 : volume }
}
