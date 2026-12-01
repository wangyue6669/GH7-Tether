import XCTest
import Foundation
import AppKit
import GH7TetherCore
@testable import GH7MacLabKit

final class PreviewSafetyTests: XCTestCase {
    func testFrozenM2BRealCaptureStillDecodesAndHistoricalNinePacketsRemainZeroImage() async throws {
        var repo=URL(fileURLWithPath:#filePath)
        for _ in 0..<5 { repo.deleteLastPathComponent() }
        let run=repo.appendingPathComponent("Docs/GH7_TETHER_M2_B_2026-10-16/033055DE-D682-40BE-BAFB-5E288C89767A")
        guard FileManager.default.fileExists(atPath:run.appendingPathComponent("request-3-inData.bin").path) else {
            throw XCTSkip("Local retained camera fixture is not distributed with the package")
        }
        // Offline replay of retained M2B data, never a new camera observation.
        let raw=try Data(contentsOf:run.appendingPathComponent("request-3-inData.bin"))
        let parsed=LiveViewFrameParser.inspect(raw)
        XCTAssertEqual(parsed.diagnostics.imageOffset,308);XCTAssertEqual(parsed.diagnostics.declaredSize,161952)
        let frame=try XCTUnwrap(parsed.frame)
        XCTAssertEqual(frame.imageData.count,161940)
        XCTAssertEqual(LabJSON.sha(frame.imageData),"8770a4fac3b8681c420e6f2e12ac13f7efdd70f0e54b58931a78a18ee56ee858")
        let decoded=try await MacJPEGDecoder().decode(frame)
        XCTAssertEqual(decoded.width,960);XCTAssertEqual(decoded.height,544)
        XCTAssertEqual(decoded.pixelDigest,"9bab8e41b8fedeba97b5428eb3a403d1784a06819162ea0d9107c7e06a8e988e")
        let paths=["Docs/GH7_TETHER_M1_2026-10-13/first-round-2026-10-13/device-evidence/experiment/frame-0-9706.bin"] +
            (1...8).map{"Docs/GH7_TETHER_M1_2026-10-14/fourth-round-bounded/device-evidence/experiment/attempt-\($0)-inData.bin"}
        for path in paths {
            let old=LiveViewFrameParser.inspect(try Data(contentsOf:repo.appendingPathComponent(path)))
            XCTAssertNil(old.frame);XCTAssertEqual(old.diagnostics.status,.metadataOnly)
            XCTAssertEqual(old.diagnostics.imageByteCount,0)
        }
    }
    func testLatencyDistributionDoesNotInventValuesForMissingSamples() {
        let empty=PreviewDistribution([]);XCTAssertNil(empty.median);XCTAssertEqual(empty.count,0)
        let d=PreviewDistribution([100,2,1,3,.nan])
        XCTAssertEqual(d.count,4);XCTAssertEqual(d.minimum,1);XCTAssertEqual(d.median,2);XCTAssertEqual(d.p95,100)
    }
    private func plan(status: String = "HUMAN_APPROVED", host: String = "SYNTHETIC_MAC",
                      cold: String = String(repeating:"a1",count:32), id: UUID = UUID()) throws -> PreviewPlan {
        let d: [String:Any] = ["id":id.uuidString,"status":status,"plan":"mac-m2d-preview60-v1",
            "expectedHostID":host,"expectedModel":"DC-GH7","expectedFirmware":"1.8",
            "expectedSerial":"000000000000000000XFR2409230005","authorizationNote":"SYNTHETIC_TEST_ONLY",
            "expiresAt":ISO8601DateFormatter().string(from:Date().addingTimeInterval(220)),"coldStartEvidenceSHA256":cold,
            "policy":["durationSeconds":60,"maximumRequests":600,"minimumRequestInterval":0.1,
                      "maximumConsecutiveSoftFailures":10,"maximumSoftFailureSeconds":2]]
        return try LabJSON.decoder().decode(PreviewPlan.self,from:JSONSerialization.data(withJSONObject:d))
    }
    private func response(_ code: UInt16 = 0x2001) -> Data {
        var d=Data();PTPCodec.append(UInt32(12),to:&d);PTPCodec.append(UInt16(3),to:&d)
        PTPCodec.append(code,to:&d);PTPCodec.append(UInt32(777),to:&d);return d
    }
    private func info() -> Data {
        var d=Data();PTPCodec.append(UInt16(100),to:&d);PTPCodec.append(UInt32(28),to:&d);PTPCodec.append(UInt16(100),to:&d)
        func text(_ s:String) { let words=Array(s.utf16)+[0];d.append(UInt8(words.count));for w in words { PTPCodec.append(w,to:&d) } }
        text("");PTPCodec.append(UInt16(0),to:&d);for _ in 0..<5 { PTPCodec.append(UInt32(0),to:&d) }
        for s in ["Panasonic","DC-GH7","1.8","000000000000000000XFR2409230005"] { text(s) };return d
    }
    func testPreviewApprovalRequiresSeparatePlanColdReferenceAndTimeHeadroom() throws {
        try plan().validate(hostID:"SYNTHETIC_MAC")
        XCTAssertThrowsError(try plan(status:"UNAPPROVED").validate(hostID:"SYNTHETIC_MAC"))
        XCTAssertThrowsError(try plan().validate(hostID:"WRONG_MAC"))
        XCTAssertThrowsError(try plan(cold:"").validate(hostID:"SYNTHETIC_MAC"))
        XCTAssertThrowsError(try plan(cold:String(repeating:"0",count:64)).validate(hostID:"SYNTHETIC_MAC"))
        XCTAssertThrowsError(try plan(cold:String(repeating:"aA",count:32)).validate(hostID:"SYNTHETIC_MAC"))
        let zero = try XCTUnwrap(UUID(uuidString:"00000000-0000-0000-0000-000000000000"))
        XCTAssertThrowsError(try plan(id:zero).validate(hostID:"SYNTHETIC_MAC"))
        XCTAssertThrowsError(try plan().validate(hostID:"SYNTHETIC_MAC",now:Date().addingTimeInterval(180)))
        XCTAssertThrowsError(try ContinuousLiveViewPolicy(durationSeconds:300))
        XCTAssertThrowsError(try ContinuousLiveViewPolicy(maximumRequests:601))
        XCTAssertThrowsError(try ContinuousLiveViewPolicy(minimumRequestInterval:0.01))
    }
    func testPreviewTransportGateAllowsOnlyFixedRecipeSerialFramesAndSixHundredLimit() throws {
        var g=PreviewCommandGate();let p=try plan().identityPlan
        let identity=try PTPCodec.command(opcode:0x1001,transactionID:1)
        let start=try PTPCodec.command(opcode:0x9412,transactionID:2,parameters:[0x0d000010])
        let frame=try PTPCodec.command(opcode:0x9706,transactionID:3)
        XCTAssertThrowsError(try g.admit(command:start,outData:nil))
        try g.admit(command:identity,outData:nil);try g.observe(command:identity,response:response(),inData:info(),plan:p)
        for op:UInt16 in [0x9102,0x9103,0x9705,0x9414,0x9415,0x940b] {
            XCTAssertThrowsError(try g.admit(command:PTPCodec.command(opcode:op,transactionID:2),outData:nil))
        }
        try g.admit(command:start,outData:nil);try g.observe(command:start,response:response(),inData:Data(),plan:p)
        XCTAssertThrowsError(try g.admit(command:start,outData:nil))
        for _ in 0..<600 {
            try g.admit(command:frame,outData:nil);XCTAssertThrowsError(try g.admit(command:frame,outData:nil))
            try g.observe(command:frame,response:response(),inData:Data([1]),plan:p) // Gate only; Core separately rejects invalid image data.
        }
        XCTAssertThrowsError(try g.admit(command:frame,outData:nil))
        let stop=try PTPCodec.command(opcode:0x9412,transactionID:604,parameters:[0x0d000011])
        try g.admit(command:stop,outData:nil,cleanup:true);XCTAssertThrowsError(try g.admit(command:stop,outData:nil,cleanup:true))
    }
    @MainActor func testLatestOnlyMailboxCoalescesAndCountsNativeDrawCallbacksSeparately() async throws {
        let pixels=Data([255,0,0,255]),provider=CGDataProvider(data:pixels as CFData)!
        let raster=CGImage(width:1,height:1,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let box=PreviewMailbox();box.begin()
        for i in 1...600 { box.offer(sequence:i,image:raster) }
        box.publishPending();XCTAssertEqual(box.current?.sequence,600)
        var m=box.metrics(observationSeconds:60)
        XCTAssertEqual(m.offered,600);XCTAssertEqual(m.replacedBeforeAssignment,599);XCTAssertEqual(m.assigned,1)
        XCTAssertEqual(m.nativeDrawCount,0) // Assignment is never claimed to be a screen draw.
        box.didDraw(600);box.didDraw(600);m=box.metrics(observationSeconds:60)
        XCTAssertEqual(m.nativeDrawCount,1);XCTAssertEqual(m.pendingCapacity,1)
        XCTAssertEqual(m.foregroundVisibleDrawCount,0) // Offline draw/assignment never becomes real display evidence.
        await box.finish()
    }
    @MainActor func testUnapprovedPreviewFailsBeforeTransportAndQuitDefersDuringWork() async throws {
        let initial=MacUSBTransport.constructionCount
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("gh7-preview-rejection-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let file=dir.appendingPathComponent("UNAPPROVED.json");try LabJSON.encoder().encode(plan(status:"UNAPPROVED")).write(to:file)
        let runner=LabContinuousRunner(mailbox:PreviewMailbox())
        do { try await runner.run(planURL:file,outputDirectory:dir,onStatus:{_ in});XCTFail("Must reject") } catch {}
        XCTAssertEqual(MacUSBTransport.constructionCount,initial);XCTAssertNil(runner.pendingTransport)
        let model=LabModel(),lifecycle=LabLifecycleDelegate();lifecycle.model=model
        model.running=true
        XCTAssertEqual(lifecycle.applicationShouldTerminate(NSApplication.shared),.terminateCancel)
        XCTAssertFalse(lifecycle.windowShouldClose(NSWindow()))
        model.running=false
        XCTAssertEqual(lifecycle.applicationShouldTerminate(NSApplication.shared),.terminateNow)
    }
}
