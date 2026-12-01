import XCTest
import Foundation
@testable import GH7MacLabKit

final class ComparisonSafetyTests: XCTestCase {
    private let group=UUID(), priorID=UUID()
    private let appHash=String(repeating:"a",count:64), proofHash=String(repeating:"b",count:64)
    private func plan(stage: ComparisonStage = .a, status: String = "HUMAN_APPROVED", changes: [String:Any] = [:]) throws -> ComparisonPlan {
        var d:[String:Any]=["id":UUID().uuidString,"groupID":group.uuidString,"stage":stage.rawValue,
            "status":status,"plan":"mac-m2c2-aa2bc-single-frame-v1","expectedHostID":"SYNTHETIC_MAC",
            "expectedHostBootSessionID":"SYNTHETIC_BOOT","expectedModel":"DC-GH7","expectedFirmware":"1.8",
            "expectedSerial":"000000000000000000XFR2409230005","expectedAppSHA256":appHash,
            "expiresAt":ISO8601DateFormatter().string(from:Date().addingTimeInterval(240)),
            "authorizationNote":"SYNTHETIC_ONLY_NOT_HARDWARE_PERMISSION","operatorConditionsConfirmed":true,
            "operatorColdStartConfirmed":stage == .a,"operatorSameCameraPowerCycleConfirmed":stage != .a,
            "targetFrameDelaySeconds":0.229,"maximumLatenessSeconds":0.030,"idleWaitSeconds":stage == .a2 ? 30 : 0]
        if stage != .a { d["predecessorRunID"]=priorID.uuidString;d["predecessorSHA256"]=proofHash }
        changes.forEach{d[$0.key]=$0.value}
        return try LabJSON.decoder().decode(ComparisonPlan.self,from:JSONSerialization.data(withJSONObject:d))
    }
    private func summary(stage: ComparisonStage = .a, groupID: UUID? = nil, closed: Bool = true,
                         safe: Bool = true, factoryDynamic: Bool = false, boot: String = "SYNTHETIC_BOOT") -> ComparisonSummary {
        ComparisonSummary(runID:priorID,groupID:groupID ?? group,stage:stage,source:stage == .b ? "FACTORY_GUI_OPERATOR":"REAL_USB",
            hostID:"SYNTHETIC_MAC",hostBootSessionID:boot,expectedCameraSerial:"000000000000000000XFR2409230005",
            expectedLabAppSHA256:appHash,factoryAppSHA256:stage == .b ? "c8cb5539bb950d07bce4d65de3080f7686810879073400da9556caaba52b079f":nil,
            fullyClosed:closed,sessionOpenedSDKUptime:90,closureObservedUptime:100,closureTimeSource:"SYNTHETIC",
            controlledIdleStartedUptime:nil,controlledIdleEndedUptime:nil,safeToContinue:safe,
            result:"SYNTHETIC",factoryDynamicConfirmed:factoryDynamic,factoryObservationSeconds:factoryDynamic ? 15:0,
            predecessorRunID:nil,predecessorSHA256:nil)
    }
    func testC2ScopeIsSeparateAndCannotAuthorizeFactoryContinuousOrAlteredTiming() throws {
        try plan().validate(hostID:"SYNTHETIC_MAC",bootID:"SYNTHETIC_BOOT")
        XCTAssertEqual(try plan().identityPlan.coreAuthorization().policy.maximumRequests,1)
        XCTAssertEqual(try plan().identityPlan.coreAuthorization().policy.initialWaitSeconds,0.2)
        for p in [try plan(stage:.b),try plan(status:"UNAPPROVED"),try plan(changes:["targetFrameDelaySeconds":0.2]),
                  try plan(changes:["maximumLatenessSeconds":1]),try plan(changes:["operatorColdStartConfirmed":false]),
                  try plan(changes:["operatorSameCameraPowerCycleConfirmed":true]),try plan(stage:.a2,changes:["operatorColdStartConfirmed":true]),
                  try plan(stage:.a2,changes:["idleWaitSeconds":29]),try plan(changes:["plan":"mac-m2d-preview60-v1"])] {
            XCTAssertThrowsError(try p.validate(hostID:"SYNTHETIC_MAC",bootID:"SYNTHETIC_BOOT"))
        }
        XCTAssertThrowsError(try plan().validate(hostID:"OTHER",bootID:"SYNTHETIC_BOOT"))
        XCTAssertThrowsError(try plan().validate(hostID:"SYNTHETIC_MAC",bootID:"REBOOTED"))
    }
    func testA2RequiresSameGroupClosedPredecessorAndAddsActualThirtySecondIdle() throws {
        let p=try plan(stage:.a2)
        XCTAssertEqual(try p.validatePredecessor(summary(),sha256:proofHash,nowUptime:120),150)
        for s in [summary(groupID:UUID()),summary(closed:false),summary(safe:false),summary(boot:"OTHER_BOOT"),summary(stage:.b)] {
            XCTAssertThrowsError(try p.validatePredecessor(s,sha256:proofHash,nowUptime:120))
        }
        XCTAssertThrowsError(try p.validatePredecessor(summary(),sha256:appHash,nowUptime:120))
        XCTAssertThrowsError(try p.validatePredecessor(summary(),sha256:proofHash,nowUptime:99))
    }
    func testCRequiresRealOperatorDynamicFactoryRecordAndItsRetainedChain() throws {
        let p=try plan(stage:.c)
        XCTAssertThrowsError(try p.validatePredecessor(summary(stage:.b),sha256:proofHash,nowUptime:120))
        XCTAssertEqual(try p.validatePredecessor(summary(stage:.b,factoryDynamic:true),sha256:proofHash,nowUptime:120),120)
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("gh7-c2-missing-chain-"+UUID().uuidString)
        let prior=dir.appendingPathComponent(priorID.uuidString);try FileManager.default.createDirectory(at:prior,withIntermediateDirectories:true)
        let data=try LabJSON.encoder().encode(summary(stage:.b,factoryDynamic:true))
        try data.write(to:prior.appendingPathComponent("comparison-summary.json"))
        let validDigestPlan=try plan(stage:.c,changes:["predecessorSHA256":LabJSON.sha(data)])
        XCTAssertThrowsError(try validDigestPlan.predecessor(in:dir,nowUptime:120)) // B cannot stand alone without A/A2.
    }
    func testA2RIsExplicitExplorationAndKeepsSingleFrameBounds() throws {
        let flags: [String:Any] = ["plan":"mac-m2c3-a2r-single-frame-v1",
            "acceptedUSBReenumeration":true,"operatorSameCameraPowerCycleConfirmed":false,"idleWaitSeconds":30,
            "predecessorAppSHA256":"febeea64884b6839f878f75f44f294eb6334a12db319fb6e21c0d740e9fe56cf"]
        let p=try plan(stage:.a2r,changes:flags)
        try p.validate(hostID:"SYNTHETIC_MAC",bootID:"SYNTHETIC_BOOT")
        XCTAssertEqual(try p.identityPlan.coreAuthorization().policy.maximumRequests,1)
        var proof=try JSONSerialization.jsonObject(with:LabJSON.encoder().encode(summary())) as! [String:Any]
        proof["expectedLabAppSHA256"]=flags["predecessorAppSHA256"]
        let prior=try LabJSON.decoder().decode(ComparisonSummary.self,from:JSONSerialization.data(withJSONObject:proof))
        XCTAssertEqual(try p.validatePredecessor(prior,sha256:proofHash,nowUptime:120),150)
        for delta: [String:Any] in [["acceptedUSBReenumeration":false], ["operatorSameCameraPowerCycleConfirmed":true],
            ["operatorColdStartConfirmed":true], ["plan":"mac-m2c2-aa2bc-single-frame-v1"],
            ["idleWaitSeconds":0], ["targetFrameDelaySeconds":0.2]] {
            var altered=flags;delta.forEach{altered[$0.key]=$0.value}
            XCTAssertThrowsError(try plan(stage:.a2r,changes:altered).validate(hostID:"SYNTHETIC_MAC",bootID:"SYNTHETIC_BOOT"))
        }
        XCTAssertThrowsError(try plan(stage:.c).validatePredecessor(summary(stage:.a2r),sha256:proofHash,nowUptime:120))
    }
    func testSDKFrameWindowNeverSendsEarlyAndMissedWindowCannotMoveToLaterTime() throws {
        var window=ComparisonFrameWindow()
        XCTAssertThrowsError(try window.validateSubmission(10))
        try window.observeStartACK(10)
        XCTAssertThrowsError(try window.observeStartACK(11))
        XCTAssertThrowsError(try window.validateSubmission(10.215))
        try window.validateSubmission(10.229)
        try window.validateSubmission(10.245)
        XCTAssertThrowsError(try window.validateSubmission(10.260))
        XCTAssertEqual(window.ackUptime,10) // A late host cannot relabel the ACK to make a request legal.
    }
    func testCompleteRetainedChainAdmitsCButChangedA2EvidenceRejectsIt() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("gh7-c2-chain-"+UUID().uuidString)
        let aid=UUID(), a2id=UUID()
        func save(_ base: ComparisonSummary, id: UUID, changes: [String:Any]) throws -> String {
            var value=try JSONSerialization.jsonObject(with:LabJSON.encoder().encode(base)) as! [String:Any]
            value["runID"]=id.uuidString;changes.forEach{value[$0.key]=$0.value}
            let bytes=try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
            let folder=dir.appendingPathComponent(id.uuidString);try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try bytes.write(to:folder.appendingPathComponent("comparison-summary.json"));return LabJSON.sha(bytes)
        }
        let ahash=try save(summary(),id:aid,changes:[:])
        let a2hash=try save(summary(stage:.a2),id:a2id,changes:["sessionOpenedSDKUptime":150,"closureObservedUptime":151,
            "controlledIdleStartedUptime":120,"controlledIdleEndedUptime":150,
            "predecessorRunID":aid.uuidString,"predecessorSHA256":ahash])
        let bhash=try save(summary(stage:.b,factoryDynamic:true),id:priorID,changes:["closureObservedUptime":200,
            "predecessorRunID":a2id.uuidString,"predecessorSHA256":a2hash])
        let p=try plan(stage:.c,changes:["predecessorSHA256":bhash])
        XCTAssertEqual(try p.predecessor(in:dir,nowUptime:210),210)
        try Data("CHANGED_SYNTHETIC_RECORD".utf8).write(to:dir.appendingPathComponent(a2id.uuidString).appendingPathComponent("comparison-summary.json"))
        XCTAssertThrowsError(try p.predecessor(in:dir,nowUptime:210))
    }
    @MainActor func testUnapprovedComparisonRejectsBeforeICCConstruction() async throws {
        let count=MacUSBTransport.constructionCount
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("gh7-c2-unapproved-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let file=dir.appendingPathComponent("UNAPPROVED.json");try LabJSON.encoder().encode(plan(status:"UNAPPROVED")).write(to:file)
        let runner=LabHardwareRunner()
        do { try await runner.run(planURL:file,outputDirectory:dir,onImage:{_ in},onStatus:{_ in});XCTFail("Must reject") } catch {}
        XCTAssertEqual(count,MacUSBTransport.constructionCount);XCTAssertNil(runner.pendingTransport)
    }
}
