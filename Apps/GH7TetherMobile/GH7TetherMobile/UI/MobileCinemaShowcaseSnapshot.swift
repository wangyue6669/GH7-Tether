import Foundation

extension GH7MobileWirelessSnapshot {
    static func mobileUIFixture(tablet: Bool) -> Self {
        let openGate = GH7RecordingResolution(width: 5760, height: 4320)
        let uhd = GH7RecordingResolution(width: 3840, height: 2160)
        let cinema4K = GH7RecordingResolution(width: 4096, height: 2160)
        let selected = tablet ? openGate : uhd
        let normal: UInt32 = 0x8000_0000 | 2997
        let fast: UInt32 = 0x8000_0000 | 5994
        let entries = [
            entry(140, selected, normal, codec: 0x1110, bitrate: 200, hlg: true),
            entry(141, selected, normal, codec: 0x1100, bitrate: 800, vfr: true, sd: false),
            entry(142, selected, normal, codec: 0x0110, bitrate: 150),
            entry(143, selected, normal, codec: 0x1140, bitrate: 1907, slow: true, sd: false, ssd: true),
            entry(144, selected, fast, codec: 0x1110, bitrate: 300),
            entry(145, cinema4K, normal, codec: 0x1110, bitrate: 200),
            entry(146, tablet ? uhd : openGate, normal, codec: 0x1100, bitrate: 400)
        ]

        var snapshot = Self()
        snapshot.fps = 30
        snapshot.model = "DC-GH7"
        snapshot.opticalMagnifyActive = false
        snapshot.cameraMenuSupported = true
        var workflow = GH7WorkflowSnapshot()
        workflow.focalLengthMm = 25
        workflow.cameraClock = GH7CameraClock(date: Date(timeIntervalSince1970: 1_796_280_600))
        workflow.values = [
            GH7WorkflowParameter.photoStyle.rawValue: 32, GH7WorkflowParameter.afMF.rawValue: 1,
            GH7WorkflowParameter.focusMode.rawValue: 3, GH7WorkflowParameter.wbAB.rawValue: 0,
            GH7WorkflowParameter.wbGM.rawValue: 0, GH7WorkflowParameter.lut1.rawValue: 0
        ]
        snapshot.workflow = workflow
        snapshot.recordingFormat = entries[0].recordingFormat
        snapshot.recordingCatalog = GH7RecordingFormatCatalog(currentFormatCode: 3, currentQualityID: 140,
            availableFormatCodes: [3, 2, 6, 7], allowedQualityIDs: entries.map(\.id), entries: entries)
        snapshot.recordingFilter = GH7RecordingFilterState(currentFrameRateRaw: normal,
                                                           allowedFrameRateRaws: [normal, fast, .max])
        snapshot.canChangeRecordingFormat = true
        snapshot.videoShutterMode = true
        snapshot.body.batteryPercent = 88
        snapshot.body.remainingRaw = 4963
        snapshot.setFixture(.shutterAngle, current: 18000, values: [9000, 12000, 14400, 17280, 18000, 21600, 23040, 27000, 35700])
        snapshot.setFixture(.aperture, current: 28, values: [14, 18, 20, 24, 28, 35, 40, 48, 56, 80, 110])
        snapshot.setFixture(.iso, current: 320, values: [.max, 100, 200, 320, 400, 500, 640, 800, 1000, 1600, 3200, 6400])
        snapshot.setFixture(.whiteBalance, current: 0x8010, values: [2, 4, 0x8008, 0x8010, 0x8011])
        snapshot.setFixture(.colorTemperature, current: 5600, values: [3200, 4300, 5000, 5400, 5600, 6000, 6500, 7200])
        return snapshot
    }

    private mutating func setFixture(_ parameter: GH7ControlParameter, current: UInt32, values: [UInt32]) {
        parameters[parameter.rawValue] = current
        capabilities[parameter.rawValue] = GH7Capability(current: current, choices: values)
    }

    private static func entry(_ id: UInt16, _ resolution: GH7RecordingResolution, _ rate: UInt32,
                              codec: UInt16, bitrate: Int, hlg: Bool = false, vfr: Bool = false,
                              slow: Bool = false, sd: Bool = true, ssd: Bool = false) -> GH7RecordingFormatEntry {
        GH7RecordingFormatEntry(id: id, rateRaw: rate, pixelsCode: 0, compressionBits: codec,
            bitrateMbps: bitrate, vfr: vfr, hlg: hlg, slowAndQuick: slow,
            cfexpress: true, sd: sd, ssd: ssd, resolution: resolution)
    }
}
