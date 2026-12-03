import CoreGraphics
import Foundation
import GH7MacControlKit
import GH7TetherCore

enum CinemaMonitorWidth {
    static let defaultWindow: CGFloat = 1440
    static let minimumWindow: CGFloat = 980
    static let actionRail: CGFloat = 68
    static let navigationRail: CGFloat = 62
    static let dockCard: CGFloat = 178
    static let dockInset: CGFloat = 14
    static let dockSpacing: CGFloat = 10

    static func content(in window: CGFloat, clean: Bool) -> CGFloat {
        max(0, window - (clean ? 0 : actionRail + navigationRail))
    }

    static func showsDockSummary(in content: CGFloat) -> Bool { content >= 1060 }

    static func maximumScope(in content: CGFloat, summary: Bool) -> CGFloat {
        // Fixed cards, gaps and the optional status summary keep their own allowance.
        let reserved = dockCard * 2 + dockInset * 2 + dockSpacing * (summary ? 5 : 4) + (summary ? 166 : 0)
        return max(dockCard, content - reserved)
    }
}

struct ControlDisplay {
    var phase = GH7ControlPhase.disconnected
    var model: String?
    var detectedModel: String? { CinemaCameraIdentity.modelLabel(model) }
    var firmware: String?
    var frame: CGImage?
    var fps = 0.0
    var recordingFormat: GH7RecordingFormat?
    var recordingCatalog: GH7RecordingFormatCatalog?
    var recordingFilter: GH7RecordingFilterState?
    var switchingRecordingFormat = false
    var recordingFormatNotice: String?
    var canChangeRecordingFormat = false
    var previewRTTMilliseconds: Double?
    var previewJPEGBytes: Int?
    var audioLevel: GH7AudioLevel?
    var usbMode: GH7USBMode?
    var remoteMenuCapability: Bool?
    var cameraMenuSupported: Bool { usbMode != .flow && (remoteMenuCapability ?? true) }
    var liveViewTLVTags: [UInt32] = []
    var shootingFPSLabel: String { recordingFormat?.fpsLabel ?? "—" }
    var liveViewQualities: [GH7LiveViewQuality] = []
    var currentLiveViewQuality: GH7LiveViewQuality?
    var switchingQuality = false
    var cardBrowsePhase: GH7CardBrowsePhase = .idle
    var parameters: [GH7ControlParameter: UInt32] = [:]
    var capabilities: [GH7ControlParameter: GH7Capability] = [:]
    var body = GH7BodyState()
    var menu = false
    var workflow: GH7WorkflowSnapshot?
    var cinemaFocus = GH7CinemaFocusState()
    var opticalFocus: GH7OpticalFocusState?
    var opticalMagnifyActive = false
    var opticalMagnifySupported = false
    var recordingStart: Date?
    var videoShutterMode = false
    var fixedTime: Date?
    var error: String?
    var logs: [GH7ControlLogEntry] = []
    var logURL: URL?

    var streaming: Bool { phase == .streaming }
    var canChooseLiveViewQuality: Bool {
        streaming && recordingStart == nil && !menu && previewIsMenu != true &&
            cardBrowsePhase == .idle && !switchingQuality && !liveViewQualities.isEmpty
    }
    var previewIsMenu: Bool? { frame.map { $0.width == 960 && $0.height == 640 } }

    func latestMenuLog(opens: Bool) -> GH7ControlLogEntry? {
        logs.last { $0.opcode == "0x9416" && $0.params == [opens ? 0x09000021 : 0x09000022] }
    }
    var hasLogWarning: Bool { error != nil || logs.contains { $0.error != nil } }

    static let empty = Self()

    @MainActor init(session: GH7MacControlSession) {
        phase = session.phase
        model = session.device?.model
        firmware = session.device?.deviceVersion
        frame = session.frame
        fps = session.fps
        recordingFormat = session.recordingFormat
        recordingCatalog = session.recordingCatalog
        recordingFilter = session.recordingFilter
        switchingRecordingFormat = session.switchingRecordingFormat
        recordingFormatNotice = session.recordingFormatNotice
        canChangeRecordingFormat = session.canChangeRecordingFormat
        previewRTTMilliseconds = session.previewRTTMilliseconds
        previewJPEGBytes = session.previewJPEGBytes
        audioLevel = session.audioLevel
        usbMode = session.usbMode
        liveViewTLVTags = session.liveViewTLVTags
        liveViewQualities = session.liveViewQualities
        currentLiveViewQuality = session.currentLiveViewQuality
        switchingQuality = session.switchingQuality
        cardBrowsePhase = session.cardBrowsePhase
        parameters = session.parameters
        capabilities = session.capabilities
        body = session.bodyState
        menu = session.menuIsOpen
        workflow = session.workflowSnapshot
        cinemaFocus = session.cinemaFocus
        opticalFocus = session.opticalFocus
        opticalMagnifyActive = session.opticalMagnifyActive
        opticalMagnifySupported = true
        recordingStart = session.recordingStartedAt
        videoShutterMode = session.videoShutterMode
        error = session.lastError
        logs = session.recentLogs
        logURL = session.logURL
    }

    init() {}
}

enum CinemaParameter: String, CaseIterable {
    case shutter = "SHUTTER"
    case iris = "IRIS"
    case iso = "ISO"
    case whiteBalance = "WB"

    var title: String {
        switch self {
        case .shutter: return "快门"
        case .iris: return "光圈"
        case .iso: return "感光度"
        case .whiteBalance: return "白平衡"
        }
    }

    func keys(in capabilities: [GH7ControlParameter: GH7Capability]) -> [GH7ControlParameter] {
        switch self {
        case .shutter: return [.shutterAngle, .shutterSpeed].filter { capabilities[$0]?.choices.isEmpty == false }
        case .iris: return [.aperture]
        case .iso: return [.iso]
        case .whiteBalance: return [.whiteBalance, .colorTemperature]
        }
    }

    func adjustableKeys(in capabilities: [GH7ControlParameter: GH7Capability]) -> [GH7ControlParameter] {
        keys(in: capabilities).filter { capabilities[$0]?.choices.isEmpty == false }
    }

    func lockNotice(in capabilities: [GH7ControlParameter: GH7Capability]) -> String? {
        guard adjustableKeys(in: capabilities).isEmpty else { return nil }
        switch self {
        case .shutter:
            return "相机当前未提供可调快门档位。可在机身切到手动（M）模式，确认快门单位后重新读取档位。"
        case .iris:
            return "相机当前未提供可调光圈档位。可在机身切到手动（M）模式，并检查镜头光圈环是否允许机身控制，再重新读取档位。"
        case .iso:
            return "相机当前未提供可调 ISO 档位。可在机身切到手动（M）模式并检查 ISO 设置，再重新读取档位。"
        case .whiteBalance:
            return "相机当前未提供可调白平衡档位。可在机身检查拍摄模式和白平衡设置，再重新读取档位。"
        }
    }

    func readout(_ values: [GH7ControlParameter: UInt32],
                 capabilities: [GH7ControlParameter: GH7Capability]) -> (value: String, detail: String?) {
        switch self {
        case .shutter:
            let active = keys(in: capabilities)
            let preferSpeed = active == [.shutterSpeed]
            let angle = values[.shutterAngle].map { CinemaReadout.value(.shutterAngle, $0) }
            if !preferSpeed, let angle, angle != "—" { return (angle, nil) }
            return (values[.shutterSpeed].map { CinemaReadout.value(.shutterSpeed, $0) } ?? "—", nil)
        case .iris: return (values[.aperture].map { CinemaReadout.value(.aperture, $0) } ?? "—", nil)
        case .iso: return (values[.iso].map { CinemaReadout.value(.iso, $0) } ?? "—", nil)
        case .whiteBalance:
            let mode = values[.whiteBalance].map { CinemaReadout.value(.whiteBalance, $0) }
            if let mode, mode.hasPrefix("K"), let temperature = values[.colorTemperature], temperature > 0,
               temperature < 0xfffe {
                return (GH7ControlParameter.colorTemperature.label(temperature), mode)
            }
            return (mode ?? "—", nil)
        }
    }
}

enum CinemaReadout {
    static func value(_ parameter: GH7ControlParameter, _ raw: UInt32) -> String {
        switch parameter {
        case .shutterSpeed:
            guard raw != 0, raw < UInt32.max - 1 else { return "—" }
            // The high bit marks long exposures in milliseconds. Other values are 1000 × the denominator.
            let number = Double(raw & 0x7fff_ffff) / 1_000
            let string = number.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
                .grouping(.never).precision(.fractionLength(0...3)))
            return raw & 0x8000_0000 == 0 ? "1/\(string)" : "\(string)″"
        case .shutterAngle:
            guard (1...36_000).contains(raw) else { return "—" }
            return parameter.label(raw)
        case .aperture:
            return raw < 0xfffe ? parameter.label(raw) : "—"
        case .whiteBalance:
            return parameter.label(raw).replacingOccurrences(of: "色温", with: "")
        default:
            return parameter.label(raw)
        }
    }

    static func timecode(_ seconds: Int) -> String {
        let value = max(0, seconds)
        return String(format: "%02d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
    }

    static func shootingTimecode(elapsed: Double, fpsLabel: String?) -> String {
        let rate = fpsLabel.flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 && $0 <= 1200 ? $0 : nil } ?? 30
        let seconds = elapsed.isFinite ? min(max(0, elapsed), 359_999) : 0
        let nominal = max(1, Int(rate.rounded()))
        let frames = Int((seconds * rate).rounded(.down))
        return "\(timecode(frames / nominal)):" + String(format: "%02d", frames % nominal)
    }

    static func remaining(_ raw: UInt32?) -> String {
        guard let raw, raw < UInt32.max - 1 else { return "—" }
        return raw < 60 ? "\(raw)s" : "\(raw / 60)m"
    }

    static func adjacent(in choices: [UInt32], selected: UInt32?, offset: Int) -> UInt32? {
        guard let selected, let index = choices.firstIndex(of: selected) else { return nil }
        let target = index + offset
        return choices.indices.contains(target) ? choices[target] : nil
    }
}

enum CinemaGuide: Int, CaseIterable {
    case off, thirds, scope, safe, cross, video

    var next: Self { Self(rawValue: (rawValue + 1) % 4) ?? .off }

    var label: String {
        switch self {
        case .off: return "关闭"
        case .thirds: return "三分构图线"
        case .scope: return "2.39:1 电影遮幅"
        case .safe: return "90% 安全框"
        case .cross: return "中心十字"
        case .video: return "16:9 取景框"
        }
    }

    func area(in image: CGRect) -> CGRect {
        switch self {
        case .off, .thirds, .cross: return image
        case .scope:
            let width = min(image.width, image.height * 2.39)
            let height = width / 2.39
            return CGRect(x: image.midX - width / 2, y: image.midY - height / 2, width: width, height: height)
        case .video:
            let width = min(image.width, image.height * (16.0 / 9))
            let height = width * (9.0 / 16)
            return CGRect(x: image.midX - width / 2, y: image.midY - height / 2, width: width, height: height)
        case .safe:
            return image.insetBy(dx: image.width * 0.05, dy: image.height * 0.05)
        }
    }
}

enum CinemaPanel: Equatable {
    case dial(CinemaParameter), focus, peaking, recordingFormat, workflow(GH7WorkflowDrawer)
}

enum CinemaRailPanelAnchor: Hashable {
    case guides, peaking

    var alignsTop: Bool { self == .guides }
}

extension CinemaPanel {
    var railAnchor: CinemaRailPanelAnchor? {
        switch self {
        case .workflow(.guides): return .guides
        case .peaking: return .peaking
        default: return nil
        }
    }
}

enum CinemaShortcut: Equatable {
    case clean, menu, guides, focus, afOneshot, farSlow, nearSlow, farFast, nearFast, peaking, loupe, escape

    init?(characters: String, shift: Bool, usesSystemModifier: Bool) {
        guard !usesSystemModifier else { return nil }
        switch characters.lowercased() {
        case "h": self = .clean
        case "m": self = .menu
        case "g": self = .guides
        case "f": self = .focus
        case "a": self = .afOneshot
        case "p": self = .peaking
        case "z": self = .loupe
        case "[": self = shift ? .farFast : .farSlow
        case "]": self = shift ? .nearFast : .nearSlow
        case "{": self = .farFast
        case "}": self = .nearFast
        case "\u{1b}": self = .escape
        default: return nil
        }
    }
}

enum CinemaPreviewTap: Equatable {
    case none
    case dismissDial
    case menu(GH7TouchPoint)
    case autofocus(GH7TouchPoint)

    var controlAction: GH7ControlAction? {
        switch self {
        case .none, .dismissDial: return nil
        case let .menu(point): return .touch(point)
        case let .autofocus(point): return .touchAF(point)
        }
    }

    static func route(streaming: Bool, menuIsOpen: Bool, panel: CinemaPanel?, point: GH7TouchPoint?) -> Self {
        guard streaming else { return .none }
        if panel == .recordingFormat || panel == .peaking { return .dismissDial }
        if case .workflow = panel { return .dismissDial }
        if menuIsOpen { return point.map(Self.menu) ?? .none }
        if case .dial = panel { return .dismissDial }
        return point.map(Self.autofocus) ?? .none
    }
}

struct CinemaInteraction {
    var panel: CinemaPanel?
    var guide = CinemaGuide.off
    var clean = false

    mutating func toggle(_ newPanel: CinemaPanel) {
        if clean { clean = false }
        panel = GH7MonitorFeedback.toggledPanel(newPanel, current: panel)
    }

    @discardableResult mutating func apply(_ key: CinemaShortcut) -> Bool {
        switch key {
        case .clean:
            clean.toggle()
            panel = nil
        case .guides: guide = guide.next
        case .focus: toggle(.focus)
        case .escape:
            guard panel != nil else { return false }
            panel = nil
        default: return false
        }
        return true
    }

    mutating func disconnect() {
        panel = nil
    }
}

enum CinemaWorkspace: String, CaseIterable, Identifiable {
    case camera = "摄影机"
    case media = "媒体"
    case body = "机身"
    case settings = "设置"
    var id: Self { self }

    var icon: String {
        switch self {
        case .camera: return "video"
        case .media: return "play.rectangle"
        case .body: return "camera.aperture"
        case .settings: return "gearshape"
        }
    }
}

struct CinemaNavigationState {
    private(set) var workspace: CinemaWorkspace
    private(set) var unreadMedia = false
    private var newestTake: UUID?

    init(workspace: CinemaWorkspace = .camera) { self.workspace = workspace }

    mutating func select(_ workspace: CinemaWorkspace) {
        self.workspace = workspace
        if workspace == .media { unreadMedia = false }
    }

    mutating func observeNewestTake(_ id: UUID?) {
        guard let id, id != newestTake else { return }
        newestTake = id
        unreadMedia = workspace != .media
    }
}

enum CinemaPreviewPress {
    static func isTapMovement(_ movement: CGSize) -> Bool {
        hypot(movement.width, movement.height) <= 10
    }
}

struct CinemaRecordingSelection: Equatable {
    var resolution: GH7RecordingResolution?
    var rateRaw: UInt32?

    func resolutions(in catalog: GH7RecordingFormatCatalog) -> [GH7RecordingResolution] {
        var seen = Set<GH7RecordingResolution>()
        return catalog.entries.map(\.resolution).filter { seen.insert($0).inserted }.sorted { $0.area > $1.area }
    }

    func rates(in catalog: GH7RecordingFormatCatalog) -> [UInt32] {
        Set(catalog.entries.filter { $0.resolution == resolution }.map(\.rateRaw)).sorted {
            let lhs = $0 & 0x7fff_ffff
            let rhs = $1 & 0x7fff_ffff
            return lhs == rhs ? $0 > $1 : lhs < rhs
        }
    }

    func filtered(in catalog: GH7RecordingFormatCatalog) -> [GH7RecordingFormatEntry] {
        catalog.entries.filter { $0.resolution == resolution && $0.rateRaw == rateRaw }
    }

    mutating func sync(with catalog: GH7RecordingFormatCatalog, reset: Bool = false) {
        let choices = resolutions(in: catalog)
        if reset || !choices.contains(where: { $0 == resolution }) {
            resolution = catalog.current?.resolution ?? choices.first
        }
        let rates = rates(in: catalog)
        if reset || !rates.contains(where: { $0 == rateRaw }) {
            rateRaw = catalog.current.map(\.rateRaw).flatMap { rates.contains($0) ? $0 : nil } ?? rates.first
        }
    }
}

struct CinemaFocusBookmarkControls {
    let slot: GH7FocusBookmarkSlot
    let focus: GH7CinemaFocusState

    var stored: Bool { focus.bookmarks[slot] != nil }
    var active: Bool {
        if let target = focus.rackTargetSlot { return target == slot }
        return focus.bookmarks[slot].map { $0 == focus.currentPosition } ?? false
    }
    var primaryAction: GH7ControlAction { stored ? .focusRack(slot) : .focusSetBookmark(slot) }
    var overwriteAction: GH7ControlAction { .focusSetBookmark(slot) }
    var clearAction: GH7ControlAction { .focusClearBookmark(slot) }
    func showsDelete(hovered: Bool) -> Bool { stored && hovered }

    static var farFocus: GH7ControlAction { .focusScrubPosition(GH7FocusEncoderScale.travel.upperBound) }
}

struct CinemaFocusShortcutPolicy {
    enum EscapeAction: Equatable { case stopRack, closeAI }

    let focus: GH7CinemaFocusState
    let usbControllable: Bool
    let aiExpanded: Bool

    func rackSlot(for number: Int) -> GH7FocusBookmarkSlot? {
        guard usbControllable, focus.isManualFocusMode,
              (1...GH7FocusBookmarkSlot.allCases.count).contains(number) else { return nil }
        let slot = GH7FocusBookmarkSlot.allCases[number - 1]
        return focus.visibleBookmarkSlots.contains(slot) && focus.bookmarks[slot] != nil ? slot : nil
    }

    var escapeAction: EscapeAction? {
        if focus.isRacking { return .stopRack }
        return aiExpanded ? .closeAI : nil
    }
}


enum CinemaCardPagination {
    static func automaticTrigger(filter: GH7CardMediaFilter, objectCount: Int) -> Int? {
        filter == .all ? objectCount : nil
    }
}
