import Foundation
import XCTest
@testable import GH7MobileWireless

final class GH7MobileWirelessTransmitterTests: XCTestCase {
    func testReceiverAndTransmitterExchangeFirstFrameAndRespectHostGrants() throws {
        var host = GH7MobileTransmitterPeerInput()
        var receiver = GH7MobileReceiverInput()
        var incoming = GH7WirelessPacketDecoder()
        var outgoing = GH7WirelessPacketDecoder()

        let hostHello = GH7WirelessHello(role: .transmitter, name: "iPhone Pro", kind: .iphone,
                                         cameraModel: "DC-GH7", format: "4K · 29.97p")
        let receiverHello = GH7WirelessHello(role: .receiver, name: "iPad Pro", kind: .ipad)
        let hostGreeting = try XCTUnwrap(GH7WirelessPacket.json(hostHello, as: .hello))
        let receiverGreeting = try XCTUnwrap(GH7WirelessPacket.json(receiverHello, as: .hello))
        guard case .identified(let identifiedClient) = try host.receive(transport(receiverGreeting, decoder: &incoming)),
              case .identified(let identifiedHost) = try receiver.receive(transport(hostGreeting, decoder: &outgoing))
        else { return XCTFail("Both sides should recognize their peer") }
        XCTAssertEqual(identifiedClient.kind, .ipad)
        XCTAssertEqual(identifiedHost.kind, .iphone)
        XCTAssertEqual(identifiedHost.cameraModel, "DC-GH7")
        XCTAssertEqual(host.permission, .monitor)

        let monitor = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessPermission.monitor, as: .permission))
        _ = try receiver.receive(transport(monitor, decoder: &outgoing))
        let permissionSpoof = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessPermission.master, as: .permission))
        let directWrite = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessCommand.record(true), as: .command))
        XCTAssertNil(receiver.command(.record(true)))
        guard case .ignored = try host.receive(transport(permissionSpoof, decoder: &incoming)),
              case .ignored = try host.receive(transport(directWrite, decoder: &incoming))
        else { return XCTFail("Only host-granted master connections can write") }

        let ips = try XCTUnwrap(host.setPermission(.master))
        _ = try receiver.receive(transport(ips, decoder: &outgoing))
        let cameraCommand = GH7WirelessCommand.setRecordingFrameRateFilter(UInt32.max)
        let command = try XCTUnwrap(receiver.command(cameraCommand))
        guard case .command(let delivered) = try host.receive(transport(command, decoder: &incoming))
        else { return XCTFail("Master command was not delivered") }
        XCTAssertEqual(delivered, cameraCommand)
        let invalid = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessCommand.touch(x: 1001, y: 1), as: .command))
        guard case .ignored = try host.receive(transport(invalid, decoder: &incoming))
        else { return XCTFail("Out-of-range commands must never enter the USB queue") }

        let opticalCommands: [GH7WirelessCommand] = [
            .opticalMagnifyStart(x: 500, y: 500), .opticalMagnifyMove(x: 1000, y: 320), .opticalMagnifyEnd
        ]
        for optical in opticalCommands {
            let request = try XCTUnwrap(receiver.command(optical))
            guard case .command(let accepted) = try host.receive(transport(request, decoder: &incoming)) else {
                return XCTFail("Master must be allowed to control native magnification")
            }
            XCTAssertEqual(accepted, optical)
        }

        let revocation = try XCTUnwrap(host.setPermission(.monitor))
        _ = try receiver.receive(transport(revocation, decoder: &outgoing))
        XCTAssertNil(receiver.command(cameraCommand))
        for optical in opticalCommands {
            XCTAssertNil(receiver.command(optical))
            let forged = try XCTUnwrap(GH7WirelessPacket.json(optical, as: .command))
            guard case .ignored = try host.receive(transport(forged, decoder: &incoming)) else {
                return XCTFail("Monitor peers cannot control native magnification")
            }
        }
        guard case .ignored = try host.receive(transport(command, decoder: &incoming))
        else { return XCTFail("Queued peer bytes must be rejected after host revocation") }

        let jpeg = Data([0xff, 0xd8, 0x23, 0x27, 0xff, 0xd9])
        var snapshot = GH7MobileWirelessSnapshot()
        snapshot.model = "DC-GH7"
        snapshot.fps = 30
        let published = try XCTUnwrap(GH7WirelessPacket.json(snapshot, as: .snapshot))
        let frame = GH7WirelessPacket(kind: .jpeg, payload: jpeg)
        guard case .snapshot(let decoded) = try receiver.receive(transport(published, decoder: &outgoing)),
              case .jpeg(let original) = try receiver.receive(transport(frame, decoder: &outgoing))
        else { return XCTFail("Read-only clients should continue receiving telemetry and JPEGs") }
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(original, jpeg)
    }

    func testTransportDropsStaleFramesAndSnapshotsButKeepsRoleGrant() throws {
        var queue = GH7WirelessSendQueue()
        let monitor = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessPermission.monitor, as: .permission))
        let master = try XCTUnwrap(GH7WirelessPacket.json(GH7WirelessPermission.master, as: .permission))
        XCTAssertTrue(queue.offer(monitor))
        XCTAssertEqual(queue.take(), monitor)
        var current = GH7MobileWirelessSnapshot()
        for sequence in 1...5 {
            current.jpegBytes = sequence
            XCTAssertTrue(queue.offer(try XCTUnwrap(GH7WirelessPacket.json(current, as: .snapshot))))
            XCTAssertTrue(queue.offer(GH7WirelessPacket(kind: .jpeg, payload: Data([0xff, 0xd8, UInt8(sequence)]))))
        }
        XCTAssertTrue(queue.offer(master))
        queue.didSend()
        XCTAssertEqual(queue.take(), master)
        queue.didSend()
        let lastSnapshot = try XCTUnwrap(queue.take())
        XCTAssertEqual(GH7MobileWirelessSnapshot.decode(lastSnapshot.payload)?.jpegBytes, 5)
        queue.didSend()
        XCTAssertEqual(queue.take()?.payload, Data([0xff, 0xd8, 5]))
        queue.didSend()
        XCTAssertNil(queue.take())
    }

    func testMobileEncoderProducesMacSnapshotContract() throws {
        // Captured Mac shape, including UInt32-keyed dictionary pairs and the Foundation date epoch.
        let mac = Data("""
        {
          "model":"DC-GH7","firmware":"1.8","fps":30.01,"switchingRecordingFormat":false,
          "canChangeRecordingFormat":true,"jpegBytes":162304,"parameters":[33554465,400],
          "capabilities":[33554465,{"current":400,"choices":[100,200,400,800]}],
          "body":{"batteryPercent":82,"remainingRaw":321},"menu":false,"recordingStart":1234.5,
          "videoShutterMode":true,"audioLevel":{"leftLevel":12,"rightLevel":14,"leftPeak":16,"rightPeak":18},
          "recordingFormat":{"width":3840,"height":2160,"fpsLabel":"29.97","resolutionBadge":"4K",
                             "aspectBadge":"16:9","bitrateMbps":200,"isHLG":true,"summary":"4K · HLG"},
          "recordingCatalog":{"currentFormatCode":3,"currentQualityID":10,"availableFormatCodes":[2,3,6],
                              "allowedQualityIDs":[10],"entries":[{"id":10,"rateRaw":2147486645,"pixelsCode":12,
                               "compressionBits":4368,"bitrateMbps":200,"vfr":false,"hlg":true,"slowAndQuick":false,
                               "cfexpress":true,"sd":true,"ssd":false,"resolution":{"width":3840,"height":2160}}]},
          "recordingFilter":{"allowedFrameRateRaws":[2147486645],"currentFrameRateRaw":2147486645}
        }
        """.utf8)
        let decoded = try XCTUnwrap(GH7MobileWirelessSnapshot.decode(mac))
        let outgoing = try XCTUnwrap(GH7WirelessPacket.json(decoded, as: .snapshot))
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: mac) as? NSDictionary)
        let actual = try XCTUnwrap(JSONSerialization.jsonObject(with: outgoing.payload) as? NSDictionary)
        XCTAssertEqual(actual, expected)
    }

    @MainActor
    func testColdStartupAndOfflineStartKeepNetworkCountersAtZero() {
        let before = GH7MobileWirelessTransmitter.offlineCounters
        let cold = GH7MobileWirelessTransmitter()
        XCTAssertFalse(cold.isTransmitting)
        cold.start(name: "iPhone", kind: .iphone, usbStreaming: false)
        let audited = GH7MobileWirelessTransmitter(offline: true)
        audited.start(name: "iPhone", kind: .iphone, usbStreaming: true)
        XCTAssertFalse(audited.isTransmitting)
        XCTAssertTrue(audited.peers.isEmpty)
        XCTAssertEqual(GH7MobileWirelessTransmitter.offlineCounters.listenerStarts, before.listenerStarts)
        XCTAssertEqual(GH7MobileWirelessTransmitter.offlineCounters.connectionStarts, before.connectionStarts)
    }

    private func transport(_ packet: GH7WirelessPacket, decoder: inout GH7WirelessPacketDecoder) throws -> GH7WirelessPacket {
        let wire = try XCTUnwrap(packet.encoded())
        XCTAssertTrue(try decoder.receive(Data(wire.prefix(3))).isEmpty)
        return try XCTUnwrap(decoder.receive(Data(wire.dropFirst(3))).only)
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
