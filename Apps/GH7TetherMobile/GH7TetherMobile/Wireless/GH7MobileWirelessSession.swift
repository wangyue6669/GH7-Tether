import Combine
import Foundation
import CoreGraphics
import ImageIO
import Network
#if canImport(UIKit)
import UIKit
#endif

public enum GH7WirelessDeviceKind: String, Codable, Sendable {
    case mac, iphone, ipad
}

public enum GH7WirelessPeerState: String, Codable, Sendable {
    case discovered, connecting, connected
}

public enum GH7WirelessPermission: String, Codable, Sendable {
    case monitor, master
}

public struct GH7WirelessPeer: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var kind: GH7WirelessDeviceKind
    public var state: GH7WirelessPeerState
    public var permission: GH7WirelessPermission
    public var rttMilliseconds: Double?
    public var cameraModel: String?
    public var format: String?

    public init(id: UUID = UUID(), name: String, kind: GH7WirelessDeviceKind = .mac,
                state: GH7WirelessPeerState = .discovered, permission: GH7WirelessPermission = .monitor,
                rttMilliseconds: Double? = nil, cameraModel: String? = nil, format: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.state = state
        self.permission = permission
        self.rttMilliseconds = rttMilliseconds
        self.cameraModel = cameraModel
        self.format = format
    }
}

public enum GH7WirelessCommand: Codable, Equatable, Sendable {
    case refresh
    case write(parameter: UInt32, value: UInt32)
    case touchAF(x: UInt16, y: UInt16)
    case afOneshot
    case opticalMagnifyStart(x: UInt16, y: UInt16)
    case opticalMagnifyMove(x: UInt16, y: UInt16)
    case opticalMagnifyAssist(GH7OpticalMagnificationCommands.Assist, x: UInt16, y: UInt16)
    case opticalMagnifyRatio(GH7OpticalMagnificationCommands.RatioDirection)
    case opticalMagnifyEnd
    case workflow(GH7WorkflowAction)
    case focus(UInt16)
    case setRecordingFormat(UInt16)
    case setRecordingQuality(UInt16)
    case record(Bool)
    case capturePhoto
    case menu(Bool)
    case touch(x: UInt16, y: UInt16)
    case setRecordingFrameRateFilter(UInt32)

    var valid: Bool {
        switch self {
        case let .write(key, value):
            guard let parameter = GH7ControlParameter(rawValue: key) else { return false }
            return parameter.width == 4 || value <= UInt32(UInt16.max)
        case let .touchAF(x, y): return x <= 999 && y <= 999
        case let .touch(x, y): return x <= 1000 && y <= 1000
        case let .focus(drive): return (0...4).contains(drive)
        case let .workflow(action): return action.valid
        default: return true
        }
    }
}

struct GH7WirelessPacket: Equatable {
    enum Kind: UInt8 {
        case hello = 1, jpeg, snapshot, command, permission, ping, pong

        var maximumPayload: Int {
            switch self {
            case .jpeg: return 4 * 1_024 * 1_024
            case .snapshot: return 512 * 1_024
            case .hello, .command: return 4 * 1_024
            case .permission: return 32
            case .ping, .pong: return 8
            }
        }

        func accepts(size: Int) -> Bool {
            if self == .ping || self == .pong { return size == 8 }
            return size > 0 && size <= maximumPayload
        }
    }

    let kind: Kind
    let payload: Data

    func encoded() -> Data? {
        guard kind.accepts(size: payload.count) else { return nil }
        var length = UInt32(payload.count + 1).bigEndian
        var bytes = withUnsafeBytes(of: &length) { Data($0) }
        bytes.append(kind.rawValue)
        bytes.append(payload)
        return bytes
    }

    static func json<T: Encodable>(_ value: T, as kind: Kind) -> Self? {
        guard let payload = try? JSONEncoder().encode(value), kind.accepts(size: payload.count) else { return nil }
        return Self(kind: kind, payload: payload)
    }
}

struct GH7WirelessPacketDecoder {
    enum InvalidFrame: Error { case invalidLength, invalidKind }

    private var pending = Data()

    mutating func receive(_ bytes: Data) throws -> [GH7WirelessPacket] {
        pending.append(bytes)
        var packets = [GH7WirelessPacket]()
        var position = pending.startIndex
        while pending.endIndex - position >= 4 {
            let length = pending[position ..< position + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard length > 1, length <= GH7WirelessPacket.Kind.jpeg.maximumPayload + 1 else {
                throw InvalidFrame.invalidLength
            }
            guard pending.endIndex - position >= 5 else { break }
            guard let kind = GH7WirelessPacket.Kind(rawValue: pending[position + 4]) else {
                throw InvalidFrame.invalidKind
            }
            guard kind.accepts(size: length - 1) else { throw InvalidFrame.invalidLength }
            let end = position + 4 + length
            guard end <= pending.endIndex else { break }
            packets.append(GH7WirelessPacket(kind: kind, payload: Data(pending[position + 5 ..< end])))
            position = end
        }
        if position > pending.startIndex { pending.removeFirst(position - pending.startIndex) }
        return packets
    }
}

struct GH7WirelessSendQueue {
    private var reliable = [GH7WirelessPacket]()
    private var snapshot: GH7WirelessPacket?
    private var jpeg: GH7WirelessPacket?
    private var sending = false

    @discardableResult
    mutating func offer(_ packet: GH7WirelessPacket) -> Bool {
        guard packet.kind.accepts(size: packet.payload.count) else { return false }
        switch packet.kind {
        case .jpeg: jpeg = packet
        case .snapshot: snapshot = packet
        default:
            guard reliable.count < 32 else { return false }
            reliable.append(packet)
        }
        return true
    }

    mutating func take() -> GH7WirelessPacket? {
        guard !sending else { return nil }
        let packet: GH7WirelessPacket?
        if !reliable.isEmpty {
            packet = reliable.removeFirst()
        } else if let pending = snapshot {
            packet = pending
            snapshot = nil
        } else {
            packet = jpeg
            jpeg = nil
        }
        sending = packet != nil
        return packet
    }

    mutating func didSend() { sending = false }
    mutating func clear() { self = Self() }
}

struct GH7WirelessHello: Codable {
    enum Role: String, Codable { case transmitter, receiver }

    let version: Int
    let role: Role
    let name: String
    let kind: GH7WirelessDeviceKind
    let cameraModel: String?
    let format: String?

    init(role: Role, name: String, kind: GH7WirelessDeviceKind = .mac,
         cameraModel: String? = nil, format: String? = nil) {
        version = 1
        self.role = role
        self.name = String(name.prefix(63))
        self.kind = kind
        self.cameraModel = cameraModel.map { String($0.prefix(63)) }
        self.format = format.map { String($0.prefix(160)) }
    }

    static func decode(_ packet: GH7WirelessPacket, expecting role: Role) -> Self? {
        guard packet.kind == .hello, let hello = try? JSONDecoder().decode(Self.self, from: packet.payload),
              hello.version == 1, hello.role == role,
              !hello.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, hello.name.count <= 63,
              (hello.cameraModel?.count ?? 0) <= 63, (hello.format?.count ?? 0) <= 160 else { return nil }
        return hello
    }
}

@MainActor
final class GH7WirelessLink {
    private let connection: NWConnection
    private var decoder = GH7WirelessPacketDecoder()
    private var pending = GH7WirelessSendQueue()
    private var heartbeat: Task<Void, Never>?
    private var ready = false
    private var closed = false
    private var handshaken = false
    private var ping: (token: Data, when: TimeInterval)?
    private var pingSequence: UInt64 = 0
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private var lastTraffic = ProcessInfo.processInfo.systemUptime

    var onReady: (() -> Void)?
    var onPacket: ((GH7WirelessPacket) -> Void)?
    var onClose: ((String?) -> Void)?
    var onRTT: ((Double) -> Void)?

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    deinit {
        heartbeat?.cancel()
        connection.cancel()
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in self?.update(state) }
        }
        connection.start(queue: .global(qos: .userInitiated))
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, !self.closed else { return }
                self.tick()
            }
        }
    }

    func didHandshake() {
        handshaken = true
    }

    func send(_ packet: GH7WirelessPacket) {
        guard !closed else { return }
        guard pending.offer(packet) else {
            close(error: "无线发送队列已满或消息超出大小限制。")
            return
        }
        pump()
    }

    func close(error: String? = nil) {
        guard !closed else { return }
        closed = true
        pending.clear()
        heartbeat?.cancel()
        heartbeat = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose?(error)
    }

    private func update(_ state: NWConnection.State) {
        guard !closed else { return }
        switch state {
        case .ready:
            guard !ready else { return }
            ready = true
            onReady?()
            receiveNext()
            pump()
        case .failed(let error):
            close(error: "无线连接失败（\(error.localizedDescription)）。")
        case .cancelled:
            close()
        default:
            break
        }
    }

    private func pump() {
        guard ready, !closed, let next = pending.take(), let bytes = next.encoded() else { return }
        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, !self.closed else { return }
                if let error {
                    self.close(error: "无线发送失败（\(error.localizedDescription)）。")
                } else {
                    self.pending.didSend()
                    self.pump()
                }
            }
        })
    }

    private func receiveNext() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, finished, error in
            Task { @MainActor [weak self] in
                guard let self, !self.closed else { return }
                do {
                    if let data {
                        for packet in try self.decoder.receive(data) where !self.closed {
                            self.handle(packet)
                        }
                    }
                    if let error {
                        self.close(error: "无线接收失败（\(error.localizedDescription)）。")
                    } else if finished {
                        self.close()
                    } else {
                        self.receiveNext()
                    }
                } catch {
                    self.close(error: "无线消息格式无效。")
                }
            }
        }
    }

    private func handle(_ packet: GH7WirelessPacket) {
        lastTraffic = ProcessInfo.processInfo.systemUptime
        if handshaken && packet.kind == .ping {
            send(GH7WirelessPacket(kind: .pong, payload: packet.payload))
        } else if handshaken && packet.kind == .pong {
            guard let ping, ping.token == packet.payload else { return }
            self.ping = nil
            onRTT?((lastTraffic - ping.when) * 1_000)
        } else {
            onPacket?(packet)
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard handshaken else {
            if now - startedAt > 8 { close(error: "等待无线握手超时。") }
            return
        }
        guard now - lastTraffic < 12 else {
            close(error: "无线主机未响应。")
            return
        }
        if let ping {
            if now - ping.when < 4 { return }
        }
        pingSequence &+= 1
        var value = pingSequence.bigEndian
        let token = withUnsafeBytes(of: &value) { Data($0) }
        ping = (token, now)
        send(GH7WirelessPacket(kind: .ping, payload: token))
    }
}

@MainActor
final class GH7MobileFrameFeed: ObservableObject {
    @Published fileprivate(set) var frame: CGImage?
}

struct MobileWirelessBackgroundPolicy {
    static let grace: TimeInterval = 45
    private var enteredAt: TimeInterval?

    mutating func enter(at uptime: TimeInterval) -> Bool {
        guard enteredAt == nil else { return false }
        enteredAt = uptime
        return true
    }

    func expired(at uptime: TimeInterval) -> Bool {
        enteredAt.map { uptime - $0 >= Self.grace } ?? false
    }

    mutating func resume(at uptime: TimeInterval) -> Bool {
        let stale = expired(at: uptime)
        enteredAt = nil
        return stale
    }
}

/// Bonjour reports one result per interface. Keep one selectable service with
/// an interface-free route so Network can choose Wi-Fi or peer-to-peer.
struct GH7BonjourPeerDirectory {
    struct Advertisement {
        let endpoint: NWEndpoint
        let name: String
        let metadata: [String: String]

        init?(endpoint: NWEndpoint, metadata: [String: String]) {
            guard case let .service(name, type, domain, _) = endpoint else { return nil }
            self.endpoint = .service(name: name, type: type, domain: domain, interface: nil)
            self.name = name
            self.metadata = metadata
        }

        private var populatedFields: [String] {
            ["kind", "camera", "format", "version"].compactMap { key in
                guard let value = metadata[key], !value.isEmpty else { return nil }
                return key + "=" + value
            }
        }

        func preferred(to other: Self) -> Bool {
            let lhs = populatedFields
            let rhs = other.populatedFields
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.lexicographicallyPrecedes(rhs)
        }
    }

    let endpoints: [UUID: NWEndpoint]
    let peers: [GH7WirelessPeer]

    init(_ advertisements: [Advertisement], previousEndpoints: [UUID: NWEndpoint],
         previousPeers: [GH7WirelessPeer], selectedID: UUID?, selectedEndpoint: NWEndpoint?) {
        var services: [NWEndpoint: Advertisement] = [:]
        for advertisement in advertisements {
            if let current = services[advertisement.endpoint], !advertisement.preferred(to: current) { continue }
            services[advertisement.endpoint] = advertisement
        }

        let previousIDs = Dictionary(previousEndpoints.map { ($0.value, $0.key) },
                                     uniquingKeysWith: { previous, _ in previous })
        let existing = Dictionary(uniqueKeysWithValues: previousPeers.map { ($0.id, $0) })
        let orderedServices = services.values.sorted { lhs, rhs in
            if (lhs.endpoint == selectedEndpoint) != (rhs.endpoint == selectedEndpoint) {
                return lhs.endpoint == selectedEndpoint
            }
            return String(describing: lhs.endpoint) < String(describing: rhs.endpoint)
        }

        var routes: [UUID: NWEndpoint] = [:]
        var rows: [GH7WirelessPeer] = []
        for service in orderedServices.prefix(32) {
            let activeID = service.endpoint == selectedEndpoint ? selectedID : nil
            let id = activeID ?? previousIDs[service.endpoint] ?? UUID()
            routes[id] = service.endpoint
            if let active = existing[id], active.state != .discovered {
                rows.append(active)
            } else {
                rows.append(GH7WirelessPeer(
                    id: id, name: service.name,
                    kind: GH7WirelessDeviceKind(rawValue: service.metadata["kind"] ?? "") ?? .mac,
                    cameraModel: service.metadata["camera"], format: service.metadata["format"]))
            }
        }
        if let selectedID, routes[selectedID] == nil, let active = existing[selectedID] {
            rows.append(active)
        }
        endpoints = routes
        peers = rows.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
}

@MainActor
final class GH7MobileWirelessSession: ObservableObject {
    @Published public private(set) var peers = [GH7WirelessPeer]()
    @Published public private(set) var isBrowsing = false
    @Published public private(set) var lastError: String?
    @Published private(set) var snapshot: GH7MobileWirelessSnapshot?
    let frameFeed = GH7MobileFrameFeed()
    var frame: CGImage? { frameFeed.frame }
    private(set) var fps: Double = 0

    static let serviceType = "_gh7tether._tcp"
    private(set) static var offlineCounters = (listenerStarts: 0, browserStarts: 0, connectionStarts: 0)

    public var connectedPeer: GH7WirelessPeer? {
        peers.first { $0.id == selectedID && $0.state == .connected }
    }

    var connectingPeer: GH7WirelessPeer? {
        peers.first { $0.id == selectedID && $0.state == .connecting }
    }

    private var backgroundPolicy = MobileWirelessBackgroundPolicy()
    private var backgroundTask: Task<Void, Never>?
    private let offline: Bool
    private let advertisedName: String?
    private let advertisedKind: GH7WirelessDeviceKind
    private var browser: NWBrowser?
    private var browserID: UUID?
    private var endpoints: [UUID: NWEndpoint] = [:]
    private var link: GH7WirelessLink?
    private var selectedID: UUID?
    private var selectedEndpoint: NWEndpoint?
    private var input = GH7MobileReceiverInput()
    private var pendingJPEG: Data?
    private var decodeTask: Task<Void, Never>?
    private var generation = UUID()
    private var frameTimes: [TimeInterval] = []

    init(offline: Bool = false, name: String? = nil, kind: GH7WirelessDeviceKind = .iphone) {
        self.offline = Self.isOffline(offline)
        advertisedName = name
        advertisedKind = kind
    }

    nonisolated static func peerToPeerTCPParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }

    static func isOffline(_ requested: Bool) -> Bool {
        requested || ProcessInfo.processInfo.environment["GH7_CONTROL_OFFLINE"] == "1" ||
            ProcessInfo.processInfo.arguments.contains {
                $0 == "--offline" || $0 == "--offline-app-audit" || $0 == "--offline-ui-showcase"
            }
    }

    deinit {
        browser?.cancel()
        decodeTask?.cancel()
        backgroundTask?.cancel()
    }

    func applicationPhaseChanged(background: Bool) {
        guard !offline else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if background {
            guard backgroundPolicy.enter(at: now) else { return }
            backgroundTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(MobileWirelessBackgroundPolicy.grace))
                guard !Task.isCancelled, let self,
                      self.backgroundPolicy.expired(at: ProcessInfo.processInfo.systemUptime) else { return }
                self.stop()
            }
        } else {
            backgroundTask?.cancel()
            backgroundTask = nil
            if backgroundPolicy.resume(at: now) { stop() }
        }
    }

    public func startDiscovery() {
        guard !offline, browser == nil else { return }
        let browsing = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil),
                                 using: Self.peerToPeerTCPParameters())
        let identifier = UUID()
        browserID = identifier
        browsing.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in self?.update(state, browser: identifier) }
        }
        browsing.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in self?.replace(results, browser: identifier) }
        }
        browser = browsing
        isBrowsing = true
        lastError = nil
        Self.offlineCounters.browserStarts += 1
        browsing.start(queue: .global(qos: .userInitiated))
    }

    public func stopDiscovery() {
        browserID = nil
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        isBrowsing = false
        endpoints.removeAll()
        peers.removeAll { $0.id != selectedID }
    }

    public func stop() {
        stopDiscovery()
        disconnect()
    }

    public func connect(_ id: UUID) {
        guard !offline, let endpoint = endpoints[id], selectedID != id,
              let peer = peers.first(where: { $0.id == id }), peer.state == .discovered else { return }
        disconnect()
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        peers[index].state = .connecting
        selectedID = id
        selectedEndpoint = endpoint
        lastError = nil
        let session = GH7WirelessLink(NWConnection(to: endpoint, using: Self.peerToPeerTCPParameters()))
        link = session
        #if canImport(UIKit)
        let defaultName = UIDevice.current.name
        #else
        let defaultName = ProcessInfo.processInfo.hostName
        #endif
        let hostName = (advertisedName ?? defaultName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hello = GH7WirelessHello(role: .receiver, name: hostName.isEmpty ? "GH7 Tether" : hostName,
                                     kind: advertisedKind)
        session.onReady = { [weak session] in
            if let packet = GH7WirelessPacket.json(hello, as: .hello) { session?.send(packet) }
        }
        session.onPacket = { [weak self, weak session] packet in
            guard let self, let session, self.link === session else { return }
            self.receive(packet, from: session, id: id)
        }
        session.onRTT = { [weak self, weak session] rtt in
            guard let self, let session, self.link === session,
                  let index = self.peers.firstIndex(where: { $0.id == id }) else { return }
            self.peers[index].rttMilliseconds = rtt
        }
        session.onClose = { [weak self, weak session] error in
            guard let self, let session, self.link === session else { return }
            self.clearSession()
            if let error { self.lastError = error }
        }
        Self.offlineCounters.connectionStarts += 1
        session.start()
    }

    public func disconnect() {
        let session = link
        clearSession()
        session?.close()
    }

    @discardableResult
    public func send(_ command: GH7WirelessCommand) -> Bool {
        guard !offline, let link, let packet = input.command(command) else { return false }
        link.send(packet)
        return true
    }

    private func clearSession() {
        let previousID = selectedID
        link = nil
        selectedID = nil
        selectedEndpoint = nil
        input = GH7MobileReceiverInput()
        snapshot = nil
        generation = UUID()
        frameTimes.removeAll()
        fps = 0
        pendingJPEG = nil
        decodeTask?.cancel()
        decodeTask = nil
        if frameFeed.frame != nil { frameFeed.frame = nil }
        if let previousID, let index = peers.firstIndex(where: { $0.id == previousID }) {
            if endpoints[previousID] != nil {
                peers[index].state = .discovered
                peers[index].permission = .monitor
                peers[index].rttMilliseconds = nil
            } else {
                peers.remove(at: index)
            }
        }
    }

    private func update(_ state: NWBrowser.State, browser: UUID) {
        guard browserID == browser else { return }
        switch state {
        case .ready: lastError = nil
        case .failed(let error):
            stopDiscovery()
            lastError = "无法发现无线主机（\(error.localizedDescription)）。"
        case .waiting(let error):
            lastError = "等待局域网权限或网络连接（\(error.localizedDescription)）。"
        case .cancelled:
            stopDiscovery()
        default: break
        }
    }

    private func replace(_ results: Set<NWBrowser.Result>, browser: UUID) {
        guard browserID == browser else { return }
        let advertisements = results.compactMap { result -> GH7BonjourPeerDirectory.Advertisement? in
            let metadata: [String: String]
            if case .bonjour(let record) = result.metadata { metadata = record.dictionary }
            else { metadata = [:] }
            return .init(endpoint: result.endpoint, metadata: metadata)
        }
        let updated = GH7BonjourPeerDirectory(advertisements, previousEndpoints: endpoints,
            previousPeers: peers, selectedID: selectedID, selectedEndpoint: selectedEndpoint)
        endpoints = updated.endpoints
        if peers != updated.peers { peers = updated.peers }
    }

    private func receive(_ packet: GH7WirelessPacket, from session: GH7WirelessLink, id: UUID) {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { session.close(); return }
        do {
            switch try input.receive(packet) {
            case .identified(let hello):
                peers[index].name = hello.name
                peers[index].kind = hello.kind
                peers[index].cameraModel = hello.cameraModel
                peers[index].format = hello.format
            case .permission(let permission):
                peers[index].permission = permission
                peers[index].state = .connected
                session.didHandshake()
            case .snapshot(let snapshot):
                if self.snapshot != snapshot { self.snapshot = snapshot }
            case .jpeg(let jpeg):
                enqueueJPEG(jpeg)
            case .ignored:
                break
            }
        } catch {
            session.close(error: "无线主机消息无效。")
        }
    }

    func receiveOffline(peers: [GH7WirelessPeer]) {
        guard offline, selectedID == nil else { return }
        self.peers = peers
    }

    func receiveOffline(peer: GH7WirelessPeer, snapshot: GH7MobileWirelessSnapshot, frame: CGImage?) {
        guard offline else { return }
        var connected = peer
        connected.state = .connected
        selectedID = connected.id
        peers = [connected]
        self.snapshot = snapshot
        frameFeed.frame = frame
        fps = snapshot.fps
    }

    private func enqueueJPEG(_ bytes: Data) {
        pendingJPEG = bytes
        guard decodeTask == nil else { return }
        let generation = self.generation
        decodeTask = Task { [weak self] in
            while let self, self.generation == generation, let next = self.pendingJPEG {
                self.pendingJPEG = nil
                let decoded = await Task.detached(priority: .userInitiated) { Self.decodeJPEG(next) }.value
                guard !Task.isCancelled, self.generation == generation else { return }
                if let decoded {
                    let now = ProcessInfo.processInfo.systemUptime
                    self.frameTimes.append(now)
                    self.frameTimes.removeAll { now - $0 > 2 }
                    if let first = self.frameTimes.first, now > first {
                        self.fps = Double(self.frameTimes.count - 1) / (now - first)
                    }
                    self.frameFeed.frame = decoded
                }
            }
            if self?.generation == generation { self?.decodeTask = nil }
        }
    }

    private nonisolated static func decodeJPEG(_ bytes: Data) -> CGImage? {
        guard bytes.count <= GH7WirelessPacket.Kind.jpeg.maximumPayload,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 8_388_608 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

struct GH7MobileReceiverInput {
    enum Event {
        case identified(GH7WirelessHello)
        case permission(GH7WirelessPermission)
        case snapshot(GH7MobileWirelessSnapshot)
        case jpeg(Data)
        case ignored
    }

    enum Invalid: Error { case handshake, permission }

    private var identified = false
    private(set) var permission: GH7WirelessPermission?

    mutating func receive(_ packet: GH7WirelessPacket) throws -> Event {
        guard identified else {
            guard let hello = GH7WirelessHello.decode(packet, expecting: .transmitter) else { throw Invalid.handshake }
            identified = true
            return .identified(hello)
        }
        if packet.kind == .permission {
            guard let grant = try? JSONDecoder().decode(GH7WirelessPermission.self, from: packet.payload) else {
                throw Invalid.permission
            }
            permission = grant
            return .permission(grant)
        }
        guard permission != nil else { return .ignored }
        switch packet.kind {
        case .snapshot:
            return GH7MobileWirelessSnapshot.decode(packet.payload).map(Event.snapshot) ?? .ignored
        case .jpeg:
            return packet.payload.starts(with: [0xFF, 0xD8]) ? .jpeg(packet.payload) : .ignored
        default: return .ignored
        }
    }

    func command(_ command: GH7WirelessCommand) -> GH7WirelessPacket? {
        guard permission == .master, command.valid else { return nil }
        return GH7WirelessPacket.json(command, as: .command)
    }
}
