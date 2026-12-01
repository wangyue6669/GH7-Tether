import Foundation
import Darwin
import GH7TetherCore

public enum ComparisonStage: String, Codable, Sendable { case a = "A", a2 = "A2", a2r = "A2-R", b = "B", c = "C" }

/// A human-reviewed stage record, never an authorization. Factory B is filled only after a separately approved run.
public struct ComparisonSummary: Codable, Sendable {
    public let runID: UUID
    public let groupID: UUID
    public let stage: ComparisonStage
    public let source: String
    public let hostID: String
    public let hostBootSessionID: String
    public let expectedCameraSerial: String
    public let expectedLabAppSHA256: String
    public let factoryAppSHA256: String?
    public let fullyClosed: Bool
    public let sessionOpenedSDKUptime: Double?
    public let closureObservedUptime: Double?
    public let closureTimeSource: String
    public let controlledIdleStartedUptime: Double?
    public let controlledIdleEndedUptime: Double?
    public let safeToContinue: Bool
    public let result: String
    public let factoryDynamicConfirmed: Bool
    public let factoryObservationSeconds: Double
    public let predecessorRunID: UUID?
    public let predecessorSHA256: String?
}
/// Three separately approved Mac Lab stages. No automatic group execution or factory-launch channel.
public struct ComparisonPlan: Codable, Sendable {
    public let id: UUID
    public let groupID: UUID
    public let stage: ComparisonStage
    public let status: String
    public let plan: String
    public let expectedHostID: String
    public let expectedHostBootSessionID: String
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerial: String
    public let expectedAppSHA256: String
    public let expiresAt: Date
    public let authorizationNote: String
    public let acceptedUSBReenumeration: Bool?
    public let predecessorAppSHA256: String?
    public let operatorConditionsConfirmed: Bool
    public let operatorColdStartConfirmed: Bool
    public let operatorSameCameraPowerCycleConfirmed: Bool
    public let targetFrameDelaySeconds: Double
    public let maximumLatenessSeconds: Double
    public let idleWaitSeconds: Double
    public let predecessorRunID: UUID?
    public let predecessorSHA256: String?
    public var identityPlan: LabPlan {
        LabPlan(id:id,status:status,plan:"mac-baseline-single-frame-v1",expectedHostID:expectedHostID,
            expectedModel:expectedModel,expectedFirmware:expectedFirmware,expectedSerial:expectedSerial,
            authorizationNote:authorizationNote,expiresAt:expiresAt,totalSubmissionSeconds:30)
    }
    public func validate(hostID: String, bootID: String, now: Date = Date()) throws {
        try identityPlan.validate(hostID:hostID,now:now)
        guard plan == (stage == .a2r ? "mac-m2c3-a2r-single-frame-v1" : "mac-m2c2-aa2bc-single-frame-v1"), [.a,.a2,.a2r,.c].contains(stage),
              id != UUID(uuidString:"00000000-0000-0000-0000-000000000000"),
              groupID != UUID(uuidString:"00000000-0000-0000-0000-000000000000"),
              expectedHostBootSessionID == bootID, !bootID.isEmpty, operatorConditionsConfirmed,
              expectedAppSHA256.count == 64, expectedAppSHA256.allSatisfy(\.isHexDigit),
              targetFrameDelaySeconds == 0.229, maximumLatenessSeconds == 0.030,
              idleWaitSeconds == ([.a2,.a2r].contains(stage) ? 30 : 0) else { throw LabError.rejected("C2阶段、身份、时序或人工条件未获准。") }
        if stage == .a2r {
            guard acceptedUSBReenumeration == true, !operatorColdStartConfirmed,
                  !operatorSameCameraPowerCycleConfirmed,
                  predecessorAppSHA256 == "febeea64884b6839f878f75f44f294eb6334a12db319fb6e21c0d740e9fe56cf",
                  let predecessorRunID, predecessorRunID != id,
                  let hash=predecessorSHA256, hash.count == 64, hash.allSatisfy(\.isHexDigit) else {
                throw LabError.rejected("A2-R requires explicit reenumeration acceptance and retained A provenance; no strict same-cycle claim.")
            }
        } else if stage == .a {
            guard operatorColdStartConfirmed, !operatorSameCameraPowerCycleConfirmed, predecessorRunID == nil, predecessorSHA256 == nil else {
                throw LabError.rejected("A必须独立确认人工冷启动，不能夹带前阶段。")
            }
        } else {
            guard operatorSameCameraPowerCycleConfirmed, !operatorColdStartConfirmed, let predecessorRunID, predecessorRunID != id,
                  let hash=predecessorSHA256, hash.count == 64, hash.allSatisfy(\.isHexDigit) else {
                throw LabError.rejected("缺少同一相机开机周期确认或已关闭的前阶段证据。")
            }
        }
    }
    public func validatePredecessor(_ prior: ComparisonSummary, sha256: String, nowUptime: Double) throws -> Double {
        guard stage != .a, prior.runID == predecessorRunID, sha256 == predecessorSHA256,
              prior.groupID == groupID, prior.hostID == expectedHostID,
              prior.hostBootSessionID == expectedHostBootSessionID, prior.expectedCameraSerial == expectedSerial,
              prior.expectedLabAppSHA256 == (stage == .a2r ? predecessorAppSHA256 : expectedAppSHA256),
              prior.fullyClosed, prior.safeToContinue, let closed=prior.closureObservedUptime,
              closed.isFinite, closed >= 0, closed <= nowUptime else {
            throw LabError.rejected("前阶段身份、摘要、关闭状态或同一Mac开机时钟不匹配。")
        }
        if [.a2,.a2r].contains(stage) {
            guard prior.stage == .a, prior.source == "REAL_USB" else { throw LabError.rejected("A2必须接在本组A之后。") }
        } else {
            guard prior.stage == .b, prior.source == "FACTORY_GUI_OPERATOR",
                  prior.factoryAppSHA256 == "c8cb5539bb950d07bce4d65de3080f7686810879073400da9556caaba52b079f",
                  prior.factoryDynamicConfirmed, prior.factoryObservationSeconds >= 15,
                  prior.factoryObservationSeconds <= 60 else { throw LabError.rejected("C必须有本组已关闭的原厂动态成功记录。") }
        }
        // A2 adds its own declared idle period after approval/predecessor checks, rather than
        // silently counting time spent operating the file picker as the entire idle experiment.
        return nowUptime+idleWaitSeconds
    }
    func predecessor(in output: URL, nowUptime: Double) throws -> Double? {
        guard stage != .a, let predecessorRunID else { return nil }
        let data=try Data(contentsOf:output.appendingPathComponent(predecessorRunID.uuidString).appendingPathComponent("comparison-summary.json"))
        let summary=try LabJSON.decoder().decode(ComparisonSummary.self,from:data)
        let until=try validatePredecessor(summary,sha256:LabJSON.sha(data),nowUptime:nowUptime)
        if stage == .c {
            // Verify the retained A2 -> A chain too; a standalone manually filled B is insufficient.
            guard let a2id=summary.predecessorRunID, let a2hash=summary.predecessorSHA256 else { throw LabError.rejected("B记录缺少本组A2来源。") }
            let a2data=try Data(contentsOf:output.appendingPathComponent(a2id.uuidString).appendingPathComponent("comparison-summary.json"))
            let a2=try LabJSON.decoder().decode(ComparisonSummary.self,from:a2data)
            guard LabJSON.sha(a2data)==a2hash, a2.stage == .a2, a2.runID == a2id,
                  a2.groupID==groupID, a2.hostID==expectedHostID, a2.hostBootSessionID==expectedHostBootSessionID,
                  a2.expectedLabAppSHA256==expectedAppSHA256, a2.expectedCameraSerial==expectedSerial,
                  a2.source=="REAL_USB", a2.fullyClosed, a2.safeToContinue,
                  let aid=a2.predecessorRunID, let ahash=a2.predecessorSHA256,
                  let a2opened=a2.sessionOpenedSDKUptime,
                  let idleStart=a2.controlledIdleStartedUptime, let idleEnd=a2.controlledIdleEndedUptime,
                  let a2closed=a2.closureObservedUptime, a2closed <= summary.closureObservedUptime! else { throw LabError.rejected("B的A2来源不完整或不匹配。") }
            let adata=try Data(contentsOf:output.appendingPathComponent(aid.uuidString).appendingPathComponent("comparison-summary.json"))
            let a=try LabJSON.decoder().decode(ComparisonSummary.self,from:adata)
            guard LabJSON.sha(adata)==ahash, a.stage == .a, a.runID==aid, a.groupID==groupID,
                  a.hostID==expectedHostID, a.hostBootSessionID==expectedHostBootSessionID,
                  a.expectedCameraSerial==expectedSerial, a.expectedLabAppSHA256==expectedAppSHA256,
                  a.source=="REAL_USB", a.fullyClosed, a.safeToContinue,
                  let aclosed=a.closureObservedUptime, aclosed <= idleStart, idleEnd-idleStart >= 30,
                  idleEnd-idleStart <= 31, idleEnd <= a2opened, a2opened <= a2closed else { throw LabError.rejected("A2缺少有效A关闭及空闲窗口来源。") }
        }
        return until
    }
}

/// Host scheduling only, not a camera command. Actual API entry is admitted in [ACK+229ms,ACK+259ms].
public struct ComparisonFrameWindow: Sendable {
    public private(set) var ackUptime: Double?
    public init() {}
    public mutating func observeStartACK(_ uptime: Double) throws {
        guard ackUptime == nil, uptime.isFinite, uptime >= 0 else { throw LabError.rejected("重复或非法Start ACK。") }
        ackUptime=uptime
    }
    public var earliest: Double? { ackUptime.map{$0+0.229} }
    public var latest: Double? { ackUptime.map{$0+0.259} }
    public func validateSubmission(_ uptime: Double) throws {
        guard let earliest, let latest, uptime >= earliest, uptime <= latest else {
            throw LabError.rejected("C2唯一Get未在229ms目标/+30ms容差内提交；中止，不重试。")
        }
    }
}
extension LabMachine {
    public static func bootSessionID() throws -> String {
        var length=0
        guard sysctlbyname("kern.bootsessionuuid",nil,&length,nil,0)==0, length>1, length<1024 else {
            throw LabError.rejected("无法核验Mac开机周期。")
        }
        var bytes=[CChar](repeating:0,count:length)
        guard sysctlbyname("kern.bootsessionuuid",&bytes,&length,nil,0)==0 else { throw LabError.rejected("无法核验Mac开机周期。") }
        return String(cString:bytes)
    }
}
