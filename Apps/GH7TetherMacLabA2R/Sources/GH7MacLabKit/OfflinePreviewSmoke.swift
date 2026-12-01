import AppKit
import ImageIO
import GH7TetherCore

/// Actual pixel decoding and native OFFSCREEN drawing of two synthetic frames. Never live-camera evidence.
enum OfflinePreviewSmoke {
    @MainActor static func run(output: URL) async throws {
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let mailbox=PreviewMailbox();mailbox.begin()
        let view=PreviewRasterView(frame:NSRect(x:0,y:0,width:400,height:224))
        let window=NSWindow(contentRect:view.frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=view;view.onDraw={ sequence,visible,active in mailbox.didDraw(sequence,visible:visible,frontmost:active) }
        for (index,color) in [Data([255,30,20,255]),Data([20,50,255,255])].enumerated() {
            let provider=CGDataProvider(data:color as CFData)!
            let raster=CGImage(width:1,height:1,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
            let data=NSMutableData(),dest=CGImageDestinationCreateWithData(data,"public.jpeg" as CFString,1,nil)!
            CGImageDestinationAddImage(dest,raster,nil)
            guard CGImageDestinationFinalize(dest) else { throw LabError.rejected("Synthetic JPEG encode failed") }
            let decoder=MacJPEGDecoder()
            _ = try await decoder.decode(LiveViewFrame(imageData:data as Data,encoding:.jpeg,receivedAt:Date()))
            mailbox.offer(sequence:index+1,image:await decoder.image()!);mailbox.publishPending()
            view.frameToDraw=mailbox.current
            guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw LabError.rejected("No offscreen bitmap") }
            view.cacheDisplay(in:view.bounds,to:bitmap)
            guard let png=bitmap.representation(using:.png,properties:[:]) else { throw LabError.rejected("No offscreen PNG") }
            try png.write(to:output.appendingPathComponent("SYNTHETIC-frame-\(index+1).png"))
        }
        await mailbox.finish();let metrics=mailbox.metrics(observationSeconds:1)
        guard metrics.nativeDrawCount == 2 else { throw LabError.rejected("Offscreen preview did not draw both synthetic frames") }
        try LabJSON.encoder().encode(metrics).write(to:output.appendingPathComponent("SYNTHETIC-offscreen-draw.json"))
        try LabJSON.encoder().encode(["origin":"SYNTHETIC_OFFSCREEN_NOT_CAMERA","hardwareRequests":"0",
            "realDisplayFPS":"NOT_MEASURED","drawEvidence":"NSView cacheDisplay; not visible screen or GPU scanout"])
            .write(to:output.appendingPathComponent("source.json"))
        window.orderOut(nil)
    }
}
