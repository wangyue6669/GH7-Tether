import CoreGraphics
import Foundation
import GH7MacControlKit
import GH7TetherCore

enum CinemaDemoLaunch {
    static func requested(arguments: [String] = CommandLine.arguments,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains("--demo") || environment["GH7_CONTROL_DEMO"] == "1"
    }

    static func canToggle(phase: GH7ControlPhase, canExit: Bool, nearbyConnection: Bool) -> Bool {
        phase == .disconnected && canExit && !nearbyConnection
    }
}

struct CinemaDemo {
    private(set) var display: ControlDisplay
    let frame: CGImage
    let menuFrame: CGImage?
    let ai: AIShowcase
    let objects: [GH7CardMediaObject]
    private(set) var takes: [CinemaProxyTake] = []
    let histogram: CinemaHistogram?
    private let formats: RecordingShowcaseFixture
    private var focus = GH7CinemaFocusScheduler()
    private var focusPoint = GH7OpticalPoint.center

    init(sample: ControlDisplay, frame: CGImage, menuFrame: CGImage?, ghost: CGImage,
         formats: RecordingShowcaseFixture) throws {
        var display = sample
        display.phase = .streaming
        display.model = "DC-GH7"
        display.firmware = "1.8"
        display.frame = frame
        display.fps = 30
        display.usbMode = .tether
        display.body.batteryPercent = 82
        display.body.remainingRaw = 6_660
        display.previewRTTMilliseconds = 25
        display.previewJPEGBytes = 192_000
        display.recordingCatalog = try formats.catalog("3")
        display.recordingFormat = display.recordingCatalog?.current?.recordingFormat
        display.recordingFilter = try GH7RecordingFormatParser.filter(
            status: RecordingShowcaseFixture.bytes(formats.filterStatus),
            capability: RecordingShowcaseFixture.bytes(formats.filterCapability))
        var qualityBytes = Data()
        for value: UInt16 in [3, 8, 480, 640, 32, 30, 720, 960, 250, 30, 960, 1280, 450, 30] {
            PTPCodec.append(value, to: &qualityBytes)
        }
        display.liveViewQualities = try GH7LiveViewQualityParser.list(PTPCodec.tlv(tag: 0x0d800012, value: qualityBytes))
        display.currentLiveViewQuality = display.liveViewQualities.last
        display.canChangeRecordingFormat = true
        display.videoShutterMode = true
        display.opticalMagnifySupported = true
        let choices: [(GH7ControlParameter, UInt32, [UInt32])] = [
            (.iso, 320, [100, 200, 250, 320, 400, 500, 640, 800, 1250, 1600, 2500, 3200]),
            (.aperture, 28, [220, 160, 110, 80, 56, 40, 35, 32, 28, 25, 20, 18, 14]),
            (.shutterAngle, 18_000, [9_000, 12_000, 14_400, 17_280, 18_000, 21_600, 27_000, 36_000]),
            (.shutterSpeed, 50_000, [25_000, 30_000, 50_000, 60_000, 125_000, 250_000]),
            (.whiteBalance, 0x8010, [2, 4, 6, 0x8008, 0x800f, 0x8010]),
            (.colorTemperature, 5600, Array(stride(from: UInt32(2500), through: 10_000, by: 100)))
        ]
        for (parameter, current, fallback) in choices {
            let advertised = display.capabilities[parameter]?.choices ?? []
            display.parameters[parameter] = current
            display.capabilities[parameter] = .init(current: current, choices: advertised.contains(current) ? advertised : fallback)
        }
        var workflow = GH7WorkflowSnapshot()
        let workflowChoices: [(GH7WorkflowParameter, UInt32, [UInt32])] = [
            (.photoStyle, 32, [0, 1, 2, 32, 33, 34, 41]), (.lut1, 0, [0, 1]), (.lut2, 0, [0, 1]),
            (.dualISO, 0, [0, 1, 2]), (.focusMode, 3, [3, 4, 5]), (.afMF, 1, [0, 1]),
            (.wbMode, 0x8010, [2, 4, 0x8010]), (.wbAB, 0, [0, 1, 2, 3, 0x8001, 0x8002, 0x8003]),
            (.wbGM, 0, [0, 1, 2, 3, 0x8001, 0x8002, 0x8003])
        ]
        workflow.values = Dictionary(uniqueKeysWithValues: workflowChoices.map { ($0.0.rawValue, $0.1) })
        workflow.capabilities = Dictionary(uniqueKeysWithValues: workflowChoices.map {
            ($0.0.rawValue, GH7WorkflowChoice(width: 2, current: $0.1, choices: $0.2))
        })
        workflow.focalLengthMm = 25
        workflow.cameraClock = GH7CameraClock(date: Date(timeIntervalSince1970: 1_796_280_600))
        display.workflow = workflow
        self.frame = frame
        self.menuFrame = menuFrame
        self.formats = formats
        histogram = CinemaHistogram.measure(frame)
        let result = GH7AIDiagnosisResult(items: [
            .init(index: 1, severity: .medium, title: "左前高位柔光", advice: "照着预演，在镜头左前加柔光，让产品左上边先亮。",
                  region: .init(x: 0.25, y: 0.4, width: 0.32, height: 0.26), cameraAction: .init(parameter: .iso, value: 400)),
            .init(index: 2, severity: .low, title: "控制右侧溢光", advice: "把黑旗放在主体右侧，保持背景暗部。",
                  region: .init(x: 0.69, y: 0.31, width: 0.18, height: 0.27)),
            .init(index: 3, severity: .low, title: "保持前景暗部", advice: "把补光移离前景，突出左侧主体。",
                  region: .init(x: 0.57, y: 0.70, width: 0.27, height: 0.15))
        ])
        ai = AIShowcase(result: result, ghostFrame: ghost, initiallyEnabled: false)
        objects = [("PANA0040.JPG", GH7CardMediaKind.jpeg), ("PANA0041.RW2", .raw), ("PANA0042.MOV", .movie)]
            .enumerated().map { index, entry in
                GH7CardMediaObject(handle: UInt32(index + 1), storageID: 0x00010001, kind: entry.1,
                    filename: entry.0, byteCount: UInt64((index + 1) * 18_000_000), thumbnailBytes: 0,
                    width: UInt32(frame.width), height: UInt32(frame.height), captureDate: "2026-12-03",
                    thumbnail: index == 1 ? ghost : frame)
            }
        focus.setManualFocusMode(true)
        focus.confirm(900)
        focus.setBookmark(.a)
        focus.confirm(2_600)
        focus.setBookmark(.b)
        focus.confirm(1_600)
        display.cinemaFocus = focus.state
        self.display = display
    }

    mutating func apply(_ action: GH7ControlAction, now: Date = .now, uptime: Double = ProcessInfo.processInfo.systemUptime) {
        switch action {
        case let .write(parameter, value):
            guard display.capabilities[parameter]?.choices.contains(value) == true else { return }
            display.parameters[parameter] = value
            if parameter == .whiteBalance { display.workflow?.values?[GH7WorkflowParameter.wbMode.rawValue] = value }
        case .record(let active):
            if active {
                display.recordingStart = now
            } else if let began = display.recordingStart {
                takes.append(.init(id: UUID(), takeNumber: takes.count + 1, recordedAt: began,
                    duration: max(1, now.timeIntervalSince(began)), fileURL: URL(fileURLWithPath: "/dev/null"), thumbnail: frame))
                display.recordingStart = nil
            }
        case .setLiveViewQuality(let quality):
            if display.liveViewQualities.contains(quality) { display.currentLiveViewQuality = quality }
        case .setRecordingFormat(let code): selectFormat(code)
        case .setRecordingFrameRateFilter(let raw):
            if let filter = display.recordingFilter, filter.allowedFrameRateRaws.contains(raw) {
                display.recordingFilter = .init(currentFrameRateRaw: raw, allowedFrameRateRaws: filter.allowedFrameRateRaws)
            }
        case .setRecordingQuality(let id):
            if let code = display.recordingCatalog?.currentFormatCode { selectFormat(code, quality: id) }
        case .menu(let open):
            guard let menuFrame else { return }
            display.menu = open
            display.frame = open ? menuFrame : frame
            if open { display.opticalMagnifyActive = false; display.opticalFocus = nil }
        case .opticalMagnifyStart(let x, let y):
            display.opticalFocus = .init(ratioConfirmed: true)
            display.opticalMagnifyActive = true
            focusPoint = .init(x: x, y: y)
            updateCrop()
        case .opticalMagnifyMove(let x, let y):
            focusPoint = .init(x: x, y: y)
            updateCrop()
        case .opticalMagnifyAssist(let assist, let x, let y):
            display.opticalFocus = .init(assist: assist, ratioHundredths: display.opticalFocus?.ratioHundredths ?? 400,
                                         ratioConfirmed: true)
            focusPoint = .init(x: x, y: y)
            updateCrop()
        case .opticalMagnifyRatio(let direction):
            if let state = display.opticalFocus, let next = state.estimate(direction) {
                display.opticalFocus = .init(assist: state.assist, ratioHundredths: next, ratioConfirmed: true)
                updateCrop()
            }
        case .opticalMagnifyEnd:
            display.opticalMagnifyActive = false
            display.opticalFocus = nil
            if !display.menu { display.frame = frame }
        case .workflow(.set(let parameter, let value)):
            display.workflow?.values?[parameter.rawValue] = value
            if parameter == .focusMode || parameter == .afMF {
                focus.setManualFocusMode(parameter == .focusMode ? value == 3 : value == 1)
            }
        case .workflow(.syncClock(let clock)): display.workflow?.cameraClock = clock
        case .workflow(.focusBoxes(let enabled)): display.workflow?.focusBoxesEnabled = enabled
        case .focusScrubPosition(let position):
            focus.cancelActiveMotion()
            focus.confirm(position)
        case .focusSetBookmark(let slot): focus.setBookmark(slot)
        case .focusClearBookmark(let slot): focus.clearBookmark(slot)
        case .focusAddBookmarkSlot: focus.addBookmarkSlot()
        case .focusRemoveLastBookmarkSlot: focus.removeLastBookmarkSlot()
        case .focusSetRackDrawerExpanded(let expanded): focus.setRackDrawerExpanded(expanded)
        case .focusSetRackMode(let mode): focus.setRackMode(mode)
        case .focusRack(let slot):
            guard focus.state.isManualFocusMode else { return }
            if focus.state.currentPosition == nil, let target = focus.state.bookmarks[slot] {
                focus.confirm(target)
            } else { focus.startRack(to: slot, at: uptime) }
        case .focusCancelRack, .stopFocus, .focus(.stop): focus.cancelActiveMotion()
        case .focus(.nearSlow), .focus(.nearFast), .focus(.farSlow), .focus(.farFast):
            guard focus.state.isManualFocusMode else { return }
            let range = GH7FocusEncoderScale.travel
            let current = focus.state.currentPosition ?? 1_600
            let step: Int32
            switch action {
            case .focus(.nearSlow): step = -60
            case .focus(.nearFast): step = -180
            case .focus(.farSlow): step = 60
            default: step = 180
            }
            focus.cancelActiveMotion()
            focus.confirm(min(range.upperBound, max(range.lowerBound, current + step)))
        default: break
        }
        display.cinemaFocus = focus.state
    }

    mutating func clearTakes() { takes.removeAll() }

    mutating func toggleStar(_ id: UUID) {
        if let index = takes.firstIndex(where: { $0.id == id }) { takes[index].starred.toggle() }
    }

    mutating func finishRack(startedAt: Double) {
        guard let rack = focus.state.activeRack, rack.beganAt == startedAt else { return }
        focus.confirm(rack.target)
        display.cinemaFocus = focus.state
    }

    private mutating func selectFormat(_ code: UInt16, quality: UInt16? = nil) {
        guard let catalog = try? formats.catalog(String(code), selecting: quality) else { return }
        display.recordingCatalog = catalog
        display.recordingFormat = catalog.current?.recordingFormat
        if code != 3 { display.recordingFilter = nil }
    }

    static func previewFrame(_ image: CGImage) -> CGImage? {
        let width = 1280
        let height = max(1, Int(Double(width) * Double(image.height) / Double(image.width)))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return canvas.makeImage()
    }

    private mutating func updateCrop() {
        guard display.opticalMagnifyActive, let state = display.opticalFocus, state.assist == .zoom else {
            display.frame = frame
            return
        }
        let width = max(1, Int(CGFloat(frame.width) / state.zoomFactor))
        let height = max(1, Int(CGFloat(frame.height) / state.zoomFactor))
        let x = min(max(0, Int(focusPoint.x) * frame.width / 1000 - width / 2), frame.width - width)
        let y = min(max(0, Int(focusPoint.y) * frame.height / 1000 - height / 2), frame.height - height)
        display.frame = frame.cropping(to: CGRect(x: x, y: y, width: width, height: height)) ?? frame
    }
}
