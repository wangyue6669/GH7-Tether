import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import GH7TetherCore
/// Self-contained synthetic raster + NSHostingView rendering. No ICC object created.
public enum OfflineUISmoke {
    @MainActor public static func run(output: URL) async throws {
        let pixels=Data([255,60,40,255,30,180,90,255,40,80,255,255,255,220,30,255])
        let provider=CGDataProvider(data:pixels as CFData)!
        let cg=CGImage(width:2,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:8,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let encoded=NSMutableData();let destination=CGImageDestinationCreateWithData(encoded,"public.jpeg" as CFString,1,nil)!
        CGImageDestinationAddImage(destination,cg,nil);guard CGImageDestinationFinalize(destination) else { throw LabError.rejected("Synthetic encoding failed") }
        let decoder=MacJPEGDecoder();let decoded=try await decoder.decode(LiveViewFrame(imageData:encoded as Data,encoding:.jpeg,receivedAt:Date()))
        let app=NSApplication.shared;app.setActivationPolicy(.accessory)
        let model=LabModel();model.source="SYNTHETIC TEST — NOT GH7 / NOT LIVE"
        model.status="离线窗口渲染与像素解码测试；没有相机发现、会话或PTP请求。"
        model.image=NSImage(cgImage:await decoder.image()!,size:.zero)
        let view=NSHostingView(rootView:LabView(model:model));view.frame=NSRect(x:0,y:0,width:960,height:640)
        let window=NSWindow(contentRect:view.frame,styleMask:[.titled,.closable],backing:.buffered,defer:false);window.contentView=view
        view.layoutSubtreeIfNeeded()
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw LabError.rejected("No offscreen preview raster") }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        guard let png=bitmap.representation(using:.png,properties:[:]) else { throw LabError.rejected("No PNG") }
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        try png.write(to:output.appendingPathComponent("SYNTHETIC-preview.png"))
        try LabJSON.encoder().encode(decoded).write(to:output.appendingPathComponent("SYNTHETIC-pixel-decode.json"))
        try LabJSON.encoder().encode(["origin":"SYNTHETIC_NOT_CAMERA","cameraAccess":"NONE - offline path","preview":"NSHostingView actual raster","hardwareAcceptance":"NOT_TESTED"])
            .write(to:output.appendingPathComponent("source.json"))
        window.orderOut(nil)
        print("OFFLINE UI PASS: actual synthetic JPEG raster and preview PNG; NOT GH7 evidence")
    }
}
