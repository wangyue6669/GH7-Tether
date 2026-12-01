import Foundation
import Network
import XCTest
@testable import GH7MacControlKit

final class GH7WirelessHubTests: XCTestCase {
    func testFrameCodecSupportsPartialHeaderAndMultipleMessages() throws {
        let command = try XCTUnwrap(GH7WirelessPacket.json(
            GH7WirelessCommand.write(parameter: GH7ControlParameter.iso.rawValue, value: 800), as: .command
        ))
        let jpeg = GH7WirelessPacket(kind: .jpeg, payload: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let wire = try XCTUnwrap(command.encoded())
        let next = try XCTUnwrap(jpeg.encoded())
        XCTAssertEqual(Array(next.prefix(5)), [0, 0, 0, 5, GH7WirelessPacket.Kind.jpeg.rawValue])
        var decoder = GH7WirelessPacketDecoder()
        XCTAssertTrue(try decoder.receive(Data(wire.prefix(2))).isEmpty)
        XCTAssertTrue(try decoder.receive(Data(wire.dropFirst(2).prefix(4))).isEmpty)
        XCTAssertEqual(try decoder.receive(Data(wire.dropFirst(6)) + next.prefix(3)), [command])
        XCTAssertEqual(try decoder.receive(Data(next.dropFirst(3))), [jpeg])
    }

    func testFrameDecoderRejectsBadHeadersWithoutWaitingForDeclaredPayload() {
        let invalidHeaders: [Data] = [
            Data([0, 0, 0, 0]),
            Data([0xFF, 0xFF, 0xFF, 0xFF]),
            Data([0, 0, 0, 2, 0xFF]),
            Data([0, 0, 16, 2, GH7WirelessPacket.Kind.command.rawValue]),
            Data([0, 0, 0, 8, GH7WirelessPacket.Kind.ping.rawValue])
        ]
        for header in invalidHeaders {
            var decoder = GH7WirelessPacketDecoder()
            XCTAssertThrowsError(try decoder.receive(header))
        }
    }

    func testInMemoryLoopbackUsesOnlyHostGrantedActiveConnectionRole() throws {
        let peer = UUID()
        let other = UUID()
        var access = GH7WirelessAccess()
        access.admit(peer)
        access.admit(other)
        let command = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessCommand.record(true), as: .command))
        let forgedRole = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessPermission.master, as: .permission))
        var decoder = GH7WirelessPacketDecoder()
        let packets = try decoder.receive(XCTUnwrap(forgedRole.encoded()) + XCTUnwrap(command.encoded()))
        XCTAssertEqual(packets.count, 2)
        XCTAssertNil(access.authorizedAction(packets[0], from: peer))
        XCTAssertNil(access.authorizedAction(packets[1], from: peer))

        XCTAssertTrue(access.setPermission(.master, for: peer))
        guard case .record(true)? = access.authorizedAction(packets[1], from: peer) else {
            return XCTFail("Expected a host-granted connection to receive recording control")
        }
        XCTAssertNil(access.authorizedAction(packets[1], from: other))
        XCTAssertTrue(access.setPermission(.monitor, for: peer))
        XCTAssertNil(access.authorizedAction(packets[1], from: peer))

        access.remove(peer)
        XCTAssertFalse(access.setPermission(.master, for: peer))
        XCTAssertNil(access.authorizedAction(packets[1], from: peer))
        let reconnected = UUID()
        access.admit(reconnected)
        XCTAssertNil(access.authorizedAction(packets[1], from: reconnected))
    }

    func testMasterCommandsStillValidatePacketAndCameraAction() throws {
        let id = UUID()
        var access = GH7WirelessAccess()
        access.admit(id)
        let refresh = try XCTUnwrap(GH7WirelessCommand(.refresh))
        let packet = try XCTUnwrap(GH7WirelessPacket.json(refresh, as: .command))
        XCTAssertNil(access.authorizedAction(packet, from: id))
        XCTAssertTrue(access.setPermission(.master, for: id))
        guard case .refresh? = access.authorizedAction(packet, from: id) else {
            return XCTFail("Device refresh requires a host-granted connection")
        }

        let invalid: [GH7WirelessCommand] = [
            .touch(x: 0, y: 1001),
            .touchAF(x: 1000, y: 0),
            .focus(UInt16.max),
            .write(parameter: 0x100B, value: 0),
            .write(parameter: GH7ControlParameter.aperture.rawValue, value: UInt32.max)
        ]
        for command in invalid {
            let packet = try XCTUnwrap(GH7WirelessPacket.json(command, as: .command))
            XCTAssertNil(access.authorizedAction(packet, from: id))
        }
        XCTAssertNil(access.authorizedAction(
            GH7WirelessPacket(kind: .command, payload: Data("unknown".utf8)), from: id
        ))
        let valid = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessCommand.touchAF(x: 0, y: 999), as: .command))
        guard case .touchAF(let point)? = access.authorizedAction(valid, from: id) else {
            return XCTFail("Expected a valid normalised touch point")
        }
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 999)
    }

    func testMenuTouchAndRateCommandsRequireMasterAndDecodeDeclaredWireFields() throws {
        let peer = UUID()
        var access = GH7WirelessAccess()
        access.admit(peer)
        let values: [(String, GH7WirelessCommand)] = [
            (#"{"workflow":{"_0":{"setLCDVisible":{"_0":false}}}}"#, .workflow(.setLCDVisible(false))),
            (#"{"menu":{"_0":true}}"#, .menu(true)),
            (#"{"opticalMagnifyStart":{"x":500,"y":500}}"#, .opticalMagnifyStart(x: 500, y: 500)),
            (#"{"opticalMagnifyMove":{"x":1000,"y":12}}"#, .opticalMagnifyMove(x: 1000, y: 12)),
            (#"{"opticalMagnifyEnd":{}}"#, .opticalMagnifyEnd),
            (#"{"touch":{"x":330,"y":999}}"#, .touch(x: 330, y: 999)),
            (#"{"setRecordingFrameRateFilter":{"_0":4294967295}}"#, .setRecordingFrameRateFilter(UInt32.max))
        ]
        for (payload, expected) in values {
            let packet = GH7WirelessPacket(kind: .command, payload: Data(payload.utf8))
            XCTAssertNil(access.authorizedAction(packet, from: peer))
            XCTAssertTrue(access.setPermission(.master, for: peer))
            let action = try XCTUnwrap(access.authorizedAction(packet, from: peer))
            XCTAssertEqual(GH7WirelessCommand(action), expected)
            XCTAssertTrue(access.setPermission(.monitor, for: peer))
            XCTAssertNil(access.authorizedAction(packet, from: peer))
        }
    }

    func testBackpressureKeepsLatestFrameAndSnapshotAndPrioritizesReliableMessages() {
        func jpeg(_ byte: UInt8) -> GH7WirelessPacket {
            GH7WirelessPacket(kind: .jpeg, payload: Data([0xFF, 0xD8, byte]))
        }
        let stale = GH7WirelessPacket(kind: .snapshot, payload: Data([1]))
        let fresh = GH7WirelessPacket(kind: .snapshot, payload: Data([2]))
        let permission = GH7WirelessPacket(kind: .permission, payload: Data("\"master\"".utf8))
        var queue = GH7WirelessSendQueue()
        XCTAssertTrue(queue.offer(jpeg(1)))
        XCTAssertEqual(queue.take(), jpeg(1))
        XCTAssertTrue(queue.offer(jpeg(2)))
        XCTAssertTrue(queue.offer(jpeg(3)))
        XCTAssertTrue(queue.offer(stale))
        XCTAssertTrue(queue.offer(fresh))
        XCTAssertTrue(queue.offer(permission))
        XCTAssertNil(queue.take())
        queue.didSend()
        XCTAssertEqual(queue.take(), permission)
        queue.didSend()
        XCTAssertEqual(queue.take(), fresh)
        queue.didSend()
        XCTAssertEqual(queue.take(), jpeg(3))
        queue.didSend()
        XCTAssertNil(queue.take())
        XCTAssertTrue(queue.offer(jpeg(4)))
        queue.clear()
        XCTAssertNil(queue.take())
    }

    func testReliableQueueHasABoundedLimit() {
        let ping = GH7WirelessPacket(kind: .ping, payload: Data(repeating: 0, count: 8))
        var queue = GH7WirelessSendQueue()
        for _ in 0 ..< 32 {
            XCTAssertTrue(queue.offer(ping))
        }
        XCTAssertFalse(queue.offer(ping))
        queue.clear()
        XCTAssertTrue(queue.offer(ping))
        XCTAssertEqual(queue.take(), ping)
    }

    @MainActor
    func testStartupAndOfflineActionsNeverCreateNetworkResources() {
        let wireless = GH7WirelessHub.offlineCounters
        XCTAssertEqual(wireless.listenerStarts, 0)
        XCTAssertEqual(wireless.browserStarts, 0)
        XCTAssertEqual(wireless.connectionStarts, 0)
        let ordinaryTransmitter = GH7WirelessTransmitter()
        let ordinaryReceiver = GH7WirelessReceiver()
        XCTAssertFalse(ordinaryTransmitter.isTransmitting)
        XCTAssertFalse(ordinaryReceiver.isBrowsing)
        XCTAssertFalse(ordinaryReceiver.send(.record(true)))

        let offlineTransmitter = GH7WirelessTransmitter(offline: true)
        let offlineReceiver = GH7WirelessReceiver(offline: true)
        offlineTransmitter.start(name: "Offline host")
        offlineTransmitter.updateFormat("Open Gate")
        offlineReceiver.startDiscovery()
        offlineReceiver.connect(UUID())
        XCTAssertFalse(offlineReceiver.send(.record(true)))
        offlineTransmitter.stop()
        offlineReceiver.stop()
        XCTAssertFalse(offlineTransmitter.isTransmitting)
        XCTAssertFalse(offlineReceiver.isBrowsing)
        XCTAssertTrue(offlineTransmitter.peers.isEmpty)
        XCTAssertTrue(offlineReceiver.peers.isEmpty)
        XCTAssertNil(offlineReceiver.snapshot)
        XCTAssertNil(offlineReceiver.jpegFrame)
        let after = GH7WirelessHub.offlineCounters
        XCTAssertEqual(after.listenerStarts, wireless.listenerStarts)
        XCTAssertEqual(after.browserStarts, wireless.browserStarts)
        XCTAssertEqual(after.connectionStarts, wireless.connectionStarts)
    }
}


extension GH7WirelessHubTests {
    func testWirelessParametersEnablePeerToPeerAndDisableNagle() throws {
        let parameters = GH7WirelessHub.peerToPeerTCPParameters()
        XCTAssertTrue(parameters.includePeerToPeer)
        let tcp = try XCTUnwrap(parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
        XCTAssertTrue(tcp.noDelay)
    }

    func testDuplicateWiFiAndPeerToPeerAdvertisementsShareOneServiceRoute() throws {
        // Network's interface handles are system-owned. Inject the two ads at
        // the directory boundary with their common service name/type/domain.
        let endpoint = NWEndpoint.service(name: "Studio · GH7", type: "_gh7tether._tcp", domain: "local.", interface: nil)
        let wifi = try XCTUnwrap(GH7BonjourPeerDirectory.Advertisement(endpoint: endpoint, metadata: ["kind": "ipad"]))
        let awdl = try XCTUnwrap(GH7BonjourPeerDirectory.Advertisement(endpoint: endpoint,
            metadata: ["kind": "ipad", "camera": "DC-GH7", "format": "4K"]))
        let differentDomain = NWEndpoint.service(name: "Studio · GH7", type: "_gh7tether._tcp",
                                                  domain: "example.", interface: nil)
        let other = try XCTUnwrap(GH7BonjourPeerDirectory.Advertisement(endpoint: differentDomain, metadata: [:]))

        let first = GH7BonjourPeerDirectory([wifi, awdl, other], previousEndpoints: [:], previousPeers: [],
                                            selectedID: nil, selectedEndpoint: nil)
        XCTAssertEqual(first.peers.count, 2)
        let peer = try XCTUnwrap(first.peers.first { $0.cameraModel == "DC-GH7" })
        XCTAssertEqual(peer.kind, .ipad)
        XCTAssertEqual(peer.format, "4K")
        XCTAssertEqual(first.endpoints[peer.id], endpoint)

        let next = GH7BonjourPeerDirectory([other, awdl], previousEndpoints: first.endpoints, previousPeers: first.peers,
                                           selectedID: nil, selectedEndpoint: nil)
        XCTAssertEqual(next.peers, first.peers)
        XCTAssertEqual(next.endpoints, first.endpoints)
    }

    func testSelectedBonjourPeerKeepsItsIdentityThroughDiscoveryRestart() throws {
        let endpoint = NWEndpoint.service(name: "Studio · GH7", type: "_gh7tether._tcp", domain: "local.", interface: nil)
        let advertised = try XCTUnwrap(GH7BonjourPeerDirectory.Advertisement(endpoint: endpoint,
            metadata: ["kind": "iphone", "camera": "DC-GH7"]))
        let id = UUID()
        for state: GH7WirelessPeerState in [.connecting, .connected] {
            let active = GH7WirelessPeer(id: id, name: "Studio", kind: .iphone, state: state,
                                         permission: .master, rttMilliseconds: 15)
            let missing = GH7BonjourPeerDirectory([], previousEndpoints: [id: endpoint], previousPeers: [active],
                                                  selectedID: id, selectedEndpoint: endpoint)
            XCTAssertEqual(missing.peers, [active])
            XCTAssertTrue(missing.endpoints.isEmpty)

            let recovered = GH7BonjourPeerDirectory([advertised, advertised], previousEndpoints: missing.endpoints,
                previousPeers: missing.peers, selectedID: id, selectedEndpoint: endpoint)
            XCTAssertEqual(recovered.peers, [active])
            XCTAssertEqual(recovered.endpoints, [id: endpoint])
        }
    }
}
