import AppKit
import CoreImage
import GH7MacControlKit
import ImageIO
import Metal
import SwiftUI

@MainActor enum ControlShowcase {
    static func run(output: URL) async throws {
        if output.lastPathComponent == "stage41-glass" {
            try await runStage41(output: output)
            return
        }
        if output.lastPathComponent == "stage40-demo" {
            try await runStage40Demo(output: output)
            return
        }
        if output.lastPathComponent == "stage39-ai" {
            try await runStage39(output: output)
            return
        }
        if output.lastPathComponent == "stage38-ui" {
            try await runStage38(output: output)
            return
        }
        if output.lastPathComponent == "stage37-ui" {
            try await runStage37(output: output)
            return
        }
        if output.lastPathComponent == "stage34-lumix-control" {
            try await runStage34LumixControl(output: output)
            return
        }
        if ["stage36-ai", "stage36-1-ai", "stage36-2-ai"].contains(output.lastPathComponent) {
            try await runStage36AI(output: output)
            return
        }
        if output.lastPathComponent == "stage35-ai" {
            try await runStage35AI(output: output)
            return
        }
        if output.lastPathComponent == "stage31-card" {
            try await runStage31Card(output: output)
            return
        }
        if output.lastPathComponent == "stage305-focus" {
            try await runStage305Focus(output: output)
            return
        }
        if output.lastPathComponent == "stage304-focus" {
            try await runStage304Focus(output: output)
            return
        }
        if ["stage301-focus", "stage302-focus", "stage303-focus"].contains(output.lastPathComponent) {
            try await runStage303Focus(output: output)
            return
        }
        if output.lastPathComponent == "stage30-focus" {
            try await runStage30Focus(output: output)
            return
        }
        if output.lastPathComponent == "24-feather-menu" {
            try await runStage24Menu(output: output)
            return
        }
        if output.lastPathComponent == "23-flow-layout" {
            try await runStage23Layout(output: output)
            return
        }
        if output.lastPathComponent == "17bp-mac" {
            try await runStage17BPMac(output: output)
            return
        }
        if output.lastPathComponent == "17b-mac" {
            try await runStage17BMac(output: output)
            return
        }
        if output.lastPathComponent == "17ap-mac" {
            try await runStage17APMac(output: output)
            return
        }
        if output.lastPathComponent == "17ar-mac" {
            try await runStage17ARMac(output: output)
            return
        }
        if output.lastPathComponent == "17a-mac-v3" {
            try await runStage17AMac(output: output)
            return
        }
        if output.lastPathComponent == "16c-showcase" {
            try await runStage16C(output: output)
            return
        }
        if output.lastPathComponent == "16b-showcase" {
            try await runStage16B(output: output)
            return
        }
        if output.lastPathComponent == "16-showcase" {
            try await runStage16(output: output)
            return
        }
        if output.lastPathComponent == "15d-showcase" {
            try await runStage15D(output: output)
            return
        }
        if output.lastPathComponent == "15c-showcase" {
            try await runStage15C(output: output)
            return
        }
        if output.lastPathComponent == "15b-showcase" {
            try await runStage15B(output: output)
            return
        }
        if output.lastPathComponent == "14-showcase" {
            try await runStage14(output: output)
            return
        }
        if output.lastPathComponent == "13b-showcase" {
            try await runStage13B(output: output)
            return
        }
        if output.lastPathComponent == "12b-showcase" {
            try await runStage12B(output: output)
            return
        }
        if output.lastPathComponent == "11b-showcase" {
            try await runStage11B(output: output)
            return
        }
        if output.lastPathComponent == "10a-showcase" {
            try await runStage10A(output: output)
            return
        }
        if output.lastPathComponent == "10b-showcase" {
            try await runStage10B(output: output)
            return
        }
        let session = GH7MacControlSession()
        let sample = try loadSample()
        guard let frame = sample.frame,
              let histogram = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(frame) }).value,
              let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let functions = try device.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard Set(["menuGenie", "focusPeaking", "menuGenieSnapshot", "focusPeakingSnapshot"]).isSubset(of: functions) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var iris = sample
        iris.body.batteryPercent = 82
        iris.parameters[.aperture] = 56
        var wb = sample
        wb.body.batteryPercent = 18
        var center = sample
        center.body.batteryPercent = 82
        let irisView = ControlView(session: session, offline: true, showcase: iris,
            initialState: CinemaInteraction(panel: .dial(.iris)), opticalShowcase: .init(histogram: histogram, histogramExpanded: true))
        let wbView = ControlView(session: session, offline: true, showcase: wb,
            initialState: CinemaInteraction(panel: .dial(.whiteBalance)), opticalShowcase: .init(histogram: histogram))
        let midView = ControlView(session: session, offline: true, showcase: center,
            opticalShowcase: .init(histogram: histogram, islandProgress: 0.58))
        let captures = [
            ("01-curved-iris-barrel-battery.png", irisView),
            ("02-curved-wb-kelvin-streamlined.png", wbView),
            ("03-dynamic-island-morph-mid.png", midView)
        ]
        var screenshots: [(String, Data)] = []
        for (name, view) in captures { screenshots.append((name, try await render(view))) }
        let counters = GH7MacControlSession.offlineCounters
        guard counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0, session.canExit, session.logURL == nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in screenshots {
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "transportInstances": counters.transportInstances,
            "deviceBrowsers": GH7MacControlSession.offlineBrowserInstances, "hardwareRequests": counters.hardwareRequests,
            "fixture": "M4-R1 / 45B499CB-5141-4FE0-82D1-A1AF1C277E51",
            "screenshots": screenshots.map { $0.0 }, "shaderFunctions": functions,
            "batteryExamples": [82, 18], "islandProgress": 0.58
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func openGateSample(_ fixture: RecordingShowcaseFixture, highlight: Bool = false) throws -> ControlDisplay {
        var openGate = try loadSample()
        guard let seed = openGate.frame,
              let canvas = CGContext(data: nil, width: 1280, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        // Stage a 4:3 offline monitor without distorting the fixture.
        let scale = max(1280.0 / Double(seed.width), 960.0 / Double(seed.height))
        let width = Double(seed.width) * scale
        let height = Double(seed.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(seed, in: CGRect(x: (1280 - width) / 2, y: (960 - height) / 2, width: width, height: height))
        if highlight, let space = CGColorSpace(name: CGColorSpace.sRGB),
           let light = CGGradient(colorsSpace: space, colors: [
               CGColor(red: 1, green: 1, blue: 1, alpha: 1),
               CGColor(red: 0.9, green: 0.94, blue: 1, alpha: 0.48),
               CGColor(red: 0.9, green: 0.94, blue: 1, alpha: 0)
           ] as CFArray, locations: [0, 0.48, 1]) {
            let center = CGPoint(x: 1026, y: 752)
            canvas.drawRadialGradient(light, startCenter: center, startRadius: 33,
                                      endCenter: center, endRadius: 215, options: [.drawsBeforeStartLocation])
        }
        guard let frame = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        openGate.frame = frame
        openGate.fps = 30.01
        openGate.previewRTTMilliseconds = 25.18
        let jpeg = NSMutableData()
        if let encoder = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(encoder, frame, nil)
            if CGImageDestinationFinalize(encoder) { openGate.previewJPEGBytes = jpeg.length }
        }
        openGate.body.batteryPercent = 82
        openGate.body.remainingRaw = 4_963
        openGate.recordingCatalog = try fixture.catalog("3", selecting: 474)
        openGate.recordingFormat = openGate.recordingCatalog?.current?.recordingFormat
        guard openGate.recordingFormat?.aspectBadge == "4:3",
              openGate.recordingFormat?.isHLG == true else { throw CocoaError(.fileReadCorruptFile) }
        return openGate
    }

    private static func runStage16(output: URL) async throws {
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        let session = GH7MacControlSession()
        let openGate = try openGateSample(fixture, highlight: true)
        guard let frame = openGate.frame,
              let waveform = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(frame) }).value,
              waveform.waveformClipped, waveform.waveformImage() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [
            GH7WirelessPeer(name: "iPhone", kind: .iphone, state: .connected, permission: .master),
            GH7WirelessPeer(name: "iPad", kind: .ipad, state: .connected, permission: .monitor),
            GH7WirelessPeer(name: "Mac", kind: .mac)
        ])
        let receiver = WirelessCapsuleShowcase(transmitter: false, peers: [
            GH7WirelessPeer(name: "MacBook · GH7", kind: .mac)
        ])
        let images: [(String, Data)] = [
            ("01-wfm-retina-expanded.png", try await render(ControlView(session: session, offline: true,
                showcase: openGate, opticalShowcase: OpticalShowcase(histogram: waveform, histogramExpanded: true)))),
            ("02-wireless-v5-transmitter.png", try await render(ControlView(session: session, offline: true,
                showcase: openGate, opticalShowcase: OpticalShowcase(histogram: waveform), wirelessShowcase: host))),
            ("03-wireless-v5-receiver.png", try await render(ControlView(session: session, offline: true,
                wirelessShowcase: receiver)))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "16", metadata: [
            "previewFixtureSize": [frame.width, frame.height],
            "waveformSize": [CinemaHistogram.waveformColumns, CinemaHistogram.waveformLevels],
            "waveformClipped": waveform.waveformClipped
        ])
    }

    private static func runStage24Menu(output: URL) async throws {
        let session = GH7MacControlSession()
        let backdrop = try loadSample()
        let url = try resource("request-8-declared-image", type: "jpg")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let legacy = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.interpolationQuality = .high
        context.draw(legacy, in: CGRect(x: 0, y: 0, width: 640, height: 480))
        guard let picture = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }

        var menu = backdrop
        menu.menu = true
        menu.usbMode = .flow
        menu.frame = picture
        let capture = try await render(ControlView(session: session, offline: true, showcase: menu,
            menuShowcase: .init(image: picture, bakedWidth: nil, backdrop: backdrop.frame)))
        try writeWirelessShowcase([("01-flow-640x480-feathered.png", capture)], output: output,
            session: session, stage: "24-feather-menu", metadata: [
                "menuFrameWidth": 640, "menuFrameHeight": 480,
                "fixture": "已保存的旧菜单 JPEG 经缩放，用于验证非 960×640 布局"
            ])
    }

    private static func runStage23Layout(output: URL) async throws {
        let session = GH7MacControlSession()
        let (sample, waveform) = try await stage17Preview()
        var display = sample
        display.usbMode = .flow
        display.audioLevel = GH7AudioLevel(leftLevel: 2, rightLevel: 1, leftPeak: 8, rightPeak: 6,
                                           leftDB: -22, rightDB: -26, scale: 25)
        let audio = ControlView(session: session, offline: true, showcase: display,
            opticalShowcase: .init(histogram: waveform, histogramExpanded: true), initialLinkMode: false)
        let link = ControlView(session: session, offline: true, showcase: display,
            opticalShowcase: .init(histogram: waveform), initialLinkMode: true)
        let minimum = NSSize(width: CinemaMonitorWidth.minimumWindow, height: 590)
        let regular = NSSize(width: CinemaMonitorWidth.defaultWindow, height: 840)
        let captures = [
            ("01-minimum-audio.png", try await render(audio, size: minimum)),
            ("02-default-link.png", try await render(link, size: regular))
        ]
        try writeWirelessShowcase(captures, output: output, session: session, stage: "23-flow-layout",
            additionalShaders: ["waveformAccumulate", "waveformResolve"],
            metadata: ["minimumWidth": minimum.width, "defaultWidth": regular.width, "audioFixture": "-22 dB"])
    }

    private static func runStage17BPMac(output: URL) async throws {
        let session = GH7MacControlSession()
        let peers = [GH7WirelessPeer(name: "iPad Pro", kind: .ipad, cameraModel: "DC-GH7")]
        let discovery = WirelessCapsuleShowcase(transmitter: false, peers: peers)
        let usbPresent = false
        let png = try await render(ControlView(session: session, offline: true,
            wirelessShowcase: discovery, standbyUSBShowcase: usbPresent))
        let rows = CinemaStandbyConnection.rows(usbPresent: usbPresent, peers: peers)
        try writeWirelessShowcase([("01-mac-standby-wifi-only.png", png)], output: output,
            session: session, stage: "17B-P-Mac", additionalShaders: ["waveformAccumulate", "waveformResolve"],
            metadata: ["standbyRows": rows.map(\.transport.rawValue), "standbyUSBPresent": usbPresent])
    }

    private static func runStage17BMac(output: URL) async throws {
        let session = GH7MacControlSession()
        let (preview, waveform) = try await stage17Preview()
        let target = CinemaGateFormat(aspectRatio: 4.0 / 3, title: "OPEN GATE · MOV",
            primary: "5.8K · 4:3 · 29.97p", secondary: "4:2:0 10-bit LongGOP · 200 Mbps", isProRes: false)
        let gate = CinemaGateShowcase(fromAspect: 16.0 / 9, to: target, elapsed: 0.075)
        guard let frame = gate.frame(), frame.calibrationOpacity > 0.05, frame.plaqueOpacity > 0.1 else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [], expanded: false, transmitting: false)
        let png = try await render(ControlView(session: session, offline: true, showcase: preview,
            opticalShowcase: OpticalShowcase(histogram: waveform), gateShowcase: gate, wirelessShowcase: host))
        try writeWirelessShowcase([("01-mac-fluid-gate-and-link-dock.png", png)], output: output, session: session,
            stage: "17B-Mac", additionalShaders: ["waveformAccumulate", "waveformResolve"], metadata: [
                "dockCardHeight": CinemaDockStyle.compact.height,
                "linkCardResolution": CinemaLinkTransport.resolution(for: preview.frame?.height),
                "linkCardMode": "LINK", "gateEdgeLight": frame.calibrationOpacity,
                "gateAspectVelocity": frame.aspectVelocity, "waveformBackend": waveform.backend.rawValue
            ])
    }

    private static func runStage17APMac(output: URL) async throws {
        let session = GH7MacControlSession()
        let (display, waveform) = try await stage17Preview()
        var preview = display
        let fixture = Data([0x06, 0x00, 0x00, 0x17, 0x08, 0x00, 0x00, 0x00, 17, 0, 14, 0, 22, 0, 19, 0])
        let inspection = GH7LiveViewAudioParser.inspect(rawPayload: fixture)
        guard inspection.audio != nil, inspection.tags == [0x17000006] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        preview.audioLevel = inspection.audio
        preview.liveViewTLVTags = inspection.tags
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [
            GH7WirelessPeer(name: "iPad Pro", kind: .ipad, state: .connected, permission: .master)
        ])
        let png = try await render(ControlView(session: session, offline: true, showcase: preview,
            opticalShowcase: OpticalShowcase(histogram: waveform), wirelessShowcase: host, initialLinkMode: false))
        try writeWirelessShowcase([("01-mac-audio-dock-and-capsule.png", png)], output: output, session: session,
            stage: "17A-P-Mac", additionalShaders: ["waveformAccumulate", "waveformResolve"], metadata: [
                "dockCardHeight": CinemaDockStyle.compact.height,
                "linkCardResolution": CinemaLinkTransport.resolution(for: preview.frame?.height),
                "audioFixture": "SYNTHETIC_0x17000006_TLV",
                "audioTag": "0x17000006",
                "waveformBackend": waveform.backend.rawValue
            ])
    }

    private static func runStage17ARMac(output: URL) async throws {
        let session = GH7MacControlSession()
        let (preview, waveform) = try await stage17Preview()
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [], expanded: false, transmitting: false)
        let png = try await render(ControlView(session: session, offline: true,
            showcase: preview, opticalShowcase: OpticalShowcase(histogram: waveform), wirelessShowcase: host,
            initialLinkMode: true))
        try writeWirelessShowcase([("01-mac-unified-dock.png", png)], output: output, session: session,
            stage: "17A-R-Mac", additionalShaders: ["waveformAccumulate", "waveformResolve"], metadata: [
                "dockCardHeight": CinemaDockStyle.compact.height,
                "linkCardResolution": CinemaLinkTransport.resolution(for: preview.frame?.height),
                "linkCardLatency": CinemaLinkTransport.latency(for: preview.previewRTTMilliseconds),
                "waveformSize": [CinemaHistogram.waveformColumns, CinemaHistogram.waveformLevels],
                "waveformBackend": waveform.backend.rawValue
            ])
    }

    private static func runStage17AMac(output: URL) async throws {
        let session = GH7MacControlSession()
        let (preview, waveform) = try await stage17Preview()
        let discovery = WirelessCapsuleShowcase(transmitter: false, peers: [
            GH7WirelessPeer(name: "MacBook", cameraModel: "DC-GH7")
        ])
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [], expanded: false, transmitting: false)
        let images: [(String, Data)] = [
            ("01-mac-unified-connect.png", try await render(ControlView(session: session, offline: true,
                wirelessShowcase: discovery, standbyUSBShowcase: true))),
            ("02-mac-minimal-link-card.png", try await render(ControlView(session: session, offline: true,
                showcase: preview, opticalShowcase: OpticalShowcase(histogram: waveform), wirelessShowcase: host,
                initialLinkMode: true)))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "17A-Mac-V3",
            additionalShaders: ["waveformAccumulate", "waveformResolve"], metadata: [
                "linkCardResolution": CinemaLinkTransport.resolution(for: preview.frame?.height),
                "linkCardLatency": CinemaLinkTransport.latency(for: preview.previewRTTMilliseconds),
                "heroAnchors": CinemaConnectionHero.allCases.map(\.rawValue),
                "waveformSize": [CinemaHistogram.waveformColumns, CinemaHistogram.waveformLevels],
                "waveformBackend": waveform.backend.rawValue
            ])
    }

    private static func stage17Preview() async throws -> (ControlDisplay, CinemaHistogram) {
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        var preview = try loadSample()
        guard let seed = preview.frame,
              let canvas = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let scale = max(1280.0 / Double(seed.width), 720.0 / Double(seed.height))
        let width = Double(seed.width) * scale
        let height = Double(seed.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(seed, in: CGRect(x: (1280 - width) / 2, y: (720 - height) / 2, width: width, height: height))
        guard let frame = canvas.makeImage(),
              let waveform = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(frame) }).value,
              waveform.backend == .metal else {
            throw CocoaError(.featureUnsupported)
        }
        preview.frame = frame
        preview.previewRTTMilliseconds = 25
        preview.body.batteryPercent = 82
        preview.recordingCatalog = try fixture.catalog("3", selecting: 228)
        preview.recordingFormat = preview.recordingCatalog?.current?.recordingFormat
        return (preview, waveform)
    }

    private static func runStage16C(output: URL) async throws {
        let session = GH7MacControlSession()
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        let preview = try openGateSample(fixture, highlight: true)
        guard let frame = preview.frame else { throw CocoaError(.fileReadCorruptFile) }
        let (waveform, maxDelta, median, p95) = try await Task.detached(priority: .userInitiated) {
            try validateWaveform(on: frame)
        }.value
        let images: [(String, Data)] = [
            ("01-davinci-wfm-expanded.png", try await render(ControlView(session: session, offline: true,
                showcase: preview, opticalShowcase: OpticalShowcase(histogram: waveform, histogramExpanded: true)))),
            ("02-standby-clean-symmetry.png", try await render(ControlView(session: session, offline: true))),
            ("03-hud-disconnect-menu.png", try await render(ControlView(session: session, offline: true,
                showcase: preview, opticalShowcase: OpticalShowcase(histogram: waveform), showHUDCameraMenu: true)))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "16C",
            additionalShaders: ["waveformAccumulate", "waveformResolve"], metadata: [
                "previewFixtureSize": [frame.width, frame.height],
                "waveformSize": [CinemaHistogram.waveformColumns, CinemaHistogram.waveformLevels],
                "expandedScopePoints": [430, 154], "waveformBackend": waveform.backend.rawValue,
                "matchedCPUSpatialLuma": true, "maximumCPUIntensityDelta": maxDelta, "measuredFixtureFrames": 30,
                "waveformMedianMilliseconds": median, "waveformP95Milliseconds": p95
            ])
    }

    private nonisolated static func validateWaveform(on frame: CGImage) throws -> (CinemaHistogram, Int, Double, Double) {
        guard let waveform = CinemaHistogram.measure(frame), waveform.backend == .metal,
              let cpu = CinemaHistogram.measure(frame, preferMetal: false), cpu.backend == .cpu,
              waveform.luminance == cpu.luminance, waveform.waveformClipped == cpu.waveformClipped,
              waveform.waveformLuma.count == cpu.waveformLuma.count,
              waveform.waveformClipped, waveform.waveformImage() != nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let maxDelta = zip(waveform.waveformLuma, cpu.waveformLuma).reduce(0) { current, pair in
            max(current, abs(Int(pair.0) - Int(pair.1)))
        }
        guard maxDelta <= 1 else { throw CocoaError(.validationMissingMandatoryProperty) }
        let clock = ProcessInfo.processInfo
        var elapsed: [Double] = []
        for _ in 0..<30 {
            let start = clock.systemUptime
            guard CinemaHistogram.measure(frame)?.backend == .metal else {
                throw CocoaError(.featureUnsupported)
            }
            elapsed.append((clock.systemUptime - start) * 1000)
        }
        elapsed.sort()
        return (waveform, maxDelta, (elapsed[14] + elapsed[15]) / 2, elapsed[28])
    }

    private static func runStage16B(output: URL) async throws {
        let session = GH7MacControlSession()
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        var bright = try loadSample()
        guard let seed = bright.frame, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let light = CGGradient(colorsSpace: space, colors: [
                  CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                  CGColor(red: 0.95, green: 0.97, blue: 1, alpha: 0.93),
                  CGColor(red: 0.95, green: 0.97, blue: 1, alpha: 0)
              ] as CFArray, locations: [0, 0.32, 1]) else {
            throw CocoaError(.featureUnsupported)
        }
        let scale = max(1280.0 / Double(seed.width), 720.0 / Double(seed.height))
        let width = Double(seed.width) * scale
        let height = Double(seed.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(seed, in: CGRect(x: (1280 - width) / 2, y: (720 - height) / 2, width: width, height: height))
        canvas.drawLinearGradient(light, start: .zero, end: CGPoint(x: 470, y: 0), options: [])
        guard let frame = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        bright.frame = frame
        bright.recordingCatalog = try fixture.catalog("3", selecting: 228)
        bright.recordingFormat = bright.recordingCatalog?.current?.recordingFormat
        bright.previewRTTMilliseconds = 25.18
        let histogram = await Task.detached(priority: .utility) { CinemaHistogram.measure(frame) }.value
        let host = WirelessCapsuleShowcase(transmitter: true, peers: [], expanded: false, transmitting: false)
        let receiver = WirelessCapsuleShowcase(transmitter: false, peers: [
            GH7WirelessPeer(name: "MacBook · GH7", kind: .mac)
        ])
        let images: [(String, Data)] = [
            ("01-16x9-bright-edge-frame.png", try await render(ControlView(session: session, offline: true,
                showcase: bright, opticalShowcase: OpticalShowcase(histogram: histogram), wirelessShowcase: host))),
            ("02-receiver-centered-capsule.png", try await render(ControlView(session: session, offline: true,
                wirelessShowcase: receiver)))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "16B", metadata: [
            "previewFixtureSize": [frame.width, frame.height], "leftFramePoints": WirelessCapsuleView.railWidth
        ])
    }

    private static func writeWirelessShowcase(_ images: [(String, Data)], output: URL,
                                             session: GH7MacControlSession, stage: String,
                                             additionalShaders: Set<String> = [], metadata: [String: Any]) throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        let network = GH7WirelessHub.offlineCounters
        let standbyUSBScans = MacStandbyUSBProbe.scans
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, standbyUSBScans == 0, session.canExit,
              network.listenerStarts == 0, network.browserStarts == 0, network.connectionStarts == 0,
              Self.existingShaders.union(additionalShaders).isSubset(of: shaders) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in images { try png.write(to: output.appendingPathComponent(name), options: .atomic) }
        var report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": stage, "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests + standbyUSBScans,
            "standbyUSBScans": standbyUSBScans, "shaderFunctions": shaders,
            "networkListeners": network.listenerStarts, "networkBrowsers": network.browserStarts,
            "networkConnections": network.connectionStarts, "wirelessFixture": "SIMULATED_OFFLINE_PEERS",
            "screenshots": images.map { $0.0 }
        ]
        report.merge(metadata) { existing, _ in existing }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage15D(output: URL) async throws {
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        let session = GH7MacControlSession()
        let openGate = try openGateSample(fixture, highlight: true)
        guard let frame = openGate.frame, let gpu = MTLCreateSystemDefaultDevice(),
              let waveform = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(frame) }).value,
              waveform.waveformClipped, waveform.waveformImage() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let images: [(String, Data)] = [
            ("01-wfm-collapsed.png", try await render(ControlView(session: session, offline: true,
                showcase: openGate, opticalShowcase: OpticalShowcase(histogram: waveform)))),
            ("02-wfm-expanded.png", try await render(ControlView(session: session, offline: true,
                showcase: openGate, opticalShowcase: OpticalShowcase(histogram: waveform, histogramExpanded: true))))
        ]
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, session.canExit,
              existingShaders.isSubset(of: shaders) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in images { try png.write(to: output.appendingPathComponent(name), options: .atomic) }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "15D", "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests, "shaderFunctions": shaders,
            "previewFixtureSize": [frame.width, frame.height],
            "waveformSize": [CinemaHistogram.waveformColumns, CinemaHistogram.waveformLevels],
            "waveformClipped": waveform.waveformClipped,
            "fixture": "Simulated 4:3 preview from M4-R1 with a staged clipping highlight and captured 15A-R recording metadata",
            "screenshots": images.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage15C(output: URL) async throws {
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        let session = GH7MacControlSession()
        let openGate = try openGateSample(fixture)
        guard let frame = openGate.frame, let gpu = MTLCreateSystemDefaultDevice() else {
            throw CocoaError(.featureUnsupported)
        }

        var proRes = openGate
        proRes.recordingCatalog = try fixture.catalog("6")
        proRes.recordingFormat = proRes.recordingCatalog?.current?.recordingFormat
        guard let destination = ControlView.recordingGateFormat(for: proRes), destination.isProRes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let midpoint = CinemaGateShowcase(fromAspect: 4.0 / 3, to: destination, elapsed: 0.34)
        let histogram = await Task.detached(priority: .utility) { CinemaHistogram.measure(frame) }.value
        let optics = OpticalShowcase(histogram: histogram)
        let images: [(String, Data)] = [
            ("01-opengate-zero-overlap.png", try await render(ControlView(session: session, offline: true,
                showcase: openGate, opticalShowcase: optics))),
            ("02-gate-morph-midframe.png", try await render(ControlView(session: session, offline: true,
                showcase: proRes, opticalShowcase: optics, gateShowcase: midpoint)))
        ]
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, session.canExit,
              existingShaders.isSubset(of: shaders) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in images { try png.write(to: output.appendingPathComponent(name), options: .atomic) }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "15C", "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests, "shaderFunctions": shaders,
            "captureLogSHA256": fixture.captureLogSHA256, "previewFixtureSize": [1280, 960],
            "fixture": "Simulated 4:3 preview from M4-R1 and captured 15A-R recording format metadata",
            "gateSampleSeconds": midpoint.elapsed, "screenshots": images.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage15B(output: URL) async throws {
        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        let session = GH7MacControlSession()
        var mov = try loadSample()
        guard let seed = mov.frame, let gpu = MTLCreateSystemDefaultDevice(),
              let canvas = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        canvas.interpolationQuality = .high
        canvas.draw(seed, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        guard let frame = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        mov.frame = frame
        mov.fps = 30.01
        mov.previewRTTMilliseconds = 25.18
        mov.previewJPEGBytes = 377_362
        mov.body.batteryPercent = 82
        mov.body.remainingRaw = 6_660
        mov.recordingCatalog = try fixture.catalog("3")
        mov.recordingFormat = mov.recordingCatalog?.current?.recordingFormat
        mov.recordingFilter = try GH7RecordingFormatParser.filter(
            status: RecordingShowcaseFixture.bytes(fixture.filterStatus),
            capability: RecordingShowcaseFixture.bytes(fixture.filterCapability))
        mov.canChangeRecordingFormat = true
        var proRes = mov
        let proResCatalog = try fixture.catalog("6")
        proRes.recordingCatalog = proResCatalog
        proRes.recordingFormat = proResCatalog.current?.recordingFormat
        // Only MOV's filter state was captured, so the ProRes demo uses its captured table alone.
        proRes.recordingFilter = nil
        guard mov.recordingCatalog?.entries.count == 14, proResCatalog.entries.count == 26,
              let rawHQ = proResCatalog.entries.first(where: { $0.bitrateMbps == 4242 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let selection = CinemaRecordingSelection(resolution: rawHQ.resolution, rateRaw: rawHQ.rateRaw)
        let histogram = await Task.detached(priority: .utility) { CinemaHistogram.measure(frame) }.value
        let optics = OpticalShowcase(histogram: histogram)
        let panel = CinemaInteraction(panel: .recordingFormat)
        let images: [(String, Data)] = [
            ("01-format-sheet-mov.png", try await render(ControlView(session: session, offline: true, showcase: mov,
                initialState: panel, opticalShowcase: optics))),
            ("02-format-sheet-prores.png", try await render(ControlView(session: session, offline: true, showcase: proRes,
                initialState: panel, opticalShowcase: optics, initialRecordingSelection: selection))),
            ("03-bm-live-view-regression.png", try await render(ControlView(session: session, offline: true, showcase: mov,
                opticalShowcase: optics)))
        ]
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, session.canExit,
              existingShaders.isSubset(of: shaders) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in images { try png.write(to: output.appendingPathComponent(name), options: .atomic) }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "15B", "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests, "shaderFunctions": shaders,
            "captureLogSHA256": fixture.captureLogSHA256, "recordingCatalogSizes": ["MOV": 14, "ProRes": 26],
            "fixture": "15A-R recorded capability and config bytes, simulated viewfinder using M4-R1",
            "screenshots": images.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage14(output: URL) async throws {
        let session = GH7MacControlSession()
        var sample = try loadSample()
        guard let gpu = MTLCreateSystemDefaultDevice(),
              let seed = sample.frame,
              let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.featureUnsupported)
        }
        context.interpolationQuality = .high
        context.draw(seed, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        guard let frame = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        sample.frame = frame
        sample.fps = 30.01
        sample.previewRTTMilliseconds = 25.18
        sample.previewJPEGBytes = 377_362
        sample.body.batteryPercent = 82
        sample.body.remainingRaw = 6_660
        sample.parameters[.iso] = 640
        sample.parameters[.aperture] = 28
        sample.parameters[.shutterAngle] = 18_000
        sample.parameters[.colorTemperature] = 5600
        sample.videoShutterMode = true
        // Minimal fixture reconstructed from the stage 12D parsed current-quality row, ID 228.
        let recording = Data([0x13,0,0,6,2,0,0,0,0xe4,0,
                              0x1a,0,0,6,30,0,0,0,1,0,24,0,0xe4,0,
                              0xe4,0,0xb5,0x0b,0,0x80,4,0,0x10,0x11,150,0,
                              0,0,1,0,0,0,1,0,1,0,1,0])
        sample.recordingFormat = try GH7RecordingFormatParser.parse(recording)
        guard sample.recordingFormat?.fpsLabel == "29.97" else { throw CocoaError(.fileReadCorruptFile) }
        sample.liveViewQualities = try GH7LiveViewQualityParser.list(Data([
            0x12,0,0x80,0x0d,28,0,0,0,3,0,8,0,
            0xe0,1,0x80,2,0x20,0,0x1e,0,0xd0,2,0xc0,3,0xfa,0,0x1e,0,0xc0,3,0,5,0xc2,1,0x1e,0
        ]))
        sample.currentLiveViewQuality = sample.liveViewQualities.last
        let histogram = await Task.detached(priority: .utility) { CinemaHistogram.measure(frame) }.value
        let summary = OpticalShowcase(histogram: histogram)
        var iris = sample
        iris.parameters[.aperture] = 56
        let stagedMedia = [21.0, 8.0, 14.0].enumerated().map { index, duration in
            CinemaProxyTake(id: UUID(), takeNumber: 3 - index, recordedAt: Date(timeIntervalSince1970: 0),
                duration: duration, fileURL: output.appendingPathComponent("simulated-proxy-\(index).mp4"),
                thumbnail: frame, starred: index == 0)
        }
        let screenshots: [(String, Data)] = [
            ("01-bm-live-view.png", try await render(ControlView(session: session, offline: true, showcase: sample,
                opticalShowcase: summary))),
            ("02-bm-barrel-iris.png", try await render(ControlView(session: session, offline: true, showcase: iris,
                initialState: CinemaInteraction(panel: .dial(.iris)), opticalShowcase: summary))),
            ("03-bm-media-room.png", try await render(ControlView(session: session, offline: true, showcase: sample,
                initialWorkspace: .media, mediaShowcaseTakes: stagedMedia))),
            ("04-bm-settings-stream.png", try await render(ControlView(session: session, offline: true, showcase: sample,
                initialWorkspace: .settings)))
        ]
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, session.canExit,
              existingShaders.isSubset(of: shaders) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, data) in screenshots { try data.write(to: output.appendingPathComponent(name), options: .atomic) }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "14", "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests, "shaderFunctions": shaders,
            "fixture": "12D selected recording row, 13A-R quality table and telemetry, simulated M4-R1 frame and proxy cards",
            "screenshots": screenshots.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage13B(output: URL) async throws {
        let session = GH7MacControlSession()
        var sample = try loadSample()
        // Byte-for-byte recommended TLV observed by the independent 13A-R probe.
        let list = Data([0x12, 0x00, 0x80, 0x0d, 0x1c, 0x00, 0x00, 0x00,
                         0x03, 0x00, 0x08, 0x00, 0xe0, 0x01, 0x80, 0x02, 0x20, 0x00, 0x1e, 0x00,
                         0xd0, 0x02, 0xc0, 0x03, 0xfa, 0x00, 0x1e, 0x00,
                         0xc0, 0x03, 0x00, 0x05, 0xc2, 0x01, 0x1e, 0x00])
        sample.liveViewQualities = try GH7LiveViewQualityParser.list(list)
        sample.currentLiveViewQuality = sample.liveViewQualities.last
        sample.body.batteryPercent = 82
        sample.fps = 30.01
        guard let seed = sample.frame,
              let canvas = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gpu = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        canvas.interpolationQuality = .high
        canvas.draw(seed, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        guard let frame = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        sample.frame = frame
        let shaders = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard existingShaders.isSubset(of: shaders) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let monitor = ControlView(session: session, offline: true, showcase: sample)
        let withPicker = monitor.overlay(alignment: .topLeading) {
            CinemaQualityChoices(choices: sample.liveViewQualities, current: sample.currentLiveViewQuality) { _ in }
                .padding(.leading, 192).padding(.top, 65)
        }
        let captures = [
            ("01-live-view-720p.png", try await render(monitor)),
            ("02-live-view-quality-picker.png", try await render(withPicker))
        ]
        let counts = GH7MacControlSession.offlineCounters
        let browsers = GH7MacControlSession.offlineBrowserInstances
        guard counts.transportInstances == 0, counts.hardwareRequests == 0, browsers == 0, session.canExit else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, image) in captures {
            try image.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "13B", "transportInstances": counts.transportInstances,
            "deviceBrowsers": browsers, "hardwareRequests": counts.hardwareRequests, "shaderFunctions": shaders,
            "fixture": "13A-R quality TLV and simulated 1280x720 frame from M4-R1",
            "screenshots": captures.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage11B(output: URL) async throws {
        let session = GH7MacControlSession()
        var sample = try loadSample()
        sample.body.batteryPercent = 82
        guard let frame = sample.frame,
              let histogram = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(frame) }).value,
              let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let functions = try device.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard Set(["menuGenie", "focusPeaking", "menuGenieSnapshot", "focusPeakingSnapshot"]).isSubset(of: functions) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let standby = ControlView(session: session, offline: true).environment(\.capturesStageHeroFrames, true)
        let monitor = ControlView(session: session, offline: true, showcase: sample,
                                  opticalShowcase: .init(histogram: nil))
            .environment(\.capturesStageHeroFrames, true)
        var start: [String: CGRect] = [:]
        var end: [String: CGRect] = [:]
        _ = try await render(standby.onPreferenceChange(StageHeroFrames.self) { frames in start.merge(frames) { _, new in new } })
        _ = try await render(monitor.onPreferenceChange(StageHeroFrames.self) { frames in end.merge(frames) { _, new in new } })
        let shared = ["heroConnectBattery", "heroRedOrb", "heroModelLabel"]
        guard shared.allSatisfy({ start[$0]?.isEmpty == false && end[$0]?.isEmpty == false }) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let capsuleProgress = 0.45
        let flight = CinemaConnectCapsuleFlight(progress: capsuleProgress, reducedMotion: false)
        let capsule = try await render(
            ZStack {
                Color.black
                monitor.opacity(0.32)
                standby.opacity(0.20)
                if let from = start["heroConnectBattery"], let to = end["heroConnectBattery"] {
                    let rect = flight.frame(from: from, to: to)
                    CinemaConnectCapsuleArtwork(progress: capsuleProgress, prompt: .connect, percent: sample.body.batteryPercent)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                if let from = start["heroRedOrb"], let to = end["heroRedOrb"] {
                    let rect = flight.frame(from: from, to: to, horizontalLift: 0, verticalLift: 72)
                    Circle().fill(CinemaColor.red)
                        .overlay(alignment: .topLeading) {
                            Circle().fill(.white.opacity(0.35)).frame(width: 4, height: 4).offset(x: 5, y: 5)
                        }
                        .shadow(color: CinemaColor.red.opacity(0.40), radius: 10)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
                if let from = start["heroModelLabel"], let to = end["heroModelLabel"] {
                    let rect = flight.frame(from: from, to: to, horizontalLift: 0, verticalLift: 0)
                    Text(verbatim: sample.detectedModel ?? "").font(.system(size: 17, weight: .semibold)).tracking(2.2)
                        .foregroundStyle(CinemaColor.ink.opacity(0.86))
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
            }
            .allowsHitTesting(false)
        )

        var spring = CinemaIslandSpring(expanded: false, raised: false)
        spring.retarget(expanded: true, raised: false, reduceMotion: false)
        var steps = 0
        repeat {
            spring.advance(by: CinemaIslandSpring.frameInterval)
            steps += 1
        } while steps < 120 && !(spring.frame.widthProgress >= 1.04 &&
                                 spring.frame.widthProgress > spring.frame.heightProgress + 0.04)
        let islandFrame = spring.frame
        guard islandFrame.widthProgress > 1, islandFrame.widthProgress > islandFrame.heightProgress else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let island = try await render(ControlView(session: session, offline: true, showcase: sample,
                                                opticalShowcase: .init(histogram: histogram, histogramExpanded: true,
                                                                       islandFrame: islandFrame)))
        let screenshots = [("01-capsule-to-battery-mid.png", capsule), ("02-dynamic-island-overshoot-mid.png", island)]
        let counters = GH7MacControlSession.offlineCounters
        guard counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0, session.canExit, session.logURL == nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in screenshots {
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let dimensions = CinemaIslandMorph(frame: islandFrame, reducedMotion: false)
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "transportInstances": counters.transportInstances,
            "deviceBrowsers": GH7MacControlSession.offlineBrowserInstances, "hardwareRequests": counters.hardwareRequests,
            "screenshots": screenshots.map { $0.0 }, "shaderFunctions": functions, "capsuleProgress": capsuleProgress,
            "islandWidthProgress": islandFrame.widthProgress, "islandHeightProgress": islandFrame.heightProgress,
            "islandWidth": dimensions.width, "islandHeight": dimensions.height,
            "islandElapsedSeconds": Double(steps) * CinemaIslandSpring.frameInterval
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage10B(output: URL) async throws {
        let session = GH7MacControlSession()
        let sample = try loadSample()
        guard let live = sample.frame,
              let histogram = await Task.detached(priority: .utility, operation: { CinemaHistogram.measure(live) }).value else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let library = try device.makeDefaultLibrary(bundle: .main)
        let functions = library.functionNames.sorted()
        guard functions.contains("menuGenie"), functions.contains("focusPeaking") else { throw CocoaError(.fileReadCorruptFile) }

        var irisSample = sample
        if let choices = sample.capabilities[.aperture]?.choices, !choices.isEmpty {
            irisSample.parameters[.aperture] = choices[choices.count * 2 / 3]
        }
        let irisState = CinemaInteraction(panel: .dial(.iris))
        let scope = OpticalShowcase(histogram: histogram, histogramExpanded: true)
        let iris = try await render(ControlView(session: session, offline: true, showcase: irisSample,
                                                initialState: irisState, opticalShowcase: scope))

        var recording = sample
        let start = Date(timeIntervalSince1970: 0)
        recording.recordingStart = start
        recording.fixedTime = start.addingTimeInterval(84)
        let tally = try await render(ControlView(session: session, offline: true, showcase: recording,
                                                 opticalShowcase: .init(histogram: histogram)))

        let peaked = try MenuGenieSnapshot.peaking(image: live, tint: PeakingColor.green.rgba)
        let wbState = CinemaInteraction(panel: .dial(.whiteBalance))
        let loupe = OpticalShowcase(histogram: histogram, peakedFrame: peaked, loupePoint: CGPoint(x: 845, y: 417))
        let wb = try await render(ControlView(session: session, offline: true, showcase: sample,
                                              initialState: wbState, opticalShowcase: loupe))
        let screenshots = [
            ("01-fused-optics-iris-scope.png", iris),
            ("02-laser-tally-recording.png", tally),
            ("03-peaking-loupe-wb.png", wb)
        ]
        let counters = GH7MacControlSession.offlineCounters
        guard counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0, session.phase == .disconnected, session.logURL == nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in screenshots {
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "transportInstances": counters.transportInstances,
            "hardwareRequests": counters.hardwareRequests,
            "fixture": "M4-R1 / 45B499CB-5141-4FE0-82D1-A1AF1C277E51",
            "screenshots": screenshots.map { $0.0 }, "shaderFunctions": functions,
            "histogramBins": CinemaHistogram.binCount, "loupeScale": CinemaOptics.loupeScale
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static func runStage10A(output: URL) async throws {

        let session = GH7MacControlSession()
        let sample = try loadSample()
        let menuURL = try resource("request-8-declared-image", type: "jpg")
        guard let source = CGImageSourceCreateWithURL(menuURL as CFURL, nil),
              let rawMenu = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let enhancer = MenuRetinaEnhancer()
        guard let retina = await enhancer.enhance(rawMenu),
              await enhancer.enhance(rawMenu) === retina else {
            throw CocoaError(.featureUnsupported)
        }

        var iso = CinemaInteraction()
        iso.panel = .dial(.iso)
        iso.guide = .thirds
        var outlet: CGPoint?
        let dial = try await render(
            ControlView(session: session, offline: true, showcase: sample, initialState: iso)
                .onPreferenceChange(MenuOutletPreference.self) { outlet = $0 ?? outlet }
        )
        let viewport = CGSize(width: windowSize.width - 130, height: windowSize.height - 56)
        guard let outlet, outlet.x > viewport.width,
              (0...viewport.height).contains(outlet.y),
              let rect = GH7TouchCoordinates.imageRect(in: viewport, image: CGSize(width: rawMenu.width, height: rawMenu.height)) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let width = max(viewport.width, outlet.x + 8)
        let warp = try MenuGenieSnapshot.render(menu: retina, viewport: CGSize(width: width, height: viewport.height),
                                                outlet: outlet, rect: rect, progress: CinemaGenie.midframe, scale: 2)
        var menu = sample
        menu.frame = rawMenu
        menu.menu = true
        let standby = try await render(ControlView(session: session, offline: true))
        let midway = try await render(ControlView(session: session, offline: true, showcase: menu,
                                                  menuShowcase: .init(image: warp, bakedWidth: width, backdrop: sample.frame)))
        let sharp = try await render(ControlView(session: session, offline: true, showcase: menu,
                                                 menuShowcase: .init(image: retina, bakedWidth: nil)))
        let screenshots = [
            ("01-lumix-standby-stage.png", standby),
            ("02-menu-genie-mid.png", midway),
            ("03-menu-retina-sharp.png", sharp),
            ("04-dial-active.png", dial)
        ]

        let counters = GH7MacControlSession.offlineCounters
        guard counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0, session.phase == .disconnected, session.logURL == nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, png) in screenshots {
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE",
            "transportInstances": counters.transportInstances,
            "hardwareRequests": counters.hardwareRequests,
            "fixture": "M4-R1 / 45B499CB-5141-4FE0-82D1-A1AF1C277E51",
            "menuFixture": "M4-C1 / 57895864-7807-4E1A-9071-8849E4F4635D / request-8",
            "screenshots": screenshots.map { $0.0 },
            "genieProgress": CinemaGenie.midframe,
            "menuAnchorY": outlet.y / viewport.height,
            "menuOutletX": outlet.x,
            "retinaWidth": retina.width,
            "retinaHeight": retina.height,
            "retinaCacheHits": await enhancer.cacheHits
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }

    private static let existingShaders: Set<String> = ["focusPeaking", "focusPeakingSnapshot", "menuGenie", "menuGenieSnapshot"]
    private static let windowSize = CGSize(width: 1_440, height: 840)

    private static func resource(_ name: String, type: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: type) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }

    static func demoFixture() throws -> CinemaDemo {
        let sample = try loadSample()
        let formats = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        guard let sourceFrame = sample.frame, let frame = CinemaDemo.previewFrame(sourceFrame) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let menuFrame = (try? resource("request-8-declared-image", type: "jpg")).flatMap {
            CGImageSourceCreateWithURL($0 as CFURL, nil)
        }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let source = CIImage(cgImage: frame)
        let light = CIFilter(name: "CIRadialGradient", parameters: [
            kCIInputCenterKey: CIVector(x: source.extent.width * 0.30, y: source.extent.height * 0.78),
            "inputRadius0": 12, "inputRadius1": source.extent.width * 0.58,
            "inputColor0": CIColor(red: 1, green: 0.88, blue: 0.72, alpha: 0.28),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        ])?.outputImage
        guard let light, let ghost = CIContext().createCGImage(light.composited(over: source), from: source.extent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try CinemaDemo(sample: sample, frame: frame, menuFrame: menuFrame, ghost: ghost, formats: formats)
    }

    private static func runStage41(output: URL) async throws {
        let session = GH7MacControlSession.demoSession()
        var demo = try demoFixture()
        demo.apply(.focusScrubPosition(1150))
        demo.apply(.focusSetBookmark(.a))
        demo.apply(.focusScrubPosition(2370))
        demo.apply(.focusSetBookmark(.b))
        demo.apply(.focusScrubPosition(1800))
        let focus = try await render(ControlView(session: session, offline: true,
            initialState: CinemaInteraction(panel: .focus), demo: demo), windowTitle: MacControlApp.demoWindowTitle)
        var assistant = demo.ai
        assistant.initiallyEnabled = true
        let aiImage = try await render(ControlView(session: session, offline: true, aiShowcase: assistant, demo: demo),
                                      windowTitle: MacControlApp.demoWindowTitle)
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0, CinemaDisplayWakeLock.activeCount == 0 else {
            throw GH7AIError.unavailable
        }
        try writeWirelessShowcase([
            ("01-stage41-unified-rail-and-focus.png", focus),
            ("02-stage41-liquid-glass-ai.png", aiImage)
        ], output: output, session: session, stage: "41-glass",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "OFFLINE_GLASS_FOCUS_AND_AI", "ghostOpacity": 0.55,
                       "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage40Demo(output: URL) async throws {
        let session = GH7MacControlSession.demoSession()
        let demo = try demoFixture()
        let capture = try await render(ControlView(session: session, offline: true, demo: demo),
                                       windowTitle: MacControlApp.demoWindowTitle)
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0, CinemaDisplayWakeLock.activeCount == 0 else {
            throw GH7AIError.unavailable
        }
        try writeWirelessShowcase([("01-demo-monitor-main.png", capture)], output: output, session: session,
            stage: "40-demo", additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "INTERACTIVE_OFFLINE_DEMO", "aiNetworkRequests": ai.requests,
                       "aiKeychainAccesses": ai.keychainAccesses, "displayWakeLocks": CinemaDisplayWakeLock.activeCount])
    }

    private static func runStage39(output: URL) async throws {
        let session = GH7MacControlSession()
        let display = try loadSample()
        guard let frame = display.frame else { throw CocoaError(.fileReadCorruptFile) }
        let source = CIImage(cgImage: frame)
        let light = CIFilter(name: "CIRadialGradient", parameters: [
            kCIInputCenterKey: CIVector(x: source.extent.width * 0.30, y: source.extent.height * 0.78),
            "inputRadius0": 12, "inputRadius1": source.extent.width * 0.58,
            "inputColor0": CIColor(red: 1, green: 0.88, blue: 0.72, alpha: 0.28),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        ])?.outputImage
        guard let light, let ghost = CIContext().createCGImage(light.composited(over: source), from: source.extent)
            else { throw CocoaError(.fileWriteUnknown) }
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "左前高位柔光",
                  advice: "对照预演，在镜头左前高位加一盏柔光，让产品左上边缘像目标图那样先亮起来。",
                  region: .init(x: 0.25, y: 0.40, width: 0.34, height: 0.26)),
            .init(index: 2, severity: .low, title: "收住右侧侧光",
                  advice: "对照右侧较暗的预演区域，用黑旗挡住主光溢到后景的部分。",
                  region: .init(x: 0.67, y: 0.31, width: 0.20, height: 0.24)),
            .init(index: 3, severity: .low, title: "前景保留暗部",
                  advice: "把补光移离前景，让它保持比左侧主体暗。",
                  region: .init(x: 0.58, y: 0.69, width: 0.27, height: 0.16))
        ])
        let title = MacControlApp.windowTitle
        let generating = try await render(ControlView(session: session, offline: true, showcase: display,
            aiShowcase: .init(result: .init(items: []), phase: .generatingPreview, scanPosition: 0.43)),
            windowTitle: title)
        let aligned = try await render(ControlView(session: session, offline: true, showcase: display,
            aiShowcase: .init(result: result, ghostFrame: ghost)), windowTitle: title)
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
        try writeWirelessShowcase([
            ("01-stage39-phase1-generating.png", generating),
            ("02-stage39-phase2-aligned-pins.png", aligned)
        ], output: output, session: session, stage: "39-ai",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "OFFLINE_RELIT_FRAME_AND_COMPARISON_PINS", "ghostOpacity": 0.55,
                       "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage38(output: URL) async throws {
        let session = GH7MacControlSession()
        let discovery = WirelessCapsuleShowcase(transmitter: false, peers: [], expanded: true, transmitting: false)
        let standby = try await render(ControlView(session: session, offline: true,
            wirelessShowcase: discovery, standbyUSBShowcase: true,
            standbyUSBModelShowcase: "Panasonic LUMIX DC-GH7"), windowTitle: MacControlApp.windowTitle)
        var display = try loadSample()
        display.usbMode = .flow
        var workflow = GH7WorkflowSnapshot()
        workflow.cameraClock = GH7CameraClock(date: Date(timeIntervalSince1970: 1_796_280_600))
        workflow.lcdVisible = true
        display.workflow = workflow
        let monitor = try await render(ControlView(session: session, offline: true, showcase: display,
            initialWorkspace: .body), windowTitle: MacControlApp.windowTitle)
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
        try writeWirelessShowcase([
            ("01-standby-gh7-capsule.png", standby),
            ("02-monitor-clean-rail-and-body.png", monitor)
        ], output: output, session: session, stage: "38-ui",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "OFFLINE_USB_MODEL_AND_FLOW_BODY",
                       "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage37(output: URL) async throws {
        let session = GH7MacControlSession()
        var display = try loadSample()
        guard let frame = display.frame else { throw CocoaError(.fileReadCorruptFile) }
        let source = CIImage(cgImage: frame)
        let graded = source.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: 0.10])
        guard let ghost = CIContext().createCGImage(graded, from: source.extent) else { throw CocoaError(.fileWriteUnknown) }
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "左前高位柔光",
                  advice: "灯移至镜头左前 45°，高于主体，用柔光保留亮面纹理。",
                  region: .init(x: 0.24, y: 0.33, width: 0.25, height: 0.30)),
            .init(index: 2, severity: .low, title: "右后轮廓光", advice: "压低主光一档，窄束贴边。",
                  region: .init(x: 0.63, y: 0.24, width: 0.12, height: 0.26))
        ])
        let monitor = try await render(ControlView(session: session, offline: true, showcase: display,
            opticalShowcase: OpticalShowcase(histogram: CinemaHistogram.measure(frame),
                                            loupePoint: CGPoint(x: 845, y: 417)),
            aiShowcase: .init(result: result, ghostFrame: ghost)), windowTitle: MacControlApp.windowTitle)

        let fixture = try JSONDecoder().decode(RecordingShowcaseFixture.self,
            from: Data(contentsOf: resource("gh7-15ar-wire", type: "json")))
        display.recordingCatalog = try fixture.catalog("3")
        display.recordingFormat = display.recordingCatalog?.current?.recordingFormat
        display.recordingFilter = try GH7RecordingFormatParser.filter(
            status: RecordingShowcaseFixture.bytes(fixture.filterStatus),
            capability: RecordingShowcaseFixture.bytes(fixture.filterCapability))
        display.canChangeRecordingFormat = true
        let format = try await render(ControlView(session: session, offline: true, showcase: display,
            initialState: CinemaInteraction(panel: .recordingFormat)), windowTitle: MacControlApp.windowTitle)
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
        try writeWirelessShowcase([
            ("01-clean-hud-and-loupe.png", monitor),
            ("02-recording-format-and-settings.png", format)
        ], output: output, session: session, stage: "37-ui",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "OFFLINE_LOUPE_AI_AND_RECORDING_FORMAT", "aiNetworkRequests": ai.requests,
                       "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage36AI(output: URL) async throws {
        let session = GH7MacControlSession()
        let display = try loadSample()
        guard let frame = display.frame else { throw CocoaError(.fileReadCorruptFile) }
        let source = CIImage(cgImage: frame)
        let lit = source.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: 0.12, kCIInputContrastKey: 1.16, kCIInputSaturationKey: 0.72
        ]).applyingFilter("CIVignette", parameters: [kCIInputRadiusKey: 1.1, kCIInputIntensityKey: 0.55])
        guard let ghost = CIContext().createCGImage(lit, from: source.extent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let diagnosis = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "主光 · 左前方", advice: "灯放镜头左前 45°，高于主体约 30 cm，向下打柔光。以主光为基准，保留亮面纹理。",
                  region: .init(x: 0.25, y: 0.34, width: 0.38, height: 0.35)),
            .init(index: 2, severity: .low, title: "轮廓光 · 右后方", advice: "灯置主体右后方，与顶部齐高；用偏硬的窄束擦边，比主光低一档。",
                  region: .init(x: 0.63, y: 0.28, width: 0.12, height: 0.34)),
            .init(index: 3, severity: .medium, title: "清理右侧背景", advice: "检查右侧亮斑，用画外黑旗挡住溢光。",
                  region: .init(x: 0.79, y: 0.52, width: 0.15, height: 0.28))
        ])
        if output.lastPathComponent == "stage36-2-ai" || output.lastPathComponent == "stage36-1-ai" {
            var captures: [(String, Data)] = []
            for (name, opacity) in [("01-ai-unified-55-with-pin.png", 0.55), ("02-ai-unified-100-no-wrap.png", 1.0)] {
                let capture = try await render(ControlView(session: session, offline: true, showcase: display,
                    aiShowcase: .init(result: diagnosis, ghostFrame: ghost, ghostOpacity: opacity)),
                    windowTitle: MacControlApp.windowTitle)
                captures.append((name, capture))
            }
            let ai = GH7AIAudit.snapshot
            guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
            try writeWirelessShowcase(captures, output: output, session: session, stage: "36-2-ai",
                additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
                metadata: ["fixture": "OFFLINE_RELIGHTED_SOURCE_FRAME", "ghostOpacities": [0.55, 1.0],
                           "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
            return
        }
        let overlay = try await render(ControlView(session: session, offline: true, showcase: display,
            aiShowcase: .init(result: diagnosis, ghostFrame: ghost)), windowTitle: MacControlApp.windowTitle)
        let settings = try await render(ZStack {
            Color(nsColor: .windowBackgroundColor)
            AISettingsView(offline: true, configuration: .init(backend: .openAICompatible, model: "gpt-4o",
                baseURL: "http://127.0.0.1:8317/v1", imageModel: "gpt-image-2.5-flare"))
        }, windowTitle: "AI 副导设置")
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
        try writeWirelessShowcase([
            ("01-ai-ghost-overlay-55.png", overlay),
            ("02-ai-settings-image-model.png", settings)
        ], output: output, session: session, stage: "36-ai",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "OFFLINE_RELIGHTED_SOURCE_FRAME", "ghostOpacity": AIAssistantController.defaultGhostOpacity,
                       "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage35AI(output: URL) async throws {
        let session = GH7MacControlSession()
        var display = try loadSample()
        display.parameters[.iso] = 320
        let action = GH7AICameraAdjustment(parameter: .iso, value: 400)
        let diagnosis = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .high, title: "暗部层次偏紧",
                  advice: "边缘细节略沉。可微抬感光度一档，再确认金属高光是否仍留有余量。",
                  region: .init(x: 0.24, y: 0.26, width: 0.25, height: 0.31), cameraAction: action),
            .init(index: 2, severity: .medium, title: "收窄反射",
                  advice: "将右侧光源转离镜头少许，保留轮廓光。",
                  region: .init(x: 0.67, y: 0.23, width: 0.16, height: 0.24)),
            .init(index: 3, severity: .low, title: "留出前景呼吸",
                  advice: "机位抬高少许，整理主体下缘的留白。",
                  region: .init(x: 0.42, y: 0.71, width: 0.34, height: 0.11))
        ])
        let preview = try await render(ControlView(session: session, offline: true, showcase: display,
            aiShowcase: .init(result: diagnosis)), windowTitle: MacControlApp.windowTitle)
        display.parameters[.iso] = action.value
        let applied = try await render(ControlView(session: session, offline: true, showcase: display,
            aiShowcase: .init(result: diagnosis, receipt: .init(adjustment: action, originalValue: 320))),
            windowTitle: MacControlApp.windowTitle)
        let settings = try await render(ZStack {
            Color(nsColor: .windowBackgroundColor)
            AISettingsView(offline: true, configuration: .init(backend: .openAICompatible, model: "gpt-4o"))
        }, windowTitle: "AI 副导 · LUMIX Control")
        let ai = GH7AIAudit.snapshot
        guard ai.requests == 0, ai.keychainAccesses == 0 else { throw GH7AIError.unavailable }
        try writeWirelessShowcase([
            ("01-ai-broll-spatial-popover.png", preview),
            ("02-ai-applied-undo-state.png", applied),
            ("03-ai-settings-sheet.png", settings)
        ], output: output, session: session, stage: "35-ai",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "SIMULATED_AI_DIAGNOSIS_AND_CAMERA_READBACK",
                       "aiNetworkRequests": ai.requests, "aiKeychainAccesses": ai.keychainAccesses])
    }

    private static func runStage34LumixControl(output: URL) async throws {
        let session = GH7MacControlSession()
        let title = MacControlApp.windowTitle
        let idle = try await render(ControlView(session: session, offline: true, showcase: .empty), windowTitle: title)
        var display = try loadSample()
        display.model = "DC-GH7"
        let gh7 = try await render(ControlView(session: session, offline: true, showcase: display), windowTitle: title)
        display.model = "DC-G9M2"
        let g9m2 = try await render(ControlView(session: session, offline: true, showcase: display), windowTitle: title)
        try writeWirelessShowcase([("01-standby-lumix-control.png", idle), ("02-connected-detected-gh7.png", gh7),
                                   ("03-connected-detected-g9m2.png", g9m2)],
            output: output, session: session, stage: "34-lumix-control",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["windowTitle": title, "modelFixtures": ["DC-GH7", "DC-G9M2"], "standbyModelVisible": false])
    }

    private static func runStage305Focus(output: URL) async throws {
        let session = GH7MacControlSession()
        var display = try focusSample()
        let standard = try await render(ControlView(session: session, offline: true,
            showcase: display, initialState: CinemaInteraction(panel: .focus)))
        display.cinemaFocus = GH7CinemaFocusState(currentPosition: 1_696,
            bookmarks: [.a: 1_110, .b: 1_445, .c: 1_895, .d: 2_230],
            isManualFocusMode: true, visibleBookmarkCount: 4)
        let expanded = try await render(ControlView(session: session, offline: true,
            showcase: display, initialState: CinemaInteraction(panel: .focus)))
        try writeWirelessShowcase([("01-default-ab-plus.png", standard), ("02-expanded-abcd-colors.png", expanded)],
            output: output, session: session, stage: "30.5-cinema-follow-focus",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["bookmarkSlots": [["A", "B"], display.cinemaFocus.visibleBookmarkSlots.map(\.rawValue)],
                       "maxBookmarkSlots": GH7FocusBookmarkSlot.allCases.count])
    }

    private static func runStage304Focus(output: URL) async throws {
        let session = GH7MacControlSession()
        let display = try focusSample()
        let image = try await render(ControlView(session: session, offline: true,
            showcase: display, initialState: CinemaInteraction(panel: .focus)))
        try writeWirelessShowcase([("01-apple-fluid-4presets.png", image)],
            output: output, session: session, stage: "30.4-cinema-follow-focus",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["encoderRange": [500, 3_200], "rackModes": GH7FocusRackMode.presets.map(\.title)])
    }

    private static func runStage303Focus(output: URL) async throws {
        let session = GH7MacControlSession()
        let display = try focusSample()
        let images = [
            ("01-vertical-focus-wheel-expanded.png", try await render(ControlView(session: session, offline: true,
                showcase: display, initialState: CinemaInteraction(panel: .focus)))),
            ("02-right-rail-side-popover.png", try await render(ControlView(session: session, offline: true,
                showcase: display, initialState: CinemaInteraction(panel: .peaking))))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "30.3-cinema-follow-focus",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["encoderRange": [500, 3_200], "rackModes": GH7FocusRackMode.presets.map(\.title)])
    }

    private static func focusSample() throws -> ControlDisplay {
        var display = try loadSample()
        var workflow = GH7WorkflowSnapshot()
        workflow.values = [GH7WorkflowParameter.focusMode.rawValue: 3]
        display.workflow = workflow
        display.cinemaFocus = GH7CinemaFocusState(currentPosition: 1_420,
            bookmarks: [.a: 1_100, .b: 1_850], isManualFocusMode: true)
        return display
    }

    private static func runStage30Focus(output: URL) async throws {
        let session = GH7MacControlSession()
        let manual = try focusSample()
        var automatic = manual
        automatic.cinemaFocus = GH7CinemaFocusState()
        var workflow = GH7WorkflowSnapshot()
        workflow.values = [GH7WorkflowParameter.focusMode.rawValue: 4]
        automatic.workflow = workflow
        let images = [
            ("01-mf-rack.png", try await render(ControlView(session: session, offline: true,
                showcase: manual, initialState: CinemaInteraction(panel: .focus)))),
            ("02-af-mf-hint.png", try await render(ControlView(session: session, offline: true,
                showcase: automatic, initialState: CinemaInteraction(panel: .focus))))
        ]
        try writeWirelessShowcase(images, output: output, session: session, stage: "30.3-cinema-follow-focus",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["declaredFocusModes": [3, 4]])
    }

    private static func loadSample() throws -> ControlDisplay {
        guard let url = Bundle.main.url(forResource: "declared-image", withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        var display = ControlDisplay()
        display.phase = .streaming
        display.model = "DC-GH7"
        display.firmware = "1.8"
        display.frame = image
        display.fps = 30
        for request in [7, 8, 9, 10] {
            display.parameters.merge(try GH7LiveStateParser.parameters(fixture(request))) { _, new in new }
        }
        for (request, tag): (Int, UInt32) in [(15, 0x02000020), (17, 0x02000030), (19, 0x02000040), (21, 0x02000050)] {
            let table = try GH7CapabilityParser.parse(fixture(request), expectedMainTag: tag)
            display.capabilities.merge(table) { _, new in new }
        }
        display.body = try GH7LiveStateParser.body(fixture(11))
        display.body.focusBar = try GH7LiveStateParser.body(fixture(13)).focusBar
        return display
    }

    private static func fixture(_ request: Int) throws -> Data {
        guard let url = Bundle.main.url(forResource: "request-\(request)-inData", withExtension: "bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }

    private static func render(_ view: some View, size: NSSize = windowSize, windowTitle: String? = nil) async throws -> Data {
        let rect = NSRect(origin: .zero, size: size)
        let style: NSWindow.StyleMask = windowTitle == nil ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable]
        let contentRect = NSWindow.contentRect(forFrameRect: rect, styleMask: style)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: contentRect.size)
        let window = NSWindow(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        if let windowTitle { window.title = windowTitle }
        window.contentView = host
        // Let the hosted scroll view resolve its selected item before capturing.
        try await Task.sleep(for: .milliseconds(180))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2),
                                           pixelsHigh: Int(rect.height * 2), bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        bitmap.size = rect.size
        let capture = windowTitle == nil ? host : host.superview ?? host
        capture.layoutSubtreeIfNeeded()
        capture.cacheDisplay(in: capture.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return png
    }
}

private extension ControlShowcase {
    static func runStage31Card(output: URL) async throws {
        let session = GH7MacControlSession()
        let player = CinemaScreeningPlayer()
        let renderers = [0.56, 0.38, 0.08, 0.72].map { tint in
            ImageRenderer(content: ScreeningStudioPlate(hue: tint).frame(width: 1440, height: 810))
        }
        for renderer in renderers { renderer.scale = 2 }
        let plates = renderers.compactMap(\.cgImage)
        guard plates.count == renderers.count else { throw CocoaError(.fileWriteUnknown) }
        let names = ["A006C012.MOV", "PANA4685.RW2", "PANA4686.JPG", "A006C013.MP4",
                     "PANA4687.RW2", "PANA4688.JPG", "A006C014.MOV", "PANA4689.RW2"]
        let kinds: [GH7CardMediaKind] = [.movie, .raw, .jpeg, .movie, .raw, .jpeg, .movie, .raw]
        let clips = names.indices.map { index in
            GH7CardMediaObject(handle: UInt32(index + 1), storageID: 0x10001, kind: kinds[index],
                filename: names[index], byteCount: kinds[index] == .movie ? 428_000_000 : 35_400_000,
                thumbnailBytes: 0, width: 3840, height: 2160, captureDate: "20261202",
                thumbnail: plates[index % plates.count])
        }
        func room(_ handle: UInt32, preview: CinemaScreeningPreview) -> CinemaScreeningRoom {
            CinemaScreeningRoom(channel: .constant(.card), connected: true, cardPhase: .reading,
                takes: [], objects: clips, cached: [:], progress: nil, loading: false, hasMore: false,
                storages: [0x10001, 0x20001], selectedStorage: 0x10001, error: nil,
                takeID: nil, objectID: handle, playback: player, preview: preview,
                back: {}, selectChannel: { _ in }, selectTake: { _ in }, selectObject: { _ in },
                selectStorage: { _ in }, loadMore: {}, cancel: {}, toggleStar: { _ in })
        }
        let video = try await render(room(1, preview: .init(image: plates[0], duration: 42, position: 14, buffered: [0...27])))
        let raw = try await render(room(2, preview: .init(image: plates[1], zoomed: true)))
        try writeWirelessShowcase([("01-card-video-streaming.png", video), ("02-card-raw-preview-loupe.png", raw)],
            output: output, session: session, stage: "31-card-streaming",
            additionalShaders: ["cinemaOpticalReveal", "waveformAccumulate", "waveformResolve"],
            metadata: ["fixture": "Synthetic card media, playback time and buffered ranges"])
    }

    static func runStage12B(output: URL) async throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let functions = try gpu.makeDefaultLibrary(bundle: .main).functionNames.sorted()
        guard Set(["menuGenie", "focusPeaking", "menuGenieSnapshot", "focusPeakingSnapshot"]).isSubset(of: functions) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let session = GH7MacControlSession()
        let player = CinemaScreeningPlayer()
        let renderers = [0.08, 0.57, 0.42].map { hue in
            ImageRenderer(content: ScreeningStudioPlate(hue: hue).frame(width: 1440, height: 810))
        }
        for renderer in renderers { renderer.scale = 2 }
        let images = renderers.compactMap(\.cgImage)
        guard images.count == 3 else { throw CocoaError(.fileWriteUnknown) }
        let folder = output.appendingPathComponent("fixture", isDirectory: true)
        let fixtureURL = folder.appendingPathComponent("sample.jpg")
        // These dates, handles and sizes come from the 12A report. The rendered plate is a simulated image.
        let samples: [(UInt32, UInt32, UInt64, UInt64, String)] = [
            (0x12195266, 0x19195266, 889_856, 35_769_856, "195550"),
            (0x12195265, 0x19195265, 1_380_352, 37_726_208, "195534"),
            (0x12195264, 0x19195264, 1_296_896, 37_143_552, "195528"),
            (0x12195263, 0x19195263, 1_518_592, 38_334_976, "195518"),
            (0x12195262, 0x19195262, 972_288, 36_235_776, "195352")
        ]
        let media: [GH7CardMediaObject] = samples.enumerated().flatMap { i, entry in
            let base = "PANA\(4710 - i)"
            return [GH7CardMediaObject(handle: entry.0, storageID: 0x10001, kind: .jpeg,
                        filename: base + ".JPG", byteCount: entry.2, thumbnailBytes: 4758,
                        width: 2944, height: 2208, captureDate: "20260615T" + entry.4, thumbnail: images[i % 3]),
                    GH7CardMediaObject(handle: entry.1, storageID: 0x10001, kind: .raw,
                        filename: base + ".RW2", byteCount: entry.3, thumbnailBytes: 4758,
                        width: 2944, height: 2208, captureDate: "20260615T" + entry.4, thumbnail: images[i % 3])]
        }
        let takes = [14.0, 9.0, 22.0].enumerated().map { i, duration in
            CinemaProxyTake(id: UUID(), takeNumber: 3 - i, recordedAt: Date(timeIntervalSince1970: 0),
                            duration: duration, fileURL: fixtureURL, thumbnail: images[i], starred: i < 2)
        }
        let transfer = GH7CardDownloadProgress(handle: samples[0].1, bytesWritten: 20_971_520, totalBytes: samples[0].3,
                                               megabytesPerSecond: 18.97185)
        let snapshots: [(String, CinemaScreeningChannel, UInt32?, GH7CardDownloadProgress?, CinemaScreeningPreview)] = [
            ("01-screening-proxy-instant.png", .takes, nil, nil,
                .init(image: images[0], title: "TAKE 03", duration: 14, position: 5)),
            ("02-screening-card-transfer.png", .card, samples[0].1, transfer,
                .init(image: images[0], title: "PANA4710.RW2")),
            ("03-screening-card-photo-loupe.png", .card, samples[0].0, nil,
                .init(image: images[0], title: "PANA4710.JPG", zoomed: true, exif: "ƒ/2.8 · 1/125s · ISO 320"))
        ]
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, mode, object, progress, preview) in snapshots {
            let room = CinemaScreeningRoom(channel: .constant(mode), connected: true,
                cardPhase: mode == .card ? .reading : .idle, takes: takes, objects: media,
                cached: [samples[0].0: fixtureURL], progress: progress, loading: false, hasMore: true,
                storages: [0x10001, 0x20001, .max], selectedStorage: 0x10001,
                error: nil, takeID: takes.first?.id, objectID: object, playback: player, preview: preview,
                back: {}, selectChannel: { _ in }, selectTake: { _ in }, selectObject: { _ in },
                selectStorage: { _ in }, loadMore: {}, cancel: {}, toggleStar: { _ in })
            try await render(room).write(to: output.appendingPathComponent(name), options: .atomic)
        }
        let counters = GH7MacControlSession.offlineCounters
        guard counters.transportInstances == 0, counters.hardwareRequests == 0,
              GH7MacControlSession.offlineBrowserInstances == 0, session.canExit else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let report: [String: Any] = [
            "origin": "OFFLINE_UI_SHOWCASE", "stage": "12B", "fixture": "12A metadata with simulated images and progress",
            "transportInstances": counters.transportInstances, "hardwareRequests": counters.hardwareRequests,
            "deviceBrowsers": GH7MacControlSession.offlineBrowserInstances, "shaderFunctions": functions,
            "screenshots": snapshots.map { $0.0 }
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("ui-showcase.json"), options: .atomic)
        print("OFFLINE_UI_SHOWCASE_PATH=\(output.path)")
    }
}

private struct ScreeningStudioPlate: View {
    let hue: Double
    var body: some View {
        GeometryReader { geometry in
            let span = geometry.size.width / 1440
            ZStack {
                LinearGradient(colors: [Color(hue: hue, saturation: 0.24, brightness: 0.11),
                                        Color(red: 0.019, green: 0.023, blue: 0.031)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(hue: hue, saturation: 0.78, brightness: 0.65).opacity(0.36), .clear],
                               center: UnitPoint(x: 0.34, y: 0.42), startRadius: 8, endRadius: 326 * span)
                RadialGradient(colors: [Color(hue: (hue + 0.47).truncatingRemainder(dividingBy: 1),
                                              saturation: 0.70, brightness: 0.58).opacity(0.25), .clear],
                               center: UnitPoint(x: 0.72, y: 0.36), startRadius: 8, endRadius: 282 * span)
                Ellipse().fill(.white.opacity(0.06)).frame(width: 304 * span, height: 44 * span)
                    .position(x: geometry.size.width / 2, y: geometry.size.height * 0.68)
                VStack(spacing: -3 * span) {
                    RoundedRectangle(cornerRadius: 14 * span)
                        .fill(LinearGradient(colors: [Color(red: 0.082, green: 0.50, blue: 0.24),
                                                      Color(red: 0.13, green: 0.77, blue: 0.37),
                                                      Color(red: 0.08, green: 0.33, blue: 0.18)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 212 * span, height: 42 * span)
                        .zIndex(1)
                    RoundedRectangle(cornerRadius: 20 * span)
                        .fill(LinearGradient(colors: [Color(white: 0.35), Color(white: 0.87), Color(white: 0.30)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 199 * span, height: 136 * span)
                        .overlay {
                            Text("GH7  ·  CINEMA").font(.system(size: 18 * span, weight: .bold, design: .monospaced))
                                .tracking(2 * span).foregroundStyle(Color(white: 0.16))
                        }
                }
                .position(x: geometry.size.width / 2, y: geometry.size.height * 0.55)
                Rectangle().strokeBorder(.white.opacity(0.08)).padding(40 * span)
            }
        }
    }
}
