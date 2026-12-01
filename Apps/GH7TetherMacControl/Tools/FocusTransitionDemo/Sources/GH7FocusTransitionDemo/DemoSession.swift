import AppKit
import Darwin
import FocusDemoCore
import ImageIO
import SwiftUI

enum Preset: String, CaseIterable, Identifiable {
    case a = "A", b = "B", c = "C"
    var id: Self { self }

    var color: Color {
        switch self {
        case .a: Color(red: 0.35, green: 0.83, blue: 0.78)
        case .b: Color(red: 0.99, green: 0.73, blue: 0.41)
        case .c: Color(red: 0.72, green: 0.68, blue: 0.99)
        }
    }
}

struct ResultRow: Identifiable {
    let id = UUID()
    let leg: Int?
    let result: FocusResult
}

@MainActor
final class DemoSession: ObservableObject, FocusIO {
    enum Phase { case disconnected, connecting, ready, closing, cleanupFailed }
    private enum Action {
        case jog(FocusDrive)
        case move([(Preset, Int)], FocusSettings, repeatTest: Bool)
    }

    @Published private(set) var phase = Phase.disconnected
    @Published private(set) var mode: GH7USBMode?
    @Published private(set) var status = "等待连接"
    @Published private(set) var previewStatus = "等待连接"
    @Published private(set) var image: CGImage?
    @Published private(set) var focusBar: Int?
    @Published private(set) var observedRange: ClosedRange<Int>?
    @Published private(set) var presets: [Preset: Int] = [:]
    @Published private(set) var active = false
    @Published private(set) var rows: [ResultRow] = []
    @Published private(set) var statistics: RepeatStatistics?
    @Published private(set) var logIssue: String?
    @Published private(set) var logAvailable = false

    nonisolated static let logURL = URL(fileURLWithPath: "/private/tmp/GH7TetherMacControl/focus-demo/session.ndjson")

    private let engine = FocusTransitionEngine()
    private let log = TransitionLog()
    private var link: ICCCameraLink?
    private var worker: Task<Void, Never>?
    private var action: Action?
    private var stopping = false
    private var stopPending = false
    private var vendorAttempted = false
    private var liveAttempted = false
    private var monitorAttempted = false
    private var motionMayBeActive = false
    private var cleanupCallbacks: [(Bool) -> Void] = []
    private var frameRetry = FrameRetry()
    private var nextIdleFocus = 0.0

    var readyForAction: Bool { phase == .ready && !active && !stopPending }
    var canSet: Bool { readyForAction && focusBar != nil }
    var canStop: Bool { phase == .ready || phase == .closing }
    var canCloseWindow: Bool { worker == nil && link == nil }

    func connect() {
        guard worker == nil, link == nil else { return }
        phase = .connecting
        status = "正在查找 USB GH7…"
        previewStatus = "等待取景首帧"
        engine.reset()
        presets = [:]
        observedRange = nil
        frameRetry = FrameRetry()
        nextIdleFocus = 0
        stopping = false
        stopPending = false
        let camera = ICCCameraLink()
        link = camera
        worker = Task { await run(camera) }
    }

    func save(_ preset: Preset) {
        guard canSet, let focusBar else { return }
        presets[preset] = focusBar
    }

    func clear(_ preset: Preset) {
        guard readyForAction else { return }
        presets.removeValue(forKey: preset)
    }

    func jog(_ command: FocusDrive) { queue(.jog(command)) }

    func go(_ preset: Preset, settings: FocusSettings) {
        guard let target = presets[preset] else { return }
        queue(.move([(preset, target)], settings, repeatTest: false))
    }

    func repeatAB(settings: FocusSettings) {
        guard let a = presets[.a], let b = presets[.b], readyForAction else { return }
        // Start from A. Log the positioning move plus six measured crossings.
        let legs = Array(repeating: [(Preset.b, b), (.a, a)], count: 3).flatMap { $0 }
        rows = []
        statistics = nil
        queue(.move([(.a, a)] + legs, settings, repeatTest: true))
    }

    func stop() {
        guard canStop else { return }
        engine.requestStop()
        if phase == .closing { return }
        action = nil
        stopPending = true
        active = true
        status = "正在停止对焦…"
    }

    func disconnect(then completion: ((Bool) -> Void)? = nil) {
        guard let link else {
            completion?(true)
            return
        }
        if let completion { cleanupCallbacks.append(completion) }
        stopping = true
        engine.requestStop()
        action = nil
        phase = .closing
        status = "正在停止对焦与取景…"
        if worker == nil { worker = Task { await shutDown(link, sessionIssue: nil) } }
    }

    private func queue(_ action: Action) {
        guard readyForAction else { return }
        engine.prepareTransition()
        active = true
        self.action = action
    }

    private func run(_ camera: ICCCameraLink) async {
        var issue: String?
        do {
            try await camera.open { self.stopping }
            try checkClosing()
            mode = camera.mode
            vendorAttempted = true
            do { try await camera.checked(.vendorOpen) }
            catch let error as CameraError {
                if case .rejected = error { vendorAttempted = false }
                throw error
            }
            try checkClosing()
            liveAttempted = true
            try await camera.checked(.liveOn)
            try checkClosing()
            monitorAttempted = true
            let monitor = try await camera.exchange(.monitorOn)
            // Optional when the monitor is already active.
            monitorAttempted = monitor.code == 0x2001
            try checkClosing()
            phase = .ready
            status = "相机已连接"

            while !stopping {
                if stopPending {
                    stopPending = false
                    var message = "STOP 已确认"
                    do { try await drive(.stop) }
                    catch let error as CameraError where error.isDefinitiveFocusRejection && !motionMayBeActive {
                        message = "STOP 被相机拒绝 · \(error.localizedDescription)"
                    }
                    if !stopping && !stopPending { status = message }
                    active = stopPending
                    nextIdleFocus = 0
                    continue
                }
                if let pending = action {
                    action = nil
                    switch pending {
                    case .jog(let command): try await runJog(command)
                    case .move(let positions, let settings, let repeatTest):
                        try await runMoves(positions, settings: settings, repeatTest: repeatTest)
                    }
                    active = stopPending
                    nextIdleFocus = 0
                    continue
                }
                if uptime >= nextIdleFocus {
                    nextIdleFocus = uptime + 0.180
                    do { _ = try await readFocus() }
                    catch CameraError.rejected(_, _) { focusBar = nil }
                    catch CameraError.malformed(_) { focusBar = nil }
                }
                if stopping || stopPending { continue }
                try await pullFrameIfDue()
                try await Task.sleep(for: .milliseconds(8))
            }
        } catch is CancellationError {
            // Closing during discovery leaves the browser to shutDown.
        } catch {
            issue = error.localizedDescription
        }
        await shutDown(camera, sessionIssue: issue)
    }

    private func runJog(_ command: FocusDrive) async throws {
        let ends = uptime + ((command == .nearFast || command == .farFast) ? 0.340 : 0.155)
        status = "手动微调"
        do { try await drive(command) }
        catch let error as CameraError where error.isDefinitiveFocusRejection && !motionMayBeActive {
            if !stopping && !stopPending { status = "镜头驱动被拒绝 · \(error.localizedDescription)" }
            return
        }
        while uptime < ends && !stopPending && !stopping {
            try await pullFrameIfDue()
            try await Task.sleep(for: .milliseconds(8))
        }
        try await drive(.stop)
        if !stopping && !stopPending { status = "微调完成 · STOP 已确认" }
    }

    private func runMoves(_ positions: [(Preset, Int)], settings: FocusSettings, repeatTest: Bool) async throws {
        var measured: [FocusResult] = []
        for (index, (preset, target)) in positions.enumerated() {
            if stopping || stopPending { break }
            let leg = repeatTest && index > 0 ? index : nil
            let destination = repeatTest && index == 0 ? "A（测试起点）" : preset.rawValue
            status = leg.map { "往返测试 \($0)/6 · → \(preset.rawValue)" } ?? "拉焦 → \(destination)"
            let result = await engine.run(destination: destination, target: target, settings: settings, io: self)
            rows.append(ResultRow(leg: leg, result: result))
            if rows.count > 40 { rows.removeFirst() }
            if leg != nil {
                measured.append(result)
                statistics = RepeatStatistics(results: measured)
            }
            do {
                try await log.append(result)
                logAvailable = true
                logIssue = nil
            } catch {
                logIssue = error.localizedDescription
            }
            if !stopping && !stopPending {
                status = repeatTest && index == 6 && result.outcome == .reached
                    ? "三趟往返测试完成" : (result.issue ?? result.outcome.label)
            }
            guard result.stopConfirmed || !motionMayBeActive else {
                throw CameraError.unavailable(result.issue ?? "拉焦结束，STOP 未确认")
            }
            if result.outcome != .reached { break }
        }
    }

    private func checkClosing() throws {
        if stopping { throw CancellationError() }
    }

    private var uptime: Double { ProcessInfo.processInfo.systemUptime }

    func readFocus() async throws -> Int {
        guard let link else { throw CameraError.disconnected }
        let value = try GH7Wire.focusBar(await link.checked(.focusBar))
        focusBar = value
        let range = observedRange ?? value...value
        let updated = min(range.lowerBound, value)...max(range.upperBound, value)
        if updated != observedRange { observedRange = updated }
        return value
    }

    func drive(_ command: FocusDrive) async throws {
        guard let link else { throw CameraError.disconnected }
        if command == .stop {
            // A logical timeout does not free the physical ICC lane.
            guard await link.drain() else { throw CameraError.busy }
            try await link.checked(.focus(.stop))
            motionMayBeActive = false
            return
        }
        let wasMoving = motionMayBeActive
        motionMayBeActive = true
        do { try await link.checked(.focus(command)) }
        catch let error as CameraError where error.isDefinitiveFocusRejection {
            motionMayBeActive = wasMoving
            throw error
        }
    }

    func pullFrameIfDue() async throws {
        guard !stopping, !stopPending, frameRetry.isDue(at: uptime) else { return }
        guard let link else { throw CameraError.disconnected }
        let reply = try await link.exchange(.frame)
        if stopping || stopPending { return }
        let time = uptime
        if frameRetry.shouldRetry(response: reply.code, at: time) {
            markPreviewWaiting(String(format: "等待取景 · 0x%04X，自动重试", reply.code), at: time)
            return
        }
        guard reply.code == 0x2001 else { throw CameraError.rejected(GH7Operation.frame.opcode, reply.code) }
        do {
            if let jpeg = try GH7Wire.jpeg(reply.data),
               let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
               let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                image = decoded
                frameRetry.receivedFrame(at: time)
                if previewStatus != "实时取景" { previewStatus = "实时取景" }
            } else {
                frameRetry.deferFrame(at: time)
                markPreviewWaiting("等待有效图像，自动重试", at: time)
            }
        } catch {
            frameRetry.deferFrame(at: time)
            markPreviewWaiting(error.localizedDescription, at: time)
        }
    }

    private func markPreviewWaiting(_ description: String, at time: Double) {
        if let last = frameRetry.lastFrameAt, time - last < 0.45 { return }
        if previewStatus != description { previewStatus = description }
    }

    private func shutDown(_ camera: ICCCameraLink, sessionIssue: String?) async {
        phase = .closing
        var failures: [String] = []
        var canCloseICC = !vendorAttempted
        var stopWarning: String?
        if vendorAttempted {
            do { try await stopForShutdown() }
            catch {
                let message = "STOP 未确认：\(error.localizedDescription)"
                if motionMayBeActive { failures.append(message) }
                else { stopWarning = message }
            }
            if !motionMayBeActive {
                canCloseICC = true
                if monitorAttempted, await cleanup(.monitorOff, name: "停止监看", camera: camera, failures: &failures) {
                    monitorAttempted = false
                }
                if liveAttempted, await cleanup(.liveOff, name: "停止取景", camera: camera, failures: &failures) {
                    liveAttempted = false
                }
                if await cleanup(.vendorClose, name: "关闭 GH7 控制会话", camera: camera, failures: &failures) {
                    vendorAttempted = false
                }
            }
        }
        if canCloseICC || !camera.hasOpenSession {
            do { try await camera.close() }
            catch { failures.append("关闭 ICC 会话：\(error.localizedDescription)") }
        }
        if camera.isClosed {
            link = nil
            mode = nil
            image = nil
            focusBar = nil
            vendorAttempted = false
            motionMayBeActive = false
            monitorAttempted = false
            liveAttempted = false
            previewStatus = "等待连接"
            phase = .disconnected
        } else {
            phase = .cleanupFailed
        }
        active = false
        action = nil
        stopPending = false
        let errors = [sessionIssue, stopWarning].compactMap { $0 } + failures
        let messages = (camera.isClosed ? ["已断开"] : []) + errors
        status = messages.joined(separator: "；")
        worker = nil
        let callbacks = cleanupCallbacks
        cleanupCallbacks.removeAll()
        for callback in callbacks { callback(camera.isClosed && failures.isEmpty) }
    }

    private func stopForShutdown() async throws {
        do { try await drive(.stop) }
        catch CameraError.rejected(_, 0x2019) {
            try await Task.sleep(for: .milliseconds(75))
            try await drive(.stop)
        }
    }

    private func cleanup(_ operation: GH7Operation, name: String, camera: ICCCameraLink,
                         failures: inout [String]) async -> Bool {
        do {
            guard await camera.drain() else { throw CameraError.busy }
            let reply = try await camera.exchange(operation)
            if reply.code == 0x2019 {
                try await Task.sleep(for: .milliseconds(75))
                try await camera.checked(operation)
                return true
            }
            guard reply.code == 0x2001 else { throw CameraError.rejected(operation.opcode, reply.code) }
            return true
        } catch {
            failures.append("\(name) 未确认：\(error.localizedDescription)")
            return false
        }
    }
}

private actor TransitionLog {
    func append(_ transition: FocusResult) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(transition)
        line.append(0x0a)
        let url = DemoSession.logURL
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, LOCK_EX) == 0 else { throw posixError() }
        defer { flock(descriptor, LOCK_UN) }
        try file.write(contentsOf: line)
    }

    private func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
