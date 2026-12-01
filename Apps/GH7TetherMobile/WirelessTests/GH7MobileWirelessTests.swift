import CoreGraphics
import Foundation
import Network
import XCTest
@testable import GH7MobileWireless

final class GH7MobileWirelessTests: XCTestCase {
    // Mac's WirelessCameraSnapshot serializes a UInt32-keyed dictionary as alternating
    // keys and values. Its Date fields use seconds since Apple's reference date.
    private let snapshot = Data("""
    {
      "model":"DC-GH7","firmware":"1.8","fps":30.01,"menu":false,"videoShutterMode":true,
      "switchingRecordingFormat":false,"canChangeRecordingFormat":true,"jpegBytes":81231,
      "parameters":[33554465,400,33554497,28],
      "capabilities":[33554465,{"current":400,"choices":[100,200,400,800]}],
      "body":{"remainingRaw":4963,"stateRaw":256,"elapsedRaw":10,"focusBar":400,"batteryPercent":82},
      "recordingStart":1234.5,
      "recordingFormat":{"width":3840,"height":2160,"fpsLabel":"29.97","resolutionBadge":"4K",
                         "aspectBadge":"16:9","bitrateMbps":200,"isHLG":true,"summary":"4K · HLG"},
      "recordingCatalog":{
        "currentFormatCode":3,"currentQualityID":10,"availableFormatCodes":[2,3,6],"allowedQualityIDs":[10],
        "entries":[{
          "id":10,"rateRaw":2147486645,"pixelsCode":12,"compressionBits":4368,"bitrateMbps":200,
          "vfr":false,"hlg":true,"slowAndQuick":false,"cfexpress":true,"sd":true,"ssd":false,
          "resolution":{"width":3840,"height":2160}
        }]
      },
      "recordingFilter":{"allowedFrameRateRaws":[2147486645],"currentFrameRateRaw":2147486645}
    }
    """.utf8)

    func testMacSenderFrameLoopbackPreservesFragmentationAndOrder() throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let frames = [
            host(.hello, #"{"version":1,"role":"transmitter","name":"Mac Studio","kind":"mac","cameraModel":"DC-GH7"}"#),
            host(.permission, #""monitor""#),
            GH7WirelessPacket(kind: .snapshot, payload: snapshot),
            GH7WirelessPacket(kind: .jpeg, payload: jpeg)
        ]
        var bytes = Data()
        for packet in frames { try bytes.append(XCTUnwrap(packet.encoded())) }
        let helloLength = frames[0].payload.count + 1
        XCTAssertEqual(bytes.prefix(5), Data([0, 0, 0, UInt8(helloLength), 1]))
        var decoder = GH7WirelessPacketDecoder()
        var actual: [GH7WirelessPacket] = []
        for offset in stride(from: 0, to: bytes.count, by: 7) {
            try actual.append(contentsOf: decoder.receive(Data(bytes[offset..<min(bytes.count, offset + 7)])))
        }
        XCTAssertEqual(actual, frames)

        var client = GH7MobileReceiverInput()
        guard case let .identified(hello) = try client.receive(actual[0]),
              case .permission(.monitor) = try client.receive(actual[1]),
              case let .snapshot(state) = try client.receive(actual[2]),
              case let .jpeg(received) = try client.receive(actual[3]) else { return XCTFail("Unexpected Mac frame") }
        XCTAssertEqual(hello.cameraModel, "DC-GH7")
        XCTAssertEqual(received, jpeg)
        XCTAssertEqual(state.body.batteryPercent, 82)
        XCTAssertEqual(state.recordingStart, Date(timeIntervalSinceReferenceDate: 1234.5))
        XCTAssertEqual(state.recordingCatalog?.current?.resolution.aspectBadge, "16:9")
        XCTAssertEqual(state.parameters[GH7ControlParameter.iso.rawValue], 400)
        XCTAssertEqual(state.capabilities[GH7ControlParameter.iso.rawValue]?.choices, [100, 200, 400, 800])
    }

    func testMonitorGrantRevocationAndWireWriteEncoding() throws {
        var client = GH7MobileReceiverInput()
        _ = try client.receive(host(.hello, #"{"version":1,"role":"transmitter","name":"Mac","kind":"mac"}"#))
        let write = GH7WirelessCommand.write(parameter: GH7ControlParameter.iso.rawValue, value: 800)
        XCTAssertNil(client.command(write))
        _ = try client.receive(host(.permission, #""monitor""#))
        XCTAssertNil(client.command(write))
        _ = try client.receive(host(.permission, #""master""#))
        let packet = try XCTUnwrap(client.command(write))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.payload) as? [String: [String: UInt32]])
        XCTAssertEqual(json, ["write": ["parameter": 0x02000021, "value": 800]])
        XCTAssertEqual(packet.kind, .command)
        XCTAssertNotNil(client.command(.refresh))
        XCTAssertNotNil(client.command(.record(true)))
        XCTAssertNotNil(client.command(.setRecordingQuality(10)))
        XCTAssertNotNil(client.command(.setRecordingFormat(3)))
        XCTAssertNotNil(client.command(.touchAF(x: 20, y: 999)))
        XCTAssertNil(client.command(.touchAF(x: 20, y: 1000)))
        XCTAssertNil(client.command(.focus(5)))
        _ = try client.receive(host(.permission, #""monitor""#))
        XCTAssertNil(client.command(.record(false)))
    }

    func testWirelessMenuTouchAndFormatFilterRequireMasterGrant() throws {
        let commands: [GH7WirelessCommand] = [
            .menu(true), .touch(x: 58, y: 999), .setRecordingFrameRateFilter(UInt32.max)
        ]
        var client = GH7MobileReceiverInput()
        _ = try client.receive(host(.hello, #"{"version":1,"role":"transmitter","name":"Mac","kind":"mac"}"#))
        _ = try client.receive(host(.permission, #""monitor""#))
        XCTAssertTrue(commands.allSatisfy { client.command($0) == nil })
        _ = try client.receive(host(.permission, #""master""#))
        let packets = try commands.map { try XCTUnwrap(client.command($0)) }
        let payloads = try packets.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0.payload) as? [String: [String: NSNumber]]) }
        XCTAssertEqual(payloads[0], ["menu": ["_0": NSNumber(value: true)]])
        XCTAssertEqual(payloads[1], ["touch": ["x": 58, "y": 999]])
        XCTAssertEqual(payloads[2], ["setRecordingFrameRateFilter": ["_0": NSNumber(value: UInt32.max)]])
        XCTAssertNil(client.command(.touch(x: 1001, y: 110)))
        _ = try client.receive(host(.permission, #""monitor""#))
        XCTAssertTrue(commands.allSatisfy { client.command($0) == nil })
    }

    func testBriefBackgroundDoesNotExpireWirelessSession() {
        var policy = MobileWirelessBackgroundPolicy()
        XCTAssertTrue(policy.enter(at: 10))
        XCTAssertFalse(policy.enter(at: 20))
        XCTAssertFalse(policy.resume(at: 30))
        XCTAssertFalse(policy.expired(at: 90))
        XCTAssertTrue(policy.enter(at: 120))
        XCTAssertTrue(policy.resume(at: 165))
    }

    func testReceiverHelloMatchesMacDecoderAndRejectsInvalidFrames() throws {
        let hello = GH7WirelessHello(role: .receiver, name: "iPad Pro", kind: .ipad)
        let packet = try XCTUnwrap(GH7WirelessPacket.json(hello, as: .hello))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: packet.payload) as? [String: Any])
        XCTAssertEqual(fields["version"] as? Int, 1)
        XCTAssertEqual(fields["kind"] as? String, "ipad")
        XCTAssertEqual(fields["role"] as? String, "receiver")
        XCTAssertEqual(GH7WirelessHello.decode(packet, expecting: .receiver)?.name, "iPad Pro")
        var decoder = GH7WirelessPacketDecoder()
        XCTAssertThrowsError(try decoder.receive(Data([0, 0, 0, 0])))
        var client = GH7MobileReceiverInput()
        XCTAssertThrowsError(try client.receive(host(.permission, #""master""#)))
        XCTAssertThrowsError(try client.receive(packet))
    }

    @MainActor
    func testOfflineStartupAndFixtureSelectionNeverCreateSockets() {
        let before = GH7MobileWirelessSession.offlineCounters
        let normal = GH7MobileWirelessSession()
        XCTAssertFalse(normal.isBrowsing)
        XCTAssertTrue(normal.peers.isEmpty)

        let session = GH7MobileWirelessSession(offline: true)
        let peer = GH7WirelessPeer(name: "Mac", permission: .master, cameraModel: "DC-GH7")
        session.receiveOffline(peers: [peer])
        session.startDiscovery()
        session.connect(peer.id)
        XCTAssertFalse(session.isBrowsing)
        XCTAssertNil(session.connectedPeer)
        session.receiveOffline(peer: peer, snapshot: GH7MobileWirelessSnapshot(), frame: nil)
        XCTAssertEqual(session.connectedPeer?.permission, .master)
        XCTAssertFalse(session.send(.refresh))
        session.stop()
        XCTAssertNil(session.connectedPeer)

        let after = GH7MobileWirelessSession.offlineCounters
        XCTAssertEqual(before.listenerStarts, after.listenerStarts)
        XCTAssertEqual(before.browserStarts, after.browserStarts)
        XCTAssertEqual(before.connectionStarts, after.connectionStarts)
    }

    func testWaveformUsesAll256LumaRowsWithLatestFrameBackPressure() throws {
        let luma: UInt8 = 173
        let pixel: [UInt8] = [luma, luma, luma, 255]
        let bytes = Data(pixel + pixel + pixel)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGImage(width: 3, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 12, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let result = try XCTUnwrap(CinemaHistogram.measure(image, preferMetal: false))
        XCTAssertEqual(result.waveformLuma.count, 640 * 256)
        XCTAssertGreaterThan(result.waveformLuma[Int(luma) * 640], 0)
        XCTAssertEqual(result.waveformLuma[(Int(luma) - 1) * 640], 0)
        XCTAssertEqual(result.waveformImage()?.width, 640)
        XCTAssertEqual(result.waveformImage()?.height, 256)

        var queue = CinemaWaveformQueue<Int>()
        XCTAssertEqual(queue.submit(0), 0)
        for frame in 1...30 { XCTAssertNil(queue.submit(frame)) }
        XCTAssertEqual(queue.complete(), 30)
        XCTAssertNil(queue.complete())
    }

    private func host(_ type: GH7WirelessPacket.Kind, _ json: String) -> GH7WirelessPacket {
        GH7WirelessPacket(kind: type, payload: Data(json.utf8))
    }
}


extension GH7MobileWirelessTests {
    func testWirelessParametersEnablePeerToPeerAndDisableNagle() throws {
        let parameters = GH7MobileWirelessSession.peerToPeerTCPParameters()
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
