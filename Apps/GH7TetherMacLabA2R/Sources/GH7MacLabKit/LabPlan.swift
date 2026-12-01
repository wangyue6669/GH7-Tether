import Foundation
import CryptoKit
import GH7TetherCore

public enum LabError: Error, LocalizedError {
    case rejected(String)
    public var errorDescription: String? { if case .rejected(let message) = self { return message }; return nil }
}
public enum LabOrigin: String, Codable { case offlineReplay, synthetic, realUSB }
/// Explicit first-frame plans only. Continuous/cycle plans are not admitted.
public struct LabPlan: Codable, Sendable {
    public let id: UUID
    public let status: String
    public let plan: String
    public let expectedHostID: String
    public let expectedModel: String
    public let expectedFirmware: String
    public let expectedSerial: String
    public let authorizationNote: String
    public let expiresAt: Date
    public let totalSubmissionSeconds: Double
    public var maximumFrameRequests: Int { plan == "mac-m2b-bounded-first-frame-v1" ? 8 : 1 }
    public func validate(hostID: String, now: Date = Date()) throws {
        guard status == "HUMAN_APPROVED", ["mac-baseline-single-frame-v1", "mac-m2b-bounded-first-frame-v1"].contains(plan),
              !expectedHostID.isEmpty, hostID == expectedHostID,
              expectedModel == "DC-GH7", expectedFirmware == "1.8",
              expectedSerial == "000000000000000000XFR2409230005",
              !authorizationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              expiresAt > now, expiresAt.timeIntervalSince(now) <= 300,
              totalSubmissionSeconds == 30 else { throw LabError.rejected("方案未独立批准、身份不符、过期或范围超限；未访问相机。") }
    }
    public func coreAuthorization() throws -> FirstFrameObservationAuthorization {
        try FirstFrameObservationAuthorization(id: id, expectedModel: expectedModel, expectedFirmware: expectedFirmware,
            expectedSerialNumber: expectedSerial, humanAuthorizationNote: authorizationNote, expiresAt: expiresAt,
            policy: FirstFrameObservationPolicy(maximumRequests: maximumFrameRequests))
    }
}
public enum LabJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }
    public static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    public static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
/// Filesystem O_EXCL gives one use across processes; there is no reset/replay API.
public enum LabNonce {
    public static func consume(_ id: UUID, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(id.uuidString + ".used")
        let fd = target.path.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR) }
        guard fd >= 0 else { throw LabError.rejected("授权nonce已消费或不可持久化；不执行硬件。") }
        defer { close(fd) }; let bytes = Array("Consumed once at \(Date())\n".utf8)
        _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }; _ = fsync(fd)
    }
}
@MainActor struct HardwareRunAdmission {
    static let process = Self(constructionCount: { MacUSBTransport.constructionCount })
    let constructionCount: () -> Int

    func check() throws {
        // The count never decreases. An open or quarantined adapter also consumes the process slot.
        guard constructionCount() == 0 else { throw LabError.rejected("本进程已启动过硬件会话。请重启 App 后再使用新的批准文件。") }
    }
    func consume(_ id: UUID, directory: URL) throws {
        try check()
        try LabNonce.consume(id, directory: directory)
    }
}
/// Independent physical SDK lease; a logical timeout cannot release it.
@MainActor public final class PhysicalFlightLease {
    public private(set) var owner: UUID?
    public init() {}
    public func acquire(id: UUID = UUID()) throws -> UUID { guard owner == nil else { throw LabError.rejected("真实SDK请求仍在途。") }; owner = id; return id }
    @discardableResult public func complete(_ id: UUID) -> Bool { guard owner == id else { return false }; owner = nil; return true }
}
/// Defense in depth: no arbitrary opcode/outData channel, no retry/control expansion.
public struct BaselineCommandGate {
    private var identityAttempted = false, identityMatched = false, startAttempted = false
    private var startRejected = false, startMatched = false, stopAttempted = false
    private let maximumFrames: Int
    private var frames = 0, framePending = false, nextFrameAllowed = true
    public init() { maximumFrames = 1 }
    public init(plan: LabPlan) { maximumFrames = plan.maximumFrameRequests }
    public mutating func admit(command: Data, outData: Data?) throws {
        guard outData == nil, command.count >= 12, try PTPCodec.uint32(command, at: 0) == UInt32(command.count),
              try PTPCodec.uint16(command, at: 4) == 1 else { throw LabError.rejected("非法PTP容器/数据阶段。") }
        let op = try PTPCodec.uint16(command, at: 6)
        if op == 0x1001, command.count == 12, !identityAttempted { identityAttempted = true; return }
        if op == 0x9412, command.count == 16 {
            let selector = try PTPCodec.uint32(command, at: 12)
            if selector == 0x0d000010, identityMatched, !startAttempted { startAttempted = true; return }
            if selector == 0x0d000011, startAttempted, !startRejected, !stopAttempted { stopAttempted = true; return }
        }
        if op == 0x9706, command.count == 12, startMatched, frames < maximumFrames,
           !framePending, nextFrameAllowed, !stopAttempted {
            frames += 1; framePending = true; nextFrameAllowed = false; return
        }
        throw LabError.rejected("非本次基线白名单、重复提交或身份/Start门槛未满足。")
    }
    public mutating func observe(command: Data, response: Data, inData: Data, plan: LabPlan) throws {
        let r = try PTPResponse.parse(response); let op = try PTPCodec.uint16(command, at: 6)
        if op == 0x1001, r.isSuccess {
            let info = try CameraDeviceInfo.parse(inData)
            guard info.model == plan.expectedModel, info.deviceVersion == plan.expectedFirmware,
                  info.serialNumber == plan.expectedSerial else { throw LabError.rejected("真实DeviceInfo身份不匹配。") }
            identityMatched = true
        }
        if op == 0x9412, try PTPCodec.uint32(command, at: 12) == 0x0d000010 { startMatched = r.isSuccess; startRejected = !r.isSuccess }
        if op == 0x9706 {
            framePending = false
            let metadata = LiveViewFrameParser.inspect(inData).diagnostics
            nextFrameAllowed = (r.code == 0x2019 && inData.isEmpty && r.parameters.isEmpty) ||
                (r.isSuccess && metadata.status == .metadataOnly && metadata.failureReason == .noImagePayload)
        }
    }
}
