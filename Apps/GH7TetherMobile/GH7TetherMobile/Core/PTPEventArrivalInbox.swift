import Foundation

public struct PTPEventArrival: Sendable {
    public let sequence: UInt64
    public let sessionEpoch: UInt64
    public let sourceDeviceIdentifier: String
    public let receivedAt: Date
    public let receivedUptime: Double
    public let packet: Data
}
/// SDK closures can run outside MainActor. Lock covers every mutable field;
/// admitted arrivals survive a close-task race until the archive drains them.
public final class PTPEventArrivalInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var sequence: UInt64 = 0
    private var pending: [PTPEventArrival] = []
    private var overflow = 0
    private let maximumPending: Int
    public init(maximumPending: Int = 128) {
        precondition(maximumPending > 0)
        self.maximumPending = maximumPending
    }
    public func receive(packet: Data, sessionEpoch: UInt64, sourceDeviceIdentifier: String,
                        receivedAt: Date, receivedUptime: Double) {
        lock.lock(); defer { lock.unlock() }
        guard pending.count < maximumPending else { overflow += 1; return }
        sequence &+= 1
        pending.append(PTPEventArrival(sequence: sequence, sessionEpoch: sessionEpoch,
            sourceDeviceIdentifier: sourceDeviceIdentifier, receivedAt: receivedAt,
            receivedUptime: receivedUptime, packet: packet))
    }
    public func drain() -> (arrivals: [PTPEventArrival], overflow: Int) {
        lock.lock(); defer { lock.unlock() }
        let result = (pending, overflow); pending.removeAll(keepingCapacity: true); overflow = 0
        return result
    }
}
