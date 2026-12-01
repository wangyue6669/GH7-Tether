import Combine
import Foundation
import Network

struct GH7MobileTransmitterPeerInput {
    enum Event {
        case identified(GH7WirelessHello)
        case command(GH7WirelessCommand)
        case ignored
    }

    enum Invalid: Error { case handshake }

    private(set) var permission: GH7WirelessPermission?

    mutating func receive(_ packet: GH7WirelessPacket) throws -> Event {
        guard let permission else {
            guard let hello = GH7WirelessHello.decode(packet, expecting: .receiver) else {
                throw Invalid.handshake
            }
            self.permission = .monitor
            return .identified(hello)
        }

        guard permission == .master, packet.kind == .command,
              packet.kind.accepts(size: packet.payload.count),
              let command = try? JSONDecoder().decode(GH7WirelessCommand.self, from: packet.payload),
              command.valid else { return .ignored }
        return .command(command)
    }

    mutating func setPermission(_ permission: GH7WirelessPermission) -> GH7WirelessPacket? {
        guard self.permission != nil, self.permission != permission,
              let grant = GH7WirelessPacket.json(permission, as: .permission) else { return nil }
        self.permission = permission
        return grant
    }
}

@MainActor
final class GH7MobileWirelessTransmitter: ObservableObject {
    @Published private(set) var peers = [GH7WirelessPeer]()
    @Published private(set) var isTransmitting = false
    @Published private(set) var lastError: String?

    private(set) static var offlineCounters = (listenerStarts: 0, connectionStarts: 0)
    var onCommand: ((GH7WirelessCommand) -> Void)?

    private let offline: Bool
    private let encoder = JSONEncoder()
    private var listener: NWListener?
    private var serviceID: UUID?
    private var identity: GH7WirelessHello?
    private var links: [UUID: GH7WirelessLink] = [:]
    private var inputs: [UUID: GH7MobileTransmitterPeerInput] = [:]
    private var latestSnapshot: (value: GH7MobileWirelessSnapshot, packet: GH7WirelessPacket)?
    private var latestJPEG: GH7WirelessPacket?

    init(offline: Bool = false) {
        self.offline = GH7MobileWirelessSession.isOffline(offline)
    }

    deinit { listener?.cancel() }

    func start(name: String, kind: GH7WirelessDeviceKind, usbStreaming: Bool,
               cameraModel: String = "DC-GH7", format: String? = nil) {
        guard !offline, usbStreaming, listener == nil, kind == .iphone || kind == .ipad else { return }
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = GH7WirelessHello(role: .transmitter, name: displayName.isEmpty ? "GH7 Tether" : displayName,
                                        kind: kind, cameraModel: cameraModel, format: format)
        do {
            let service = try NWListener(using: GH7MobileWirelessSession.peerToPeerTCPParameters())
            service.service = Self.advertisement(for: identity)
            let token = UUID()
            self.identity = identity
            serviceID = token
            service.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in self?.update(state, service: token) }
            }
            service.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    guard let self, self.serviceID == token else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener = service
            lastError = nil
            isTransmitting = true
            Self.offlineCounters.listenerStarts += 1
            service.start(queue: .global(qos: .userInitiated))
        } catch {
            lastError = "无法启动无线发射（\(error.localizedDescription)）。"
        }
    }

    func stop() {
        serviceID = nil
        identity = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let retired = Array(links.values)
        links.removeAll()
        inputs.removeAll()
        latestSnapshot = nil
        latestJPEG = nil
        lastError = nil
        isTransmitting = false
        peers.removeAll()
        for link in retired { link.close() }
    }

    func disconnect(_ id: UUID) {
        links[id]?.close()
    }

    func setPermission(_ permission: GH7WirelessPermission, for id: UUID) {
        guard let link = links[id], let index = peers.firstIndex(where: { $0.id == id }),
              let grant = inputs[id]?.setPermission(permission) else { return }
        peers[index].permission = permission
        link.send(grant)
    }

    func publishJPEG(_ data: Data) {
        guard isTransmitting, GH7WirelessPacket.Kind.jpeg.accepts(size: data.count),
              data.starts(with: [0xFF, 0xD8]) else { return }
        let packet = GH7WirelessPacket(kind: .jpeg, payload: data)
        latestJPEG = packet
        broadcast(packet)
    }

    func publishSnapshot(_ snapshot: GH7MobileWirelessSnapshot) {
        guard isTransmitting, latestSnapshot?.value != snapshot,
              let encoded = try? encoder.encode(snapshot),
              GH7WirelessPacket.Kind.snapshot.accepts(size: encoded.count) else { return }
        let packet = GH7WirelessPacket(kind: .snapshot, payload: encoded)
        latestSnapshot = (snapshot, packet)
        broadcast(packet)
        if let listener, let identity, identity.format != snapshot.recordingFormat?.summary {
            let updated = GH7WirelessHello(role: .transmitter, name: identity.name, kind: identity.kind,
                                           cameraModel: identity.cameraModel, format: snapshot.recordingFormat?.summary)
            if updated.format != identity.format {
                self.identity = updated
                listener.service = Self.advertisement(for: updated)
            }
        }
    }

    private func broadcast(_ packet: GH7WirelessPacket) {
        // Each connection retains only its newest queued JPEG and snapshot.
        for peer in peers { links[peer.id]?.send(packet) }
    }

    private func update(_ state: NWListener.State, service token: UUID) {
        guard serviceID == token else { return }
        switch state {
        case .ready: lastError = nil
        case .waiting(let error): lastError = "等待局域网权限或网络连接（\(error.localizedDescription)）。"
        case .failed(let error):
            stop()
            lastError = "无线发射已停止（\(error.localizedDescription)）。"
        case .cancelled: stop()
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !offline, let identity, links.count < 8 else { connection.cancel(); return }
        let id = UUID()
        let link = GH7WirelessLink(connection)
        links[id] = link
        inputs[id] = GH7MobileTransmitterPeerInput()
        link.onReady = { [weak link] in
            if let packet = GH7WirelessPacket.json(identity, as: .hello) { link?.send(packet) }
        }
        link.onPacket = { [weak self] packet in self?.receive(packet, from: id) }
        link.onRTT = { [weak self] rtt in
            guard let self, let index = self.peers.firstIndex(where: { $0.id == id }) else { return }
            self.peers[index].rttMilliseconds = rtt
        }
        link.onClose = { [weak self] _ in
            guard let self, self.links.removeValue(forKey: id) != nil else { return }
            self.inputs.removeValue(forKey: id)
            self.peers.removeAll { $0.id == id }
        }
        Self.offlineCounters.connectionStarts += 1
        link.start()
    }

    private func receive(_ packet: GH7WirelessPacket, from id: UUID) {
        guard let link = links[id], var input = inputs[id] else { return }
        let event: GH7MobileTransmitterPeerInput.Event
        do { event = try input.receive(packet) }
        catch { link.close(error: "无线接收端握手无效。"); return }
        inputs[id] = input
        switch event {
        case .identified(let hello):
            link.didHandshake()
            peers.append(GH7WirelessPeer(id: id, name: hello.name, kind: hello.kind, state: .connected))
            if let grant = GH7WirelessPacket.json(GH7WirelessPermission.monitor, as: .permission) {
                link.send(grant)
            }
            if let latestSnapshot { link.send(latestSnapshot.packet) }
            if let latestJPEG { link.send(latestJPEG) }
        case .command(let command): onCommand?(command)
        case .ignored: break
        }
    }

    private static func advertisement(for identity: GH7WirelessHello) -> NWListener.Service {
        func prefix(_ value: String, bytes: Int) -> String {
            var result = ""
            var budget = bytes
            for character in value {
                let size = String(character).utf8.count
                guard size <= budget else { break }
                result.append(character)
                budget -= size
            }
            return result
        }
        let txt = NWTXTRecord([
            "kind": identity.kind.rawValue, "version": "1",
            "camera": prefix(identity.cameraModel ?? "", bytes: 200),
            "format": prefix(identity.format ?? "", bytes: 200)
        ])
        return NWListener.Service(name: prefix(identity.name + " · GH7", bytes: 63),
                                  type: GH7MobileWirelessSession.serviceType, txtRecord: txt)
    }
}
