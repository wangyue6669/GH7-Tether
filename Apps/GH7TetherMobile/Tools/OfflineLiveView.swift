import Foundation
import CoreGraphics
import ImageIO

/// Offline-only executable: no ImageCaptureCore, transport, network or camera calls.
@main struct OfflineLiveView {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw GH7CameraError.unsupported("Usage: offline-liveview --self-test OUTPUT_DIR | RAW_9706.bin OUTPUT_DIR") }
        let output = URL(fileURLWithPath: args[2], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let decoder = AppleLiveViewDecoder()
        if args[1] == "--self-test" {
            let pixels: [UInt8] = [255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,0,255]
            let data = Data(pixels)
            let provider = CGDataProvider(data: data as CFData)!
            let raster = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            let jpeg = NSMutableData()
            let destination = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, raster, nil)
            guard CGImageDestinationFinalize(destination) else { throw GH7CameraError.malformed("Synthetic JPEG encoding failed") }
            let bytes = jpeg as Data
            let frame = LiveViewFrame(imageData: bytes, encoding: .jpeg, receivedAt: Date())
            let decoded = try await decoder.decode(frame)
            guard decoded.width == 2, decoded.height == 2, !decoded.pixelDigest.isEmpty,
                  await decoder.displayImage(matching: decoded.pixelDigest) != nil else {
                throw GH7CameraError.malformed("Pixel decode self-test failed")
            }
            var rejected = false
            do {
                _ = try await decoder.decode(LiveViewFrame(imageData: Data([0xff,0xd8,0x42,0xff,0xd9]), encoding: .jpeg, receivedAt: Date()))
            } catch { rejected = true }
            guard rejected else { throw GH7CameraError.malformed("Signature-only fake JPEG was accepted") }
            try encoder.encode(decoded).write(to: output.appending(path: "SYNTHETIC-decoder-result.json"))
            try encoder.encode(["origin":"SYNTHETIC / NOT CAMERA", "completeJPEG":"PASS", "signatureOnlyRejected":"PASS"])
                .write(to: output.appending(path: "self-test.json"))
            print("PASS: complete synthetic JPEG pixel decode; signature-only bytes rejected. NOT GH7 evidence.")
        } else {
            let raw = try Data(contentsOf: URL(fileURLWithPath: args[1]))
            let parsed = LiveViewFrameParser.inspect(raw)
            try encoder.encode(parsed.diagnostics).write(to: output.appending(path: "parse-diagnostics.json"))
            guard let frame = parsed.frame else { print("NO IMAGE: \(parsed.diagnostics.failureReason?.rawValue ?? "UNKNOWN")"); return }
            let decoded = try await decoder.decode(frame)
            try frame.imageData.write(to: output.appending(path: "declared-image.jpg"))
            try encoder.encode(decoded).write(to: output.appending(path: "decode.json"))
            print("DECODED \(decoded.width)x\(decoded.height). Camera provenance and recognizable scene require original capture/operator confirmation.")
        }
    }
}
