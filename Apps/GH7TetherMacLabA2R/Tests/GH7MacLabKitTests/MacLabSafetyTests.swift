import XCTest
import Foundation
import CoreGraphics
import ImageIO
import GH7TetherCore
@testable import GH7MacLabKit

/// Every response and image produced in this file is SYNTHETIC, never GH7 evidence.
final class MacLabSafetyTests: XCTestCase {
    @MainActor func testBufferedManifestMatchesLegacyBytesAndIncludesLateEvidence() throws {
        let bufferedDir = temp("buffered-manifest"), legacyDir = temp("legacy-manifest")
        defer {
            try? FileManager.default.removeItem(at: bufferedDir)
            try? FileManager.default.removeItem(at: legacyDir)
        }
        let buffered = try EvidenceJournal(folder: bufferedDir, bufferManifest: true)
        let legacy = try EvidenceJournal(folder: legacyDir)
        let bufferedManifest = bufferedDir.appendingPathComponent("SHA256.json")
        let legacyManifest = legacyDir.appendingPathComponent("SHA256.json")
        for (name, data) in [("z.bin", Data([1, 2])), ("a.bin", Data([3]))] {
            try buffered.save(data, name)
            try legacy.save(data, name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bufferedManifest.path))
        buffered.finish()
        XCTAssertEqual(try Data(contentsOf: bufferedManifest), try Data(contentsOf: legacyManifest))
        try buffered.save(Data([4]), "late.bin")
        try legacy.save(Data([4]), "late.bin")
        XCTAssertEqual(try Data(contentsOf: bufferedManifest), try Data(contentsOf: legacyManifest))
    }
    @MainActor func testSecondHardwareEntryAcrossRunnersRejectsBeforeConsumingNonce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gh7-hardware-admission-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        var constructed = 0
        let admission = HardwareRunAdmission { constructed }
        let first = UUID(), next = UUID()
        try admission.consume(first, directory: root)
        constructed = 1
        let hardware = LabHardwareRunner(admission: admission)
        let continuous = LabContinuousRunner(mailbox: PreviewMailbox(), admission: admission)
        let missingPlan = root.appendingPathComponent("new-approval.json")
        let entries: [() async throws -> Void] = [
            { try await hardware.run(planURL: missingPlan, outputDirectory: root, onImage: { _ in }, onStatus: { _ in }) },
            { try await hardware.runRecipe(planURL: missingPlan, outputDirectory: root, onStatus: { _ in }) },
            { try await continuous.run(planURL: missingPlan, outputDirectory: root, onStatus: { _ in }) }
        ]
        for entry in entries {
            do { try await entry(); XCTFail("Expected the same-process hardware entry to be rejected") }
            catch { XCTAssertTrue(error.localizedDescription.contains("重启 App"), "\(error)") }
        }
        XCTAssertThrowsError(try admission.consume(next, directory: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [first.uuidString + ".used"])
        XCTAssertNil(hardware.pendingTransport)
        XCTAssertNil(continuous.pendingTransport)
    }
    private func plan(status: String = "HUMAN_APPROVED", mode: String = "mac-baseline-single-frame-v1", host: String = "SYNTHETIC_MAC", seconds: Double = 30) throws -> LabPlan {
        let value: [String: Any] = ["id":UUID().uuidString,"status":status,"plan":mode,"expectedHostID":host,
            "expectedModel":"DC-GH7","expectedFirmware":"1.8","expectedSerial":"000000000000000000XFR2409230005",
            "authorizationNote":"SYNTHETIC_TEST_ONLY_NOT_HARDWARE_PERMISSION", "expiresAt":ISO8601DateFormatter().string(from:Date().addingTimeInterval(200)),"totalSubmissionSeconds":seconds]
        return try LabJSON.decoder().decode(LabPlan.self,from:JSONSerialization.data(withJSONObject:value))
    }
    private func response(_ code: UInt16 = 0x2001) -> Data {
        var d = Data(); PTPCodec.append(UInt32(12),to:&d); PTPCodec.append(UInt16(3),to:&d); PTPCodec.append(code,to:&d); PTPCodec.append(UInt32(777),to:&d); return d
    }
    private func identity() -> Data {
        var d = Data(); PTPCodec.append(UInt16(100),to:&d); PTPCodec.append(UInt32(0),to:&d); PTPCodec.append(UInt16(100),to:&d)
        func text(_ s: String) { let words=Array(s.utf16)+[0];d.append(UInt8(words.count)); for w in words { PTPCodec.append(w,to:&d) } }
        text(""); PTPCodec.append(UInt16(0),to:&d)
        for _ in 0..<5 { PTPCodec.append(UInt32(0),to:&d) }
        text("Panasonic"); text("DC-GH7"); text("1.8"); text("000000000000000000XFR2409230005");return d
    }
    private func temp(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("gh7-maclab-"+name+"-"+UUID().uuidString) }
    func testUnapprovedWrongHostAndUnimplementedContinuousPlansRejectBeforeIO() throws {
        XCTAssertThrowsError(try plan(status:"UNAPPROVED").validate(hostID:"SYNTHETIC_MAC"))
        XCTAssertThrowsError(try plan().validate(hostID:"DIFFERENT_MAC"))
        for mode in ["preview60","preview300","cycle3","scan-opcodes"] { XCTAssertThrowsError(try plan(mode:mode).validate(hostID:"SYNTHETIC_MAC")) }
        XCTAssertThrowsError(try plan(seconds:31).validate(hostID:"SYNTHETIC_MAC"))
        let p=try plan(); try p.validate(hostID:"SYNTHETIC_MAC");XCTAssertThrowsError(try p.validate(hostID:"SYNTHETIC_MAC",now:Date().addingTimeInterval(400)))
    }
    func testMissingSignedCapabilitiesFailClosedBeforeHardware() throws {
        var rights = Dictionary(uniqueKeysWithValues: SigningPreflight.required.map { ($0, true as Any) })
        try SigningPreflight.require(entitlements:rights,runtime:true)
        rights.removeValue(forKey:"com.apple.security.personal-information.photos-library")
        XCTAssertThrowsError(try SigningPreflight.require(entitlements:rights,runtime:true))
        XCTAssertThrowsError(try SigningPreflight.require(entitlements:rights,runtime:false))
    }
    func testNonceIsDurableAndSingleUse() throws {
        let dir=temp("nonce"),id=UUID();try LabNonce.consume(id,directory:dir)
        XCTAssertThrowsError(try LabNonce.consume(id,directory:dir))
        XCTAssertTrue(FileManager.default.fileExists(atPath:dir.appendingPathComponent(id.uuidString+".used").path))
    }
    @MainActor func testLogicalTimeoutCannotReleasePhysicalLeaseAndStaleCallbacksCannotClearIt() throws {
        let lease=PhysicalFlightLease();let first=try lease.acquire()
        // No completion occurs at logical timeout: owner must stay and another SDK request is rejected.
        XCTAssertEqual(lease.owner,first);XCTAssertThrowsError(try lease.acquire())
        XCTAssertFalse(lease.complete(UUID()));XCTAssertThrowsError(try lease.acquire())
        XCTAssertTrue(lease.complete(first));let second=try lease.acquire()
        XCTAssertFalse(lease.complete(first));XCTAssertEqual(lease.owner,second);XCTAssertTrue(lease.complete(second))
    }
    func testBaselineGateForbidsVendorMonitorQualityAndReplay() throws {
        var gate=BaselineCommandGate();let p=try plan()
        let info=try PTPCodec.command(opcode:0x1001,transactionID:1)
        let start=try PTPCodec.command(opcode:0x9412,transactionID:2,parameters:[0x0d000010])
        let get=try PTPCodec.command(opcode:0x9706,transactionID:3)
        let stop=try PTPCodec.command(opcode:0x9412,transactionID:4,parameters:[0x0d000011])
        XCTAssertThrowsError(try gate.admit(command:start,outData:nil))
        try gate.admit(command:info,outData:nil);try gate.observe(command:info,response:response(),inData:identity(),plan:p)
        for op: UInt16 in [0x9102,0x9103,0x9705,0x9414,0x9415,0x940b,0x940c] { XCTAssertThrowsError(try gate.admit(command:PTPCodec.command(opcode:op,transactionID:2),outData:nil)) }
        try gate.admit(command:start,outData:nil);try gate.observe(command:start,response:response(),inData:Data(),plan:p)
        try gate.admit(command:get,outData:nil);XCTAssertThrowsError(try gate.admit(command:get,outData:nil))
        try gate.admit(command:stop,outData:nil);XCTAssertThrowsError(try gate.admit(command:stop,outData:nil));XCTAssertThrowsError(try gate.admit(command:start,outData:nil))
    }
    func testRejectedStartDoesNotAuthorizeFrameOrCleanupStop() throws {
        var gate=BaselineCommandGate();let p=try plan();let info=try PTPCodec.command(opcode:0x1001,transactionID:1)
        try gate.admit(command:info,outData:nil);try gate.observe(command:info,response:response(),inData:identity(),plan:p)
        let start=try PTPCodec.command(opcode:0x9412,transactionID:2,parameters:[0x0d000010]);try gate.admit(command:start,outData:nil)
        try gate.observe(command:start,response:response(0x2019),inData:Data(),plan:p)
        XCTAssertThrowsError(try gate.admit(command:PTPCodec.command(opcode:0x9706,transactionID:3),outData:nil))
        XCTAssertThrowsError(try gate.admit(command:PTPCodec.command(opcode:0x9412,transactionID:3,parameters:[0x0d000011]),outData:nil))
    }
    func testM2BBoundedPlanUsesSharedEightRequestPolicyWithoutExpandingLegacyPlan() throws {
        XCTAssertEqual(try plan().coreAuthorization().policy.maximumRequests, 1)
        let bounded = try plan(mode: "mac-m2b-bounded-first-frame-v1")
        try bounded.validate(hostID: "SYNTHETIC_MAC")
        let policy = try bounded.coreAuthorization().policy
        XCTAssertEqual(policy.maximumRequests, 8)
        XCTAssertEqual(policy.observationSeconds, 3)
        XCTAssertEqual(policy.initialWaitSeconds, 0.2)
        XCTAssertEqual(policy.retryWaitSeconds, 0.1)
        XCTAssertEqual(policy.minimumSubmissionBudgetSeconds, 0.4)
    }
    func testM2BGateWaitsForEachReplyAndStopsAtEightSoftObservations() throws {
        let p = try plan(mode: "mac-m2b-bounded-first-frame-v1")
        var gate = BaselineCommandGate(plan: p)
        let info = try PTPCodec.command(opcode: 0x1001, transactionID: 1)
        try gate.admit(command: info, outData: nil)
        try gate.observe(command: info, response: response(), inData: identity(), plan: p)
        let start = try PTPCodec.command(opcode: 0x9412, transactionID: 2, parameters: [0x0d000010])
        try gate.admit(command: start, outData: nil)
        try gate.observe(command: start, response: response(), inData: Data(), plan: p)
        let get = try PTPCodec.command(opcode: 0x9706, transactionID: 3)
        // Synthetic metadata-only record, no JPEG and no actual hardware source.
        let noImage = Data([1,0,0,0x17,8,0,0,0,0,0,0,0,32,0,0,0,
                            2,0,0,0x17,8,0,0,0,0,0,0,0,12,0,0,0])
        for index in 0..<8 {
            try gate.admit(command: get, outData: nil)
            XCTAssertThrowsError(try gate.admit(command: get, outData: nil))
            try gate.observe(command: get, response: response(index % 2 == 0 ? 0x2019 : 0x2001),
                             inData: index % 2 == 0 ? Data() : noImage, plan: p)
        }
        XCTAssertThrowsError(try gate.admit(command: get, outData: nil))
        let stop = try PTPCodec.command(opcode: 0x9412, transactionID: 11, parameters: [0x0d000011])
        try gate.admit(command: stop, outData: nil)
        XCTAssertThrowsError(try gate.admit(command: stop, outData: nil))
    }
    func testM2BGateRejectsFurtherFramesAfterUnexpectedOrPositivePayload() throws {
        for (code, data) in [(UInt16(0x2005), Data()), (0x2001, Data([0xff,0xd8,0xff,0xd9])), (0x2019, Data([1]))] {
            let p = try plan(mode: "mac-m2b-bounded-first-frame-v1")
            var gate = BaselineCommandGate(plan: p)
            let info = try PTPCodec.command(opcode: 0x1001, transactionID: 1)
            try gate.admit(command: info, outData: nil)
            try gate.observe(command: info, response: response(), inData: identity(), plan: p)
            let start = try PTPCodec.command(opcode: 0x9412, transactionID: 2, parameters: [0x0d000010])
            try gate.admit(command: start, outData: nil)
            try gate.observe(command: start, response: response(), inData: Data(), plan: p)
            let get = try PTPCodec.command(opcode: 0x9706, transactionID: 3)
            try gate.admit(command: get, outData: nil)
            try gate.observe(command: get, response: response(code), inData: data, plan: p)
            XCTAssertThrowsError(try gate.admit(command: get, outData: nil))
        }
    }
    func testUnknownStartOutcomeAllowsOnlyOneAlreadyScopedStop() throws {
        var gate=BaselineCommandGate();let p=try plan();let info=try PTPCodec.command(opcode:0x1001,transactionID:1)
        try gate.admit(command:info,outData:nil);try gate.observe(command:info,response:response(),inData:identity(),plan:p)
        try gate.admit(command:PTPCodec.command(opcode:0x9412,transactionID:2,parameters:[0x0d000010]),outData:nil)
        let stop=try PTPCodec.command(opcode:0x9412,transactionID:3,parameters:[0x0d000011])
        XCTAssertThrowsError(try gate.admit(command:PTPCodec.command(opcode:0x9706,transactionID:3),outData:nil))
        try gate.admit(command:stop,outData:nil);XCTAssertThrowsError(try gate.admit(command:stop,outData:nil))
    }
    @MainActor func testJournalDoesNotOverwriteAttemptAndVerifiesRawHash() throws {
        let dir=temp("evidence");let j=try EvidenceJournal(folder:dir);let data=Data([0x12,0x34,0x56])
        try j.save(data,"raw.bin");j.record("synthetic");XCTAssertThrowsError(try EvidenceJournal(folder:dir))
        let hashes=try JSONDecoder().decode([String:String].self,from:Data(contentsOf:dir.appendingPathComponent("SHA256.json")))
        XCTAssertEqual(hashes["raw.bin"],LabJSON.sha(try Data(contentsOf:dir.appendingPathComponent("raw.bin"))))
    }
    func testImageIOActuallyRasterizesSyntheticJPEGAndRejectsSignatureOnly() async throws {
        let pixels=Data([255,0,0,255,0,255,0,255,0,0,255,255,255,255,0,255])
        let provider=CGDataProvider(data:pixels as CFData)!
        let raster=CGImage(width:2,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:8,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
        let jpeg=NSMutableData();let dest=CGImageDestinationCreateWithData(jpeg,"public.jpeg" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,raster,nil);XCTAssertTrue(CGImageDestinationFinalize(dest))
        let decoder=MacJPEGDecoder();let decoded=try await decoder.decode(LiveViewFrame(imageData:jpeg as Data,encoding:.jpeg,receivedAt:Date()))
        XCTAssertEqual(decoded.width,2);XCTAssertEqual(decoded.height,2);XCTAssertFalse(decoded.pixelDigest.isEmpty)
        do { _=try await decoder.decode(LiveViewFrame(imageData:Data([0xff,0xd8,0x42,0xff,0xd9]),encoding:.jpeg,receivedAt:Date()));XCTFail("Signature-only bytes must not be accepted") } catch {}
    }
}
