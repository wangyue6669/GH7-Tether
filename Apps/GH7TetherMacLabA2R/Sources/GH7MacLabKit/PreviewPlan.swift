import Foundation
import GH7TetherCore

/// Separate future hardware approval. No approved M2-D file is shipped or generated automatically.
public struct PreviewPlan: Codable, Sendable {
    public let id: UUID
    public let status: String
    public let plan: String
    public let expectedHostID: String
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerial: String
    public let authorizationNote: String
    public let expiresAt: Date
    public let coldStartEvidenceSHA256: String
    public let policy: ContinuousLiveViewPolicy
    public func validate(hostID: String, now: Date = Date()) throws {
        try policy.validate()
        let evidenceDigest = coldStartEvidenceSHA256.lowercased().utf8
        guard status == "HUMAN_APPROVED", ["mac-m2d-preview60-v1", "mac-m3-preview60-v1", "mac-m3-preview300-v1"].contains(plan), hostID == expectedHostID,
              !expectedHostID.isEmpty, expectedModel == "DC-GH7", expectedFirmware == "1.8",
              expectedSerial == "000000000000000000XFR2409230005", !authorizationNote.isEmpty,
              id.uuidString != "00000000-0000-0000-0000-000000000000",
              evidenceDigest.count == 64, evidenceDigest.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              Set(evidenceDigest).count > 1,
              expiresAt.timeIntervalSince(now) >= 90, expiresAt.timeIntervalSince(now) <= 300 else {
            throw LabError.rejected("M2-D尚未独立批准、冷启动参照缺失、身份不符或授权余量不足；不创建ICC。")
        }
    }
    var identityPlan: LabPlan {
        LabPlan(id:id,status:status,plan:plan,expectedHostID:expectedHostID,expectedModel:expectedModel,
            expectedFirmware:expectedFirmware,expectedSerial:expectedSerial,authorizationNote:authorizationNote,
            expiresAt:expiresAt,totalSubmissionSeconds:policy.durationSeconds + 30)
    }
    func authorization() throws -> ContinuousLiveViewAuthorization {
        try ContinuousLiveViewAuthorization(identity: FirstFrameObservationAuthorization(id:id,
            expectedModel:expectedModel,expectedFirmware:expectedFirmware,expectedSerialNumber:expectedSerial,
            humanAuthorizationNote:authorizationNote,expiresAt:expiresAt,policy:FirstFrameObservationPolicy()),policy:policy)
    }
}
/// Count/order defense separate from the frozen single-frame gate. Core enforces recovery semantics.
struct PreviewCommandGate {
    private let m3ColdStart: Bool
    private var identityAttempted = false, identityMatched = false, startAttempted = false
    private var startRejected = false, startMatched = false, pendingFrame = false, stopped = false
    private var vendorInitAttempted = false, vendorInitMatched = false, vendorInitRejected = false
    private var defensiveStopAttempted = false, defensiveStopMatched = false
    private var preStartMonitorOffAttempted = false, preStartMonitorOffMatched = false
    private var cleanupMonitorOffAttempted = false
    private var frames = 0
    private let maximumFrames: Int
    init(m3ColdStart: Bool = false, maximumFrames: Int = 600) { self.m3ColdStart = m3ColdStart; self.maximumFrames = maximumFrames }
    mutating func admit(command: Data, outData: Data?, cleanup: Bool = false) throws {
        guard outData == nil, command.count >= 12, try PTPCodec.uint32(command,at:0) == command.count,
              try PTPCodec.uint16(command,at:4) == 1 else { throw LabError.rejected("非法预览命令容器。") }
        let op = try PTPCodec.uint16(command,at:6)
        if cleanup {
            let needsCleanup = startAttempted ? !startRejected : m3ColdStart && vendorInitAttempted && !vendorInitRejected
            if needsCleanup, command.count == 16, !cleanupMonitorOffAttempted {
                let selector = try PTPCodec.uint32(command, at: 12)
                if op == 0x9412, selector == 0x0d000011, !stopped {
                    stopped = true
                    return
                }
                if m3ColdStart, op == 0x9705, selector == 0x800500f1 {
                    cleanupMonitorOffAttempted = true
                    stopped = true
                    return
                }
            }
            throw LabError.rejected("预览尾段清理超出白名单或已经提交。")
        }
        guard !stopped else { throw LabError.rejected("预览已进入尾段清理。") }
        if op == 0x1001, command.count == 12, !identityAttempted { identityAttempted = true; return }
        if m3ColdStart, op == 0x9102, command.count == 16,
           try PTPCodec.uint32(command,at:12) == 0x00010001,
           identityMatched, !vendorInitAttempted { vendorInitAttempted = true; return }
        if op == 0x9412, command.count == 16 {
            let p = try PTPCodec.uint32(command,at:12)
            if m3ColdStart, p == 0x0d000011, !startAttempted,
               vendorInitMatched, !defensiveStopAttempted { defensiveStopAttempted = true; return }
            if p == 0x0d000010, identityMatched, !startAttempted,
               (!m3ColdStart || (vendorInitMatched && defensiveStopMatched && preStartMonitorOffMatched)) {
                startAttempted = true; return
            }
        }
        if m3ColdStart, op == 0x9705, command.count == 16,
           try PTPCodec.uint32(command,at:12) == 0x800500f1 {
            if !startAttempted, defensiveStopMatched, !preStartMonitorOffAttempted {
                preStartMonitorOffAttempted = true; return
            }
        }
        if op == 0x9706, command.count == 12, startMatched, !stopped, !pendingFrame, frames < maximumFrames {
            frames += 1; pendingFrame = true; return
        }
        throw LabError.rejected("预览白名单、次数或串行条件不满足。")
    }
    mutating func observe(command: Data, response: Data, inData: Data, plan: LabPlan, cleanup: Bool = false) throws {
        let r = try PTPResponse.parse(response), op = try PTPCodec.uint16(command,at:6)
        guard !cleanup else { return }
        if op == 0x1001, r.isSuccess {
            let i = try CameraDeviceInfo.parse(inData)
            guard i.model == plan.expectedModel, i.deviceVersion == plan.expectedFirmware, i.serialNumber == plan.expectedSerial else { throw LabError.rejected("预览DeviceInfo不匹配。") }
            identityMatched = true
        }
        if m3ColdStart, op == 0x9102 { vendorInitMatched = r.isSuccess; vendorInitRejected = !r.isSuccess }
        if op == 0x9412, try PTPCodec.uint32(command,at:12) == 0x0d000011, !startAttempted { defensiveStopMatched = r.isSuccess }
        if m3ColdStart, op == 0x9705, !startAttempted { preStartMonitorOffMatched = r.isSuccess }
        if op == 0x9412, try PTPCodec.uint32(command,at:12) == 0x0d000010 { startMatched = r.isSuccess; startRejected = !r.isSuccess }
        if op == 0x9706 {
            pendingFrame = false
            if !(r.parameters.isEmpty && ((r.isSuccess && !inData.isEmpty) || (r.code == 0x2019 && inData.isEmpty))) {
                // Prevent the transport gate from admitting another Get even if the caller is buggy.
                startMatched = false
            }
        }
    }
}
enum LabTransportGate {
    case baseline(BaselineCommandGate), preview(PreviewCommandGate), recipe(RecipeCommandGate)
    mutating func admit(command: Data, outData: Data?, cleanup: Bool) throws {
        switch self {
        case .baseline(var g): try g.admit(command:command,outData:outData); self = .baseline(g)
        case .preview(var g): try g.admit(command:command,outData:outData,cleanup:cleanup); self = .preview(g)
        case .recipe(var g): try g.admit(command:command,outData:outData,cleanup:cleanup); self = .recipe(g)
        }
    }
    mutating func observe(command: Data, response: Data, inData: Data, plan: LabPlan, cleanup: Bool) throws {
        switch self {
        case .baseline(var g): try g.observe(command:command,response:response,inData:inData,plan:plan); self = .baseline(g)
        case .preview(var g): try g.observe(command:command,response:response,inData:inData,plan:plan,cleanup:cleanup); self = .preview(g)
        case .recipe(var g): try g.observe(command:command,response:response,inData:inData,plan:plan); self = .recipe(g)
        }
    }
}
