import AppKit
import CardProbeKit
import Darwin
import Foundation
import GH7MacLabKit

@main enum ProbeEntry {
    private static let authorizedDirectory = "/private/tmp/GH7TetherMacControl/card-probe-12a"

    private static let videoDirectory = "/private/tmp/GH7TetherMacControl/card-probe-12c"
    private static let hiddenDoorsDirectory = "/private/tmp/GH7TetherMacControl/card-probe-12d"

    private static let qualityDirectory = "/private/tmp/GH7TetherMacControl/lv-quality-13a"

    private static let qualityRetestDirectory = "/private/tmp/GH7TetherMacControl/lv-quality-13ar"

    private static let recordingFormatDirectory = "/private/tmp/GH7TetherMacControl/rec-format-15a"

    private static let recordingRetestDirectory = "/private/tmp/GH7TetherMacControl/rec-format-15ar"

    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--offline-app-audit"] || args == ["--offline", "--offline-app-audit"] {
            do {
                try SigningPreflight.validateOwnExecutable()
                let report = [
                    "transportInstances": ICCReadOnlyTransport.transportInstances,
                    "deviceBrowsers": ICCReadOnlyTransport.browserInstances,
                    "hardwareRequests": ICCReadOnlyTransport.hardwareRequests
                ]
                guard report.values.allSatisfy({ $0 == 0 }) else { exit(1) }
                let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs("OFFLINE_CARD_PROBE_AUDIT_FAILED: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }
        let video = args == ["--video-discovery-readonly", videoDirectory]
        let hiddenDoors = args == ["--mov-hidden-doors-readonly", hiddenDoorsDirectory]
        let quality = args == ["--live-view-quality-probe", qualityDirectory]
        let qualityRetest = args == ["--probe-lv-quality-13ar"] ||
            args == ["--probe-lv-quality-13ar", qualityRetestDirectory]
        let recoverRecordingFormat = args == ["--recover-rec-format-15a"]
        let recordingFormat = args == ["--probe-rec-format-15a"] ||
            args == ["--probe-rec-format-15a", recordingFormatDirectory]
        let recordingRetest = args == ["--probe-rec-format-15ar"] ||
            args == ["--probe-rec-format-15ar", recordingRetestDirectory]
        guard recordingRetest || recoverRecordingFormat || recordingFormat || qualityRetest || quality || hiddenDoors || video || args == ["--card-probe-readonly", authorizedDirectory] else {
            print("Usage: GH7ReadOnlyCardProbe --card-probe-readonly \(authorizedDirectory) | --video-discovery-readonly \(videoDirectory) | --mov-hidden-doors-readonly \(hiddenDoorsDirectory) | --live-view-quality-probe \(qualityDirectory) | --probe-lv-quality-13ar | --probe-rec-format-15a | --probe-rec-format-15ar")
            if !args.isEmpty { exit(2) }
            return
        }

        do {
            try SigningPreflight.validateOwnExecutable()
            let baseline: MOVProbeBaseline?
            if hiddenDoors {
                guard let url = Bundle.main.url(forResource: "12c-card1-baseline", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let decoded = try JSONDecoder().decode(MOVProbeBaseline.self, from: Data(contentsOf: url))
                guard decoded.handles.count == 52, Set(decoded.handles).count == 52 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                baseline = decoded
            } else { baseline = nil }
            let recovery: RecordingFormatRecoveryBaseline?
            if recoverRecordingFormat {
                guard let url = Bundle.main.url(forResource: "15a-recovery-baseline", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                recovery = try JSONDecoder().decode(RecordingFormatRecoveryBaseline.self, from: Data(contentsOf: url))
            } else { recovery = nil }
            let directory = recordingRetest ? recordingRetestDirectory : recordingFormat || recoverRecordingFormat ? recordingFormatDirectory : qualityRetest ? qualityRetestDirectory : quality ? qualityDirectory : hiddenDoors ? hiddenDoorsDirectory : video ? videoDirectory : authorizedDirectory
            let name = recordingRetest ? "rec-format-15ar" : recoverRecordingFormat ? "rec-format-recovery" : recordingFormat ? "rec-format-report" : qualityRetest ? "quality-report-13ar" : quality ? "quality-report" : hiddenDoors ? "mov-hidden-doors" : video ? "video-discovery" : "probe"
            let journal = try ProbeJournal(directory: URL(fileURLWithPath: directory, isDirectory: true),
                reportName: recordingRetest || recoverRecordingFormat || recordingFormat || qualityRetest || quality || hiddenDoors || video ? name + ".json" : "probe-report.json",
                logName: name + ".ndjson")
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                let transport = ICCReadOnlyTransport(qualityProbe: quality || qualityRetest, recordingFormatProbe: recordingRetest || recordingFormat || recoverRecordingFormat)
                do {
                    let completed: Bool
                    if recordingRetest || recordingFormat || recoverRecordingFormat {
                        let report = await RecordingFormatProbe(transport: transport, emit: journal.append)
                            .run(recovery: recovery, retest: recordingRetest)
                        try journal.finish(report)
                        completed = report.safeCompletion
                    } else if qualityRetest {
                        let report = await LVQualityRetest(transport: transport, emit: journal.append).run()
                        try journal.finish(report)
                        completed = report.pass
                    } else if quality {
                        let report = await LVQualityProbe(transport: transport, emit: journal.append).run()
                        try journal.finish(report)
                        completed = report.allTiersComplete && report.restoreConfirmed && report.cleanClose
                    } else if let baseline {
                        let report = await MOVHiddenDoorsProbe(transport: transport, baseline: baseline, emit: journal.append).run()
                        try journal.finish(report)
                        completed = report.scanComplete && report.cleanClose
                    } else if video {
                        let report = await VideoDiscoveryProbe(transport: transport, emit: journal.append).run()
                        try journal.finish(report)
                        completed = report.scanComplete && report.cleanClose
                    } else {
                        let report = await CardProbe(transport: transport, emit: journal.append).run()
                        try journal.finish(report)
                        completed = report.status != "incomplete"
                    }
                    print("READONLY_CARD_PROBE_REPORT=\(journal.reportURL.path)")
                    fflush(stdout)
                    exit(completed ? 0 : 1)
                } catch {
                    fputs("READONLY_CARD_PROBE_EXPORT_FAILED: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            app.run()
        } catch {
            fputs("READONLY_CARD_PROBE_PREFLIGHT_FAILED: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

@MainActor private final class ProbeJournal {
    let reportURL: URL
    private let log: FileHandle
    private let encoder = JSONEncoder()
    private var writeFailure: Error?

    init(directory: URL, reportName: String, logName: String) throws {
        let trusted = directory.standardizedFileURL
        guard trusted.path == trusted.resolvingSymlinksInPath().path else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: trusted, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        reportURL = trusted.appendingPathComponent(reportName)
        guard !FileManager.default.fileExists(atPath: reportURL.path) else { throw CocoaError(.fileWriteFileExists) }
        // The exclusive journal also serves as a one-run reservation.
        let fd = Darwin.open(trusted.appendingPathComponent(logName).path,
                             O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
    }

    func append(_ event: CardProbeEvent) {
        do {
            var line = try encoder.encode(event)
            line.append(10)
            try log.write(contentsOf: line)
        } catch {
            if writeFailure == nil { writeFailure = error }
        }
    }

    func finish(_ report: some Encodable) throws {
        try log.close()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: reportURL, options: .withoutOverwriting)
        if let writeFailure { throw writeFailure }
    }
}
