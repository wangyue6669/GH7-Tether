import CoreGraphics
import Foundation
import GH7TetherCore
import ImageIO
import XCTest
@testable import GH7MobileWireless

final class GH7MobileUSBSessionTests: XCTestCase {
    @MainActor
    func testOfflineDoesNotCreateTransportOrDiscoverDevices() {
        var instances = 0
        let blocked = GH7MobileUSBSession(offline: true, makeClient: {
            instances += 1
            fatalError("Offline mode must never invoke the transport factory")
        })

        blocked.startDiscovery()
        XCTAssertEqual(blocked.phase, .idle)
        XCTAssertEqual(instances, 0)
        XCTAssertEqual(GH7MobileUSBSession.offlineCounters.transportInstances, 0)
        XCTAssertEqual(GH7MobileUSBSession.offlineCounters.deviceBrowsers, 0)
        XCTAssertEqual(GH7MobileUSBSession.offlineCounters.hardwareRequests, 0)
    }

    @MainActor
    func testHandshakeFramesExposureFormatAndExactTailCleanup() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock })
        var previewJPEG: Data?
        session.onPreviewJPEG = { previewJPEG = $0 }
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }

        XCTAssertEqual(mock.orderedStages.prefix(2), ["discover", "open"])
        XCTAssertEqual(mock.requests.prefix(4).map(\.opcode), [0x1001, 0x9102, 0x9412, 0x9705])
        XCTAssertEqual(mock.requests[1].parameters, [0x00010001])
        XCTAssertEqual(mock.requests[2].cleanup, false)
        XCTAssertEqual(mock.requests[3].cleanup, false)
        XCTAssertTrue(mock.requests.contains { $0.opcode == 0x9415 && $0.parameters == [0x0d800011] })
        XCTAssertEqual(session.snapshot?.model, "DC-GH7")
        XCTAssertEqual(session.frameFeed.frame?.width, 64)
        XCTAssertEqual(previewJPEG, mock.expectedPreviewJPEG)
        XCTAssertEqual(previewJPEG?.prefix(2), Data([0xff, 0xd8]))
        XCTAssertEqual(session.snapshot?.audioLevel, GH7AudioLevel(leftLevel: 5, rightLevel: 7, leftPeak: 8, rightPeak: 10))
        XCTAssertEqual(session.snapshot?.body.batteryPercent, 83)
        XCTAssertEqual(session.snapshot?.body.remainingRaw, 7_500)
        XCTAssertEqual(session.snapshot?.capabilities[0x02000021]?.choices, [100, 200])

        XCTAssertTrue(session.send(.write(parameter: 0x02000021, value: 200)))
        try await waitUntil { session.snapshot?.parameters[0x02000021] == 200 }

        XCTAssertTrue(session.send(.setRecordingQuality(2)))
        try await waitUntil { session.snapshot?.recordingCatalog?.currentQualityID == 2 }
        XCTAssertTrue(session.send(.setRecordingFrameRateFilter(UInt32.max)))
        try await waitUntil { session.snapshot?.recordingFilter?.currentFrameRateRaw == UInt32.max }
        XCTAssertTrue(session.send(.setRecordingFormat(2)))
        try await waitUntil { session.snapshot?.recordingCatalog?.currentFormatCode == 2 }
        XCTAssertTrue(mock.requests.contains { $0.opcode == 0x9409 && $0.parameters == [0x06000013] })

        XCTAssertTrue(session.send(.menu(true)))
        try await waitUntil { session.snapshot?.menu == true && session.frameFeed.frame?.height == 640 }
        XCTAssertTrue(session.send(.touch(x: 400, y: 600)))
        XCTAssertTrue(session.send(.menu(false)))
        try await waitUntil { session.snapshot?.menu == false }
        XCTAssertTrue(mock.requests.contains { $0.opcode == 0x9416 && $0.parameters == [0x09000023] })
        XCTAssertTrue(mock.requests.contains { $0.opcode == 0x9416 && $0.parameters == [0x09000024] })

        XCTAssertTrue(session.send(.record(true)))
        try await waitUntil { session.snapshot?.recordingStart != nil }
        XCTAssertTrue(session.send(.record(false)))
        try await waitUntil { session.snapshot?.recordingStart == nil }
        XCTAssertEqual(mock.requests.filter { $0.opcode == 0x940c }.map(\.parameters), [[0x07000011], [0x07000012, 1]])
        XCTAssertFalse(mock.requests.contains { $0.parameters == [0x51000021] })

        session.applicationPhaseChanged(background: true)
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(mock.requests.suffix(2).map(\.opcode), [0x9412, 0x9705])
        XCTAssertEqual(mock.requests.suffix(2).map(\.cleanup), [true, true])
        XCTAssertEqual(mock.orderedStages.suffix(3), ["9412", "9705", "close"])
        XCTAssertEqual(mock.maxConcurrent, 1)
        XCTAssertFalse(mock.requests.contains { [0x100b, 0x940d, 0x9406].contains($0.opcode) })
        XCTAssertFalse(mock.requests.contains { $0.opcode == 0x940c && $0.parameters.contains { [0x07000021, 0x07000022].contains($0) } })
        XCTAssertNil(session.frameFeed.frame)
        XCTAssertNil(session.snapshot)
    }

    @MainActor
    func testFlowLifecycleRecordingTimeoutStopFallbackAndClipEventAreSerial() async throws {
        for stopResponse: UInt16 in [0x2001, 0x2006] {
            let mock = try MockUSBClient()
            mock.usbProductID = 0x2384
            mock.flowStopResponse = stopResponse
            let session = GH7MobileUSBSession(makeClient: { mock })
            session.startDiscovery()
            try await waitUntil { session.devices == [mock.device] }
            session.connect(mock.device)
            try await waitUntil { session.phase == .streaming }

            XCTAssertEqual(mock.requests.prefix(3).map(\.opcode), [0x1001, 0x9102, 0x9415])
            XCTAssertEqual(mock.requests[2].parameters, [0x51000021])
            XCTAssertEqual(mock.requests[2].outData, Data([0x21, 0, 0, 0x51, 2, 0, 0, 0, 1, 0]))
            XCTAssertTrue(session.canStartFlowPlayback)
            XCTAssertTrue(session.send(.record(true)))
            try await waitUntil { session.snapshot?.recordingStart != nil }
            XCTAssertFalse(session.canStartFlowPlayback)
            XCTAssertTrue(session.send(.record(false)))
            try await waitUntil { session.snapshot?.recordingStart == nil }
            let handle: UInt32 = 0x6300801a
            mock.emitFlowClipEvent(handle: handle)
            try await waitUntil { mock.requests.contains { $0.opcode == 0x9901 } }
            let count = mock.requests.count
            try await waitUntil { mock.requests.dropFirst(count).contains { $0.opcode == 0x9706 } }

            let recording = mock.requests.filter { $0.opcode == 0x940c }
            let stops: [[UInt32]] = stopResponse == 0x2006 ? [[0x07000012], [0x07000012, 1]] : [[0x07000012]]
            XCTAssertEqual(recording.map(\.parameters), [[0x07000011]] + stops)
            XCTAssertTrue(recording.allSatisfy { $0.timeout >= 3 && $0.outData == nil })
            let lookups = mock.requests.filter { $0.opcode == 0x9901 }
            XCTAssertEqual(lookups.map(\.parameters), [[0x51000011, handle]])
            XCTAssertTrue(lookups.allSatisfy { $0.timeout >= 2 && $0.outData == nil })
            XCTAssertNil(session.error)

            session.disconnect()
            try await waitUntil { session.phase == .idle }
            XCTAssertEqual(mock.orderedStages.suffix(5), ["9412", "9705", "9415", "9103", "close"])
            let flowOff = mock.requests[mock.requests.count - 2]
            XCTAssertEqual(flowOff.parameters, [0x51000021])
            XCTAssertEqual(flowOff.outData, Data([0x21, 0, 0, 0x51, 2, 0, 0, 0, 0, 0]))
            XCTAssertEqual(mock.maxConcurrent, 1)
        }
    }

    func testFlowTransportWhitelistChecksExactWireForms() throws {
        for enabled in [false, true] {
            let flow = GH7FlowPlaybackCommand.flowState(enabled)
            XCTAssertTrue(MobileUSBCommand.permitted(flow))
            let bytes = try XCTUnwrap(flow.outData)
            XCTAssertFalse(MobileUSBCommand.permitted(GH7CommandRecipe(opcode: flow.opcode,
                parameters: flow.parameters, outData: bytes.prefix(9), isReadOnly: false)))
            XCTAssertFalse(MobileUSBCommand.permitted(GH7CommandRecipe(opcode: flow.opcode,
                parameters: flow.parameters, outData: bytes.prefix(8) + Data([2, 0]), isReadOnly: false)))
        }
        XCTAssertTrue(MobileUSBCommand.permitted(MobileUSBCommand.stopFlowRecording))
        XCTAssertFalse(MobileUSBCommand.permitted(GH7CommandRecipe(opcode: 0x9905,
            parameters: [0x52000013], outData: Data(), isReadOnly: false)))
    }

    @MainActor
    func testMissingFlowClipRestoresLiveViewOnSameSerialWorker() async throws {
        let mock = try MockUSBClient()
        mock.usbProductID = 0x2384
        mock.flowPlayStartResponse = 0x2009
        let session = GH7MobileUSBSession(makeClient: { mock })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }

        let clip = try mock.flowClipFixture()
        session.beginFlowPlayback(clip)
        XCTAssertFalse(session.send(.record(true)))
        try await waitUntil {
            !session.flowPlayback.isEngaged && session.flowPlayback.notice != nil
        }
        let start = try XCTUnwrap(mock.requests.firstIndex { $0.parameters == [0x52000011] })
        XCTAssertEqual(mock.requests[start].opcode, 0x9905)
        XCTAssertEqual(mock.requests[start].outData?.count, 102)
        XCTAssertEqual(mock.requests[(start - 2)...(start + 2)].map(\.parameters),
                       [[0x0d000011], [0x800500f1], [0x52000011], [0x0d000010], [0x800500f0]])
        let restored = start + 3
        try await waitUntil { mock.requests.dropFirst(restored).contains { $0.opcode == 0x9706 } }
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertEqual(mock.maxConcurrent, 1)
        XCTAssertNil(session.error)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testFlowClipUsesRecordingPosterAndCannotSurviveDisconnect() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = directory.appendingPathComponent("flow_clips.json")
        try Data("[]".utf8).write(to: legacy)
        let playback = GH7FlowPlayback(legacyLibraryDirectory: directory)
        let mock = try MockUSBClient()
        mock.usbProductID = 0x2384
        mock.flowClipReady = true
        let session = GH7MobileUSBSession(makeClient: { mock }, flowPlayback: playback)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))

        XCTAssertTrue(session.send(.record(true)))
        try await waitUntil { session.snapshot?.recordingStart != nil }
        let recent = mock.requests.count
        try await waitUntil { mock.requests.dropFirst(recent).contains { $0.opcode == 0x9706 } }
        XCTAssertTrue(session.send(.record(false)))
        try await waitUntil { session.snapshot?.recordingStart == nil }
        let clip = try mock.flowClipFixture()
        mock.emitFlowClipEvent(handle: clip.handle)
        try await waitUntil { playback.thumbnails[clip.globalClipID] != nil }
        let poster = try XCTUnwrap(playback.thumbnails[clip.globalClipID])
        XCTAssertEqual(Double(poster.width) / Double(poster.height), 16.0 / 9.0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(poster.width, 480)
        XCTAssertEqual(playback.latestRecorded?.globalClipID, clip.globalClipID)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        mock.holdFlowLookup = true
        mock.emitFlowClipEvent(handle: clip.handle)
        try await waitUntil { mock.heldFlowLookup != nil }
        session.disconnect()
        XCTAssertTrue(playback.clips.isEmpty)
        XCTAssertTrue(playback.thumbnails.isEmpty)
        XCTAssertNil(playback.latestRecorded)
        mock.heldFlowLookup?.resume()
        mock.heldFlowLookup = nil
        try await waitUntil { session.phase == .idle }
        XCTAssertTrue(playback.clips.isEmpty)

        mock.holdFlowLookup = false
        let closePaths: [() -> Void] = [
            { mock.onRemoval?() },
            { session.applicationWillTerminate() }
        ]
        for close in closePaths {
            session.startDiscovery()
            try await waitUntil { session.devices == [mock.device] }
            session.connect(mock.device)
            try await waitUntil { session.phase == .streaming }
            XCTAssertTrue(playback.clips.isEmpty)
            mock.emitFlowClipEvent(handle: clip.handle)
            try await waitUntil { playback.thumbnails[clip.globalClipID] != nil }
            close()
            XCTAssertTrue(playback.clips.isEmpty)
            XCTAssertTrue(playback.thumbnails.isEmpty)
            XCTAssertNil(playback.latestRecorded)
            try await waitUntil { session.phase == .idle }
        }
    }

    @MainActor
    func testManualFocusRefusalPublishesMFNoticeAndPreservesPreview() async throws {
        let mock = try MockUSBClient()
        mock.focusDriveResponse = 0x201d
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        let before = mock.requests.count
        XCTAssertTrue(session.send(.focus(FocusDrive.nearSlow.rawValue)))
        try await waitUntil {
            session.snapshot?.error == GH7MonitorFeedback.manualFocusRequired &&
                mock.requests.dropFirst(before).contains { $0.opcode == 0x9706 }
        }
        XCTAssertEqual(mock.requests.dropFirst(before).filter { $0.parameters == [0x03010011] }.count, 1)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testFlow2015ReactivatesAtStartupAndInStreamingWithoutClosing() async throws {
        let mock = try MockUSBClient()
        mock.usbProductID = 0x2384
        mock.flowWaitResponses = Array(repeating: 0x2015, count: 11)
        let session = GH7MobileUSBSession(makeClient: { mock }, now: { mock.time }, sleep: { delay in
            mock.time += delay
            await Task.yield()
        })
        var events: [String] = []
        var decoded = 0
        session.onDiagnostic = { events.append($0) }
        session.onPreviewJPEG = { _ in decoded += 1 }
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertEqual(session.snapshot?.usbMode, .flow)
        XCTAssertGreaterThan(decoded, 3)
        let prior = decoded
        mock.flowWaitResponses = Array(repeating: 0x2015, count: 11)
        try await waitUntil { events.filter { $0.contains("取景缓冲重激活") }.count == 2 && decoded > prior }
        let starts = mock.requests.indices.filter {
            mock.requests[$0].opcode == 0x9412 && mock.requests[$0].parameters == [0x0d000010]
        }
        XCTAssertEqual(starts.count, 3)
        for index in starts {
            XCTAssertEqual(mock.requests[index + 1].opcode, 0x9705)
            XCTAssertEqual(mock.requests[index + 1].parameters, [0x800500f0])
        }
        XCTAssertEqual(session.phase, .streaming)
        XCTAssertNil(session.error)
        XCTAssertEqual(mock.maxConcurrent, 1)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testRecordingChangesRecoverStaleBufferAndRearmAfterEveryDecodedFrame() async throws {
        for pid: UInt16 in [0x2384, 0x2382] {
            let mock = try MockUSBClient()
            mock.usbProductID = pid
            mock.recordingSwitchWaits = [6.25, 0.60, 0.60]
            let session = GH7MobileUSBSession(makeClient: { mock }, now: { mock.time }, sleep: { delay in
                mock.time += delay
                await Task.yield()
            })
            let totalChanges = mock.recordingSwitchWaits.count
            var recoveredChanges = 0
            session.onPreviewJPEG = { _ in
                if mock.recordingBufferReady { recoveredChanges = totalChanges - mock.recordingSwitchWaits.count }
            }
            session.startDiscovery()
            try await waitUntil { session.devices == [mock.device] }
            session.connect(mock.device)
            try await waitUntil { session.phase == .streaming }
            let changes: [(GH7WirelessCommand, UInt32, Int)] = [
                (.setRecordingQuality(2), 0x06000013, 3),
                (.setRecordingFormat(2), 0x06000014, 1),
                (.setRecordingFrameRateFilter(.max), 0x06000031, 1)
            ]
            for (index, change) in changes.enumerated() {
                let before = mock.requests.count
                XCTAssertTrue(session.send(change.0))
                try await waitUntil { recoveredChanges > index || session.phase == .idle }
                XCTAssertEqual(session.phase, .streaming, "PID \(pid), change \(index): \(session.error ?? "")")
                guard session.phase == .streaming else { return }
                let window = Array(mock.requests.dropFirst(before))
                let switchCall = try XCTUnwrap(window.first { $0.opcode == 0x9409 })
                XCTAssertEqual(switchCall.parameters, [change.1])
                let recovery = window.filter { [0x9412, 0x9705].contains($0.opcode) }
                let sequence: [[UInt32]] = [[0x0d000011], [0x800500f1], [0x0d000010], [0x800500f0]]
                XCTAssertEqual(recovery.map(\.parameters), (0..<change.2).flatMap { _ in sequence })
                XCTAssertTrue(recovery.allSatisfy { $0.cleanup != true })
                for round in 0..<change.2 where recovery.count == change.2 * 4 {
                    let offset = round * 4
                    XCTAssertGreaterThanOrEqual(recovery[offset + 2].at - recovery[offset + 1].at, 0.120 - 1e-9)
                    if round > 0 {
                        XCTAssertGreaterThanOrEqual(recovery[offset].at - recovery[offset - 1].at, 0.800 - 1e-9)
                    }
                }
                if index == 0 { XCTAssertGreaterThan(mock.time - switchCall.at, 6) }
                XCTAssertEqual(mock.maxConcurrent, 1)
                XCTAssertFalse(mock.orderedStages.contains("close"))
            }
            session.disconnect()
            try await waitUntil { session.phase == .idle }
        }
    }

    @MainActor
    func testTetherAllowsARefusedMonitorOn() async throws {
        let mock = try MockUSBClient()
        mock.monitorOnResponse = 0x2005
        mock.usbProductID = 0x2382
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertEqual(session.snapshot?.usbMode, .tether)
        XCTAssertTrue(mock.requests.contains { $0.opcode == 0x9705 && $0.parameters == [0x800500f0] })
        XCTAssertNotNil(session.frameFeed.frame)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testFlowGuardDoesNotSubmitMenuAndKeepsLiveView() async throws {
        let mock = try MockUSBClient()
        mock.usbProductID = 0x2384
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        var blocked = 0
        session.onDiagnostic = { if $0 == GH7MobileUSBSession.flowMenuNotice { blocked += 1 } }
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertFalse(session.cameraMenuSupported)
        XCTAssertEqual(session.snapshot?.cameraMenuSupported, false)
        XCTAssertTrue(session.send(.menu(true)))
        XCTAssertTrue(session.send(.menu(false)))
        try await waitUntil { blocked == 2 }
        XCTAssertFalse(mock.requests.contains {
            $0.opcode == 0x9416 && $0.parameters.contains { [0x09000021, 0x09000022, 0x09000023].contains($0) }
        })
        XCTAssertEqual(session.snapshot?.menu, false)
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testLoadedCardVideoQueuesDownloadWhileNextPageIsInFlight() async throws {
        let mock = try MockUSBClient()
        mock.paginateCardFixture = true
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertTrue(session.enterCardBrowse())
        try await waitUntil { !session.cardLoading && session.cardHasMore && session.cardObjects.count == 1 }
        session.loadMoreCardObjects()
        try await waitUntil { mock.heldCardPage != nil }
        let appeared = try XCTUnwrap(session.cardObjects.first)
        session.downloadCardObject(handle: appeared.id)
        XCTAssertFalse(mock.requests.contains { $0.opcode == 0x101b })
        mock.heldCardPage?.resume()
        mock.heldCardPage = nil
        try await waitUntil { session.cachedCardFiles[appeared.id] != nil }
        XCTAssertFalse(session.cardLoading)
        XCTAssertFalse(session.cardHasMore)
        XCTAssertEqual(mock.maxConcurrent, 1)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testDirectCardVideoCancellationRetryCacheAndResumeKeepPTPSerial() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertTrue(session.enterCardBrowse())
        try await waitUntil { !session.cardLoading && session.cardObjects.count == 1 }
        let movie = try XCTUnwrap(session.cardObjects.first)
        XCTAssertEqual(movie.kind, .movie)
        XCTAssertTrue(GH7CardMediaFilter.video.includes(movie.kind))
        XCTAssertNil(movie.thumbnail)
        XCTAssertFalse(movie.needsDownloadConfirmation)
        XCTAssertFalse(mock.requests.contains { $0.opcode == 0x100a })

        mock.holdCardRead = true
        session.downloadCardObject(handle: movie.id)
        try await waitUntil { mock.heldCardRead != nil }
        session.cancelCardDownload()
        XCTAssertNil(session.cardProgress)
        mock.holdCardRead = false
        mock.heldCardRead?.resume()
        mock.heldCardRead = nil
        session.downloadCardObject(handle: movie.id)
        try await waitUntil { session.cachedCardFiles[movie.id] != nil }
        let file = try XCTUnwrap(session.cachedCardFiles[movie.id])
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value, movie.byteCount)
        let reads = mock.requests.filter { $0.opcode == 0x101b }
        XCTAssertEqual(reads.map { $0.parameters.last }, [GH7CardCommand.blockBytes, GH7CardCommand.blockBytes, 5])
        session.downloadCardObject(handle: movie.id)
        session.exitCardBrowse()
        try await waitUntil { session.cardBrowsePhase == .idle }
        XCTAssertEqual(mock.requests.filter { $0.opcode == 0x101b }.count, reads.count)
        XCTAssertEqual(mock.maxConcurrent, 1)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testTetherMenuAndOpticalRefusalsRecoverAtSameJPEGDimensions() async throws {
        let mock = try MockUSBClient()
        mock.fixedMenuSize = true
        mock.usbProductID = 0x2382
        mock.opticalEndResponses = [0x030000d6: 0x201d, 0x03000054: 0x2002, 0x030000d5: 0x201d]
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        var frames = 0
        var events: [String] = []
        session.onPreviewJPEG = { _ in frames += 1 }
        session.onDiagnostic = { events.append($0) }
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }

        XCTAssertTrue(session.send(.opticalMagnifyStart(x: 500, y: 500)))
        try await waitUntil { session.snapshot?.opticalFocus != nil }
        let beforeEnd = mock.requests.count
        XCTAssertTrue(session.send(.opticalMagnifyEnd))
        try await waitUntil { session.snapshot?.opticalMagnifyActive == false }
        XCTAssertNil(session.snapshot?.opticalFocus)
        let endTags = mock.requests.dropFirst(beforeEnd).compactMap { $0.parameters.first }
            .filter { [0x030000d6, 0x03000054, 0x030000d5].contains($0) }
        XCTAssertEqual(endTags, [0x030000d6, 0x03000054, 0x030000d5])

        for code: UInt16 in [0x2001, 0x201d] {
            mock.menuOpenResponse = code
            mock.menuCloseResponse = code == 0x2001 ? 0x201d : 0x2002
            let previousFrame = frames
            XCTAssertTrue(session.send(.menu(true)))
            try await waitUntil { session.snapshot?.menu == true && frames >= previousFrame + 3 }
            XCTAssertEqual(session.frameFeed.frame?.height, 36)
            XCTAssertTrue(events.contains { $0.contains("机身菜单首帧 · 64×36") })
            let before = mock.requests.count
            XCTAssertTrue(session.send(.touch(x: 1000, y: 600)))
            try await waitUntil { mock.requests.dropFirst(before).contains { $0.parameters == [0x09000024] } }
            XCTAssertTrue(session.send(.menu(false)))
            try await waitUntil { session.snapshot?.menu == false }
        }
        XCTAssertEqual(session.phase, .streaming)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testOpticalMagnificationFallbackEndsBeforeMenuWorkspaceAndUSBClose() async throws {
        let mock = try MockUSBClient()
        mock.videoMagnifyResponse = 0x201d
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming && session.frameFeed.frame != nil }
        XCTAssertEqual(session.snapshot?.opticalMagnifyActive, false)
        XCTAssertTrue(session.send(.opticalMagnifyStart(x: 500, y: 500)))
        try await waitUntil { session.snapshot?.opticalMagnifyActive == true }
        XCTAssertTrue(session.send(.opticalMagnifyMove(x: .max, y: 800)))
        try await waitUntil { mock.requests.contains { $0.parameters == [0x03000053] } }
        XCTAssertTrue(session.send(.menu(true)))
        try await waitUntil { session.snapshot?.menu == true }
        XCTAssertEqual(session.snapshot?.opticalMagnifyActive, false)
        let opening = mock.requests.compactMap { $0.parameters.first }.filter {
            [0x030000d1, 0x03000051, 0x03000053, 0x03000054, 0x09000021].contains($0)
        }
        XCTAssertEqual(opening, [0x030000d1, 0x03000051, 0x03000053, 0x03000054, 0x09000021])

        XCTAssertTrue(session.send(.menu(false)))
        try await waitUntil { session.snapshot?.menu == false && session.frameFeed.frame?.height != 640 }
        mock.videoMagnifyResponse = 0x2001
        XCTAssertTrue(session.send(.opticalMagnifyStart(x: 500, y: 500)))
        try await waitUntil { session.snapshot?.opticalMagnifyActive == true }
        session.setOpticalMagnifyAvailable(false)
        try await waitUntil { session.snapshot?.opticalMagnifyActive == false }
        XCTAssertEqual(mock.requests.filter { $0.parameters == [0x030000d6] }.count, 1)

        session.setOpticalMagnifyAvailable(true)
        XCTAssertTrue(session.send(.opticalMagnifyStart(x: 500, y: 500)))
        try await waitUntil { session.snapshot?.opticalMagnifyActive == true }
        session.disconnect()
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(mock.requests.suffix(3).map(\.parameters), [[0x030000d6], [0x0d000011], [0x800500f1]])
        XCTAssertEqual(mock.maxConcurrent, 1)
    }

    @MainActor
    func testOpticalMagnificationWorksAfterDisconnectFromMedia() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming && session.frameFeed.frame != nil }
        session.setOpticalMagnifyAvailable(false)
        session.disconnect()
        try await waitUntil { session.phase == .idle }

        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming && session.frameFeed.frame != nil }
        XCTAssertTrue(session.send(.opticalMagnifyStart(x: 500, y: 500)))
        try await waitUntil { session.snapshot?.opticalMagnifyActive == true }
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testConfirmedExposureRejectsStaleChoicesAndReadsBackApplyAndUndo() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.verifiedExposureChoices(for: .iso) == [100, 200] }
        let tag = GH7ControlParameter.iso.rawValue
        do {
            try await session.writeVerifiedExposure(.iso, expected: 200, value: 100)
            XCTFail("A stale value must not write")
        } catch MobileVerifiedExposureError.stale {}
        XCTAssertFalse(mock.requests.contains { $0.opcode == 0x9403 })

        try await session.writeVerifiedExposure(.iso, expected: 100, value: 200)
        XCTAssertEqual(session.snapshot?.parameters[tag], 200)
        try await session.writeVerifiedExposure(.iso, expected: 200, value: 100)
        XCTAssertEqual(session.snapshot?.parameters[tag], 100)
        XCTAssertEqual(mock.requests.filter { $0.opcode == 0x9403 }.count, 2)
        XCTAssertEqual(mock.maxConcurrent, 1)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testDiscoveryStopRetainsAdapterUntilFrameworkClose() async throws {
        let mock = try MockUSBClient()
        mock.holdClose = true
        var instances = 0
        let session = GH7MobileUSBSession(makeClient: { instances += 1; return mock })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.stopDiscovery()
        try await waitUntil { mock.orderedStages.last == "close" }
        XCTAssertEqual(session.phase, .disconnecting)
        XCTAssertTrue(session.devices.isEmpty)
        session.startDiscovery()
        XCTAssertEqual(instances, 1)
        XCTAssertTrue(mock.requests.isEmpty)
        session.stopDiscovery()
        mock.isFrameworkClosePending = false
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(instances, 1)
    }

    @MainActor
    func testConnectedSessionCanQueueDiscoveryDuringCloseAndReconnectImmediately() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock }, sleep: { _ in await Task.yield() })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming && session.frameFeed.frame != nil }

        mock.holdClose = true
        session.disconnect()
        session.startDiscovery()
        try await waitUntil { mock.orderedStages.last == "close" }
        XCTAssertEqual(session.phase, .disconnecting)
        XCTAssertNil(session.snapshot)
        XCTAssertEqual(mock.orderedStages.suffix(3), ["9412", "9705", "close"])
        XCTAssertEqual(mock.orderedStages.filter { $0 == "discover" }.count, 1)

        mock.holdClose = false
        mock.isFrameworkClosePending = false
        try await waitUntil { session.phase == .discovering && session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming && session.frameFeed.frame != nil }
        XCTAssertEqual(mock.requests.filter { $0.opcode == 0x1001 }.map(\.tid), [1, 1])
        XCTAssertEqual(mock.orderedStages.filter { $0 == "open" }.count, 2)
        XCTAssertEqual(mock.maxConcurrent, 1)
        XCTAssertFalse(mock.requests.contains { $0.opcode == 0x9103 })
        XCTAssertNil(session.error)

        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testCloseTimeoutReturnsIdleAndBlocksDiscoveryUntilPhysicalRelease() async throws {
        let mock = try MockUSBClient()
        mock.holdClose = true
        var instances = 0
        let session = GH7MobileUSBSession(makeClient: { instances += 1; return mock },
                                          frameworkCloseTimeout: .milliseconds(80))
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.stopDiscovery()
        session.startDiscovery()
        try await waitUntil { session.phase == .idle }
        XCTAssertNotNil(session.error)
        XCTAssertTrue(session.devices.isEmpty)
        session.startDiscovery()
        XCTAssertEqual(instances, 1)

        mock.holdClose = false
        mock.isFrameworkClosePending = false
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        XCTAssertEqual(instances, 2)
        XCTAssertNil(session.error)
        session.stopDiscovery()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    func testRejectsUnverifiedCameraWithoutVendorCommands() async throws {
        let mock = try MockUSBClient(model: "DC-S5")
        let session = GH7MobileUSBSession(makeClient: { mock })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(mock.requests.map(\.opcode), [0x1001])
        XCTAssertEqual(mock.orderedStages.last, "close")
        XCTAssertNotNil(session.error)
    }

    func testResyncCoalescesMenuExitAspectChangesAndLightweightPoll() {
        var sync = MobileUSBResyncState()
        let wide = CGSize(width: 1280, height: 720)
        let openGate = CGSize(width: 1280, height: 960)
        sync.complete(status: Data([1]), at: 10)
        sync.observeFrame(size: wide, menu: false)
        XCTAssertFalse(sync.refreshPending)
        XCTAssertFalse(sync.pollDue(at: 12.49))
        XCTAssertTrue(sync.pollDue(at: 12.5))
        XCTAssertFalse(sync.observeStatus(Data([1]), at: 12.5))
        sync.observeFrame(size: CGSize(width: 960, height: 640), menu: true)
        XCTAssertFalse(sync.refreshPending)
        sync.observeFrame(size: wide, menu: false)
        XCTAssertTrue(sync.refreshPending)
        let revision = sync.revision
        sync.observeFrame(size: openGate, menu: false)
        XCTAssertGreaterThan(sync.revision, revision)
        sync.complete(status: Data([1]), at: 14)
        XCTAssertFalse(sync.refreshPending)
        XCTAssertTrue(sync.observeStatus(Data([2]), at: 16.5))
        XCTAssertTrue(sync.refreshPending)
        sync.complete(status: Data([2]), at: 17)
        XCTAssertFalse(sync.refreshPending)
        XCTAssertFalse(sync.observeStatus(Data([2]), at: 19.5))
    }

    @MainActor
    func testCameraMenuExitReloadsFormatAndISOWithoutAppCommand() async throws {
        let mock = try MockUSBClient()
        let session = GH7MobileUSBSession(makeClient: { mock })
        session.startDiscovery()
        try await waitUntil { session.devices == [mock.device] }
        session.connect(mock.device)
        try await waitUntil { session.phase == .streaming }
        XCTAssertEqual(session.snapshot?.recordingCatalog?.currentQualityID, 1)
        mock.changeCameraMenu(open: true)
        try await waitUntil { session.snapshot?.menu == true }
        let readStart = mock.requests.count
        mock.changeCameraMenu(open: false, iso: 200, quality: 2)
        try await waitUntil {
            session.snapshot?.recordingCatalog?.currentQualityID == 2 && session.snapshot?.parameters[0x02000021] == 200
        }
        let traffic = Array(mock.requests.dropFirst(readStart))
        XCTAssertFalse(traffic.contains { $0.opcode == 0x9403 || $0.opcode == 0x9409 })
        XCTAssertTrue(traffic.contains { $0.opcode == 0x9408 && $0.parameters == [0x06000010] })
        XCTAssertGreaterThan(traffic.filter { $0.opcode == 0x9706 }.count, 8)
        XCTAssertEqual(mock.maxConcurrent, 1)
        session.disconnect()
        try await waitUntil { session.phase == .idle }
    }

    @MainActor
    private func waitUntil(_ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(4))
        while !ready() {
            guard ContinuousClock.now < limit else {
                XCTFail("Timed out waiting for USB mock session")
                throw GH7CameraError.timeout
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
private final class MockUSBClient: MobileUSBPTPClient {
    struct Request {
        let opcode: UInt16
        let tid: UInt32
        let parameters: [UInt32]
        let cleanup: Bool?
        let at: Double
        let timeout: TimeInterval
        let outData: Data?
    }

    let device = CameraDeviceDescriptor(id: "USB-MOCK", name: "DC-GH7", transport: .usb, canAcceptPTPCommands: true)
    var onDiscoveryChanged: (([CameraDeviceDescriptor]) -> Void)?
    var onRemoval: (() -> Void)?
    var isFrameworkClosePending = false
    var holdClose = false
    var paginateCardFixture = false
    var heldCardPage: CheckedContinuation<Void, Never>?
    var holdCardRead = false
    var heldCardRead: CheckedContinuation<Void, Never>?
    private let cardVideoSize = GH7CardCommand.blockBytes + 5

    var focusDriveResponse: UInt16 = 0x2001
    var videoMagnifyResponse: UInt16 = 0x2001
    var menuOpenResponse: UInt16 = 0x2001
    var menuCloseResponse: UInt16 = 0x2001
    var opticalEndResponses: [UInt32: UInt16] = [:]
    var fixedMenuSize = false
    var monitorOnResponse: UInt16 = 0x2001
    var recordingSwitchWaits: [Double] = []
    private var recordingFrameNotBefore: Double?
    private var recordingBufferRestarted = false
    var recordingBufferReady: Bool {
        guard let readyAt = recordingFrameNotBefore else { return false }
        return recordingBufferRestarted && time >= readyAt
    }
    var flowWaitResponses: [UInt16] = []
    var flowStopResponse: UInt16 = 0x2001
    var flowPlayStartResponse: UInt16 = 0x2001
    var flowClipReady = false
    var holdFlowLookup = false
    var heldFlowLookup: CheckedContinuation<Void, Never>?
    private let flowEvents = PTPEventArrivalInbox()
    private var retainedFlowEvents: [PTPEventArrival] = []
    var usbProductID: UInt16?
    var time = 0.0
    private(set) var orderedStages: [String] = []
    private(set) var requests: [Request] = []
    private(set) var maxConcurrent = 0
    private var inFlight = 0
    private let model: String
    private let regularFrame: Data
    var expectedPreviewJPEG: Data? { LiveViewFrameParser.inspect(regularFrame).frame?.imageData }
    private let menuFrame: Data
    private var iso: UInt32 = 100
    private var kind: UInt16 = 3
    private var quality: UInt16 = 1
    private var filter: UInt32 = 2997
    private var menu = false
    private var activeQuality = MockUSBClient.words(480, 640, 10, 30)

    init(model: String = "DC-GH7") throws {
        self.model = model
        regularFrame = try Self.liveFrame(width: 64, height: 36)
        menuFrame = try Self.liveFrame(width: 960, height: 640)
    }

    func discover() async throws -> [CameraDeviceDescriptor] {
        orderedStages.append("discover")
        return [device]
    }

    func openSession(device: CameraDeviceDescriptor) async throws {
        XCTAssertEqual(device, self.device)
        _ = flowEvents.drain()
        retainedFlowEvents.removeAll()
        orderedStages.append("open")
    }

    func closeSession() async {
        XCTAssertEqual(inFlight, 0)
        isFrameworkClosePending = holdClose
        orderedStages.append("close")
    }

    func emitFlowClipEvent(handle: UInt32) {
        let packet = Self.dwords(16) + Self.words(4, 0xc217) + Self.dwords(0, handle)
        flowEvents.receive(packet: packet, sessionEpoch: 1, sourceDeviceIdentifier: device.id, receivedAt: Date(), receivedUptime: time)
    }

    func flowClipFixture() throws -> GH7FlowClipRecord {
        try GH7FlowClipRecord.parse(flowClipPayload(), cameraModel: model)
    }

    private func flowClipPayload() throws -> Data {
        let name = Data("A005C026_261201_I405.MOV".utf8)
        let payload = Self.dwords(0x6300801a) + name + Data(repeating: 0, count: 25 - name.count)
            + Data(String(repeating: "a", count: 64).utf8) + Data([0]) + Self.words(4)
        let details = Self.dwords(2397) + Data([0, 0, 0, 0]) + Self.dwords(48000)
            + Data([2, 24]) + Self.words(0) + Self.dwords(72) + Self.words(1)
        return try PTPCodec.tlv(tag: 0x51000011, value: payload + details)
    }

    func traceSnapshot() -> MobileUSBTraceSnapshot {
        retainedFlowEvents.append(contentsOf: flowEvents.drain().arrivals)
        return MobileUSBTraceSnapshot(ptpEvents: retainedFlowEvents)
    }

    func send(command: Data, outData: Data?, timeout: TimeInterval, liveViewCleanup: Bool?) async throws -> PTPTransportReply {
        let opcode = try PTPCodec.uint16(command, at: 6)
        let tid = try PTPCodec.uint32(command, at: 8)
        let parameters = try stride(from: 12, to: command.count, by: 4).map { try PTPCodec.uint32(command, at: $0) }
        requests.append(Request(opcode: opcode, tid: tid, parameters: parameters, cleanup: liveViewCleanup, at: time,
                                timeout: timeout, outData: outData))
        orderedStages.append(String(format: "%04x", opcode))
        inFlight += 1
        maxConcurrent = max(maxConcurrent, inFlight)
        defer { inFlight -= 1 }
        await Task.yield()

        let selector = parameters.first ?? 0
        var data = Data()
        var code: UInt16 = 0x2001
        var replyParameters = Data()
        switch (opcode, selector) {
        case (0x1001, _): data = deviceInfo()
        case (0x940c, 0x07000012) where parameters.count == 1: code = flowStopResponse
        case (0x9901, 0x51000011):
            if holdFlowLookup { await withCheckedContinuation { heldFlowLookup = $0 } }
            if flowClipReady { data = try flowClipPayload() }
            else { code = 0x2009 }
        case (0x9905, 0x52000011): code = flowPlayStartResponse
        case (0x1004, _): data = Self.dwords(1, 0x10001)
        case (0x1006, 0x10001): replyParameters = Self.dwords(paginateCardFixture ? 41 : 1)
        case (0x1006, _): code = 0x2008
        case (0x1007, 0x10001):
            data = paginateCardFixture
                ? Self.dwords(41) + Data((100...139).flatMap { Self.dwords(UInt32($0)) }) + Self.dwords(21)
                : Self.dwords(1, 21)
        case (0x1008, 100) where paginateCardFixture:
            await withCheckedContinuation { heldCardPage = $0 }
            code = 0x2009
        case (0x1008, 101...139) where paginateCardFixture:
            code = 0x2009
        case (0x1008, 21):
            data = Self.dwords(0x10001) + Self.words(0x300d, 0) + Self.dwords(cardVideoSize)
                + Self.words(0) + Self.dwords(0, 0, 0, 1920, 1080, 0, 0, 0, 0) + Self.words(0)
            for field in ["CARD.MOV", "20261129T120000"] {
                data.append(UInt8(field.utf16.count + 1))
                for unit in field.utf16 { PTPCodec.append(unit, to: &data) }
                PTPCodec.append(UInt16(0), to: &data)
            }
        case (0x101b, 21):
            if holdCardRead { await withCheckedContinuation { heldCardRead = $0 } }
            data = Data(repeating: 0x2a, count: Int(parameters[2]))
        case (0x9706, _):
            if recordingFrameNotBefore != nil, !recordingBufferReady { code = 0x2015 }
            else if flowWaitResponses.isEmpty { data = menu && !fixedMenuSize ? menuFrame : regularFrame }
            else { code = flowWaitResponses.removeFirst() }
        case (0x9705, 0x800500f1) where recordingFrameNotBefore != nil && liveViewCleanup != true:
            code = 0x201d
        case (0x9705, 0x800500f0):
            if recordingFrameNotBefore != nil &&
               requests.suffix(4).map(\.parameters) == [[0x0d000011], [0x800500f1], [0x0d000010], [0x800500f0]] {
                recordingBufferRestarted = true
            }
            code = monitorOnResponse
        case (0x9416, 0x03010011): code = focusDriveResponse
        case (0x9416, 0x030000d1): code = videoMagnifyResponse
        case (0x9414, 0x0d800012):
            data = try PTPCodec.tlv(tag: selector, value: Self.words(2, 8)
                + Self.words(480, 640, 10, 30) + Self.words(960, 1280, 20, 30))
        case (0x9414, 0x0d800011):
            data = try PTPCodec.tlv(tag: selector, value: activeQuality)
        case (0x9415, 0x0d800011):
            activeQuality = try checkedValue(outData, tag: selector)
        case (0x9414, 0x12000010):
            data = try PTPCodec.tlv(tag: 0x12000012, value: Self.dwords(7500))
                + PTPCodec.tlv(tag: 0x12000013, value: Self.words(0))
                + PTPCodec.tlv(tag: 0x12000014, value: Self.dwords(UInt32.max))
        case (0x9414, 0x12010040):
            data = try PTPCodec.tlv(tag: 0x12010041, value: Self.words(17))
        case (0x9414, 0x16000010):
            data = try PTPCodec.tlv(tag: 0x16000011, value: Self.words(0, 0, 83, 0))
        case (0x9402, 0x02000020):
            data = try PTPCodec.tlv(tag: 0x02000021, value: Self.dwords(iso))
        case (0x9403, 0x02000021):
            iso = try PTPCodec.uint32(checkedValue(outData, tag: selector), at: 0)
        case (0x9108, 0x02000020):
            data = Self.capability(root: selector, entries: [(0x02000021, 4, iso, [100, 200])])
        case (0x9408, 0x06000010):
            data = try PTPCodec.tlv(tag: 0x06000013, value: Self.words(quality))
                + PTPCodec.tlv(tag: 0x06000014, value: Self.words(kind))
                + PTPCodec.tlv(tag: 0x0600001a, value: Self.words(2, 24, 0)
                    + Self.formatEntry(1, rate: 2997) + Self.formatEntry(2, rate: 5994))
        case (0x9108, 0x06000010):
            data = Self.capability(root: selector,
                entries: [(0x06000013, 2, UInt32(quality), [1, 2]), (0x06000014, 2, UInt32(kind), [2, 3])])
        case (0x9408, 0x06000030): data = try PTPCodec.tlv(tag: 0x06000031, value: Self.dwords(filter))
        case (0x9108, 0x06000030):
            data = Self.capability(root: selector, entries: [(0x06000031, 4, filter, [2997, UInt32.max])])
        case (0x9409, 0x06000013): quality = try PTPCodec.uint16(checkedValue(outData, tag: selector), at: 0)
        case (0x9409, 0x06000014): kind = try PTPCodec.uint16(checkedValue(outData, tag: selector), at: 0)
        case (0x9409, 0x06000031): filter = try PTPCodec.uint32(checkedValue(outData, tag: selector), at: 0)
        case (0x9416, 0x09000021): menu = true; code = menuOpenResponse
        case (0x9416, 0x09000022): menu = false; code = menuCloseResponse
        case (0x9416, 0x030000d6), (0x9416, 0x03000054), (0x9416, 0x030000d5):
            code = opticalEndResponses[selector] ?? 0x2001
        default: break
        }
        if opcode == 0x9409, code == 0x2001, !recordingSwitchWaits.isEmpty {
            recordingFrameNotBefore = time + recordingSwitchWaits.removeFirst()
            recordingBufferRestarted = false
        }
        let response = Self.dwords(UInt32(12 + replyParameters.count)) + Self.words(3, code) + Self.dwords(tid) + replyParameters
        return PTPTransportReply(inData: data, responseData: response)
    }

    func changeCameraMenu(open: Bool, iso: UInt32? = nil, quality: UInt16? = nil) {
        menu = open
        if let iso { self.iso = iso }
        if let quality { self.quality = quality }
    }

    private func checkedValue(_ data: Data?, tag: UInt32) throws -> Data {
        let row = try XCTUnwrap(VendorTLV.parseAll(data ?? Data()).first)
        XCTAssertEqual(row.tag, tag)
        return row.value
    }

    private func deviceInfo() -> Data {
        var bytes = Self.words(100) + Self.dwords(0x4da) + Self.words(100) + Data([0]) + Self.words(0)
        for _ in 0..<5 { bytes += Self.dwords(0) }
        for string in ["Panasonic", model, "1.8", "SYNTHETIC"] {
            let codeUnits = Array(string.utf16) + [0]
            bytes.append(UInt8(codeUnits.count))
            for unit in codeUnits { PTPCodec.append(unit, to: &bytes) }
        }
        return bytes
    }

    private static func formatEntry(_ id: UInt16, rate: UInt32) -> Data {
        words(id) + dwords(rate) + words(14, 0, 200, 0, 0, 0, 1, 1, 0)
    }

    private static func capability(root: UInt32, entries: [(UInt32, Int, UInt32, [UInt32])]) -> Data {
        var records = Data()
        for (tag, width, current, values) in entries {
            let encoded = values.reduce(into: Data()) { data, value in
                data += width == 4 ? dwords(value) : words(UInt16(value))
            }
            var item = dwords(0, UInt32(24 + width + 4 + encoded.count), 0, 0, 0, 0,
                              width == 4 ? 6 : 4, 2)
            item += width == 4 ? dwords(current) : words(UInt16(current))
            item += dwords(UInt32(values.count)) + encoded
            records += dwords(tag, 20, 20, 0, 0, 1, UInt32(item.count)) + item
        }
        return dwords(root, 20, 20, 0, 0, UInt32(entries.count), UInt32(records.count)) + records
    }

    private static func liveFrame(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let audio = try PTPCodec.tlv(tag: 0x17000006, value: words(6, 8, 9, 11))
        let offset = UInt32(32 + audio.count)
        return try PTPCodec.tlv(tag: 0x17000001, value: dwords(0, offset))
            + PTPCodec.tlv(tag: 0x17000002, value: dwords(0, UInt32(jpeg.length + 12)))
            + audio + Data(referencing: jpeg)
    }

    private static func words(_ values: UInt16...) -> Data {
        values.reduce(into: Data()) { PTPCodec.append($1, to: &$0) }
    }

    private static func dwords(_ values: UInt32...) -> Data {
        values.reduce(into: Data()) { PTPCodec.append($1, to: &$0) }
    }
}
