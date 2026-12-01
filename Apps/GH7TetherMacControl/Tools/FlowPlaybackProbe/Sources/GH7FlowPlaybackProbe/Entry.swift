import AppKit
import Darwin
import FlowPlaybackKit
import Foundation
import GH7MacLabKit

@main enum Entry {
    private static let usage = """
    GH7FlowPlaybackProbe --dry-run [--output-dir <目录>]
    GH7FlowPlaybackProbe --stage2 [--output-dir <目录>]
    GH7FlowPlaybackProbe --after-rec [秒数] [--output-dir <目录>]
    GH7FlowPlaybackProbe --verify-flow-playback [--allow-test-record] [--record-seconds <秒数>] [--clip-handle <u32> [--clip-name <名称> --clip-id <ID>]] [--output-dir <目录>]
    GH7FlowPlaybackProbe --passive-play [秒数] [--output-dir <目录>]
    停录监控默认 20 秒，被动模式默认 12 秒。仅显式选择硬件模式才访问 USB。
    """

    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args == ["--help"] || args == ["-h"] {
            print(usage)
            return
        }
        guard let (mode, path) = parse(args) else {
            fputs(usage + "\n", stderr)
            exit(2)
        }
        do {
            let output = try PlaybackReport.outputDirectory(path: path)
            if mode == .dryRun {
                let report = try PlaybackProbe.dryRun()
                try PlaybackReport.prepareOutput(output)
                try export(report, to: output)
                return
            }
            try SigningPreflight.validateOwnExecutable()
            try PlaybackReport.prepareOutput(output)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let probe = PlaybackProbe(mode: mode, output: output)
            let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler { Task { @MainActor in probe.interrupt() } }
                source.resume()
                return source
            }
            Task { @MainActor in
                let report = await probe.run()
                for source in signals { source.cancel() }
                do {
                    try export(report, to: output)
                    exit(report.status == "complete" ? 0 : report.status == "interrupted" ? 130 : 1)
                } catch { fail(error) }
            }
            app.run()
        } catch { fail(error) }
    }

    private static func parse(_ arguments: [String]) -> (PlaybackMode, String?)? {
        var args = arguments[...]
        let mode: PlaybackMode
        switch args.popFirst() {
        case "--dry-run": mode = .dryRun
        case "--stage2": mode = .stage2
        case "--verify-flow-playback":
            return PlaybackMode.parseFlowVerification(args)
        case "--after-rec", "--passive-play":
            let afterRec = arguments.first == "--after-rec"
            var seconds: Double = afterRec ? 20 : 12
            if let first = args.first, !first.hasPrefix("--") {
                guard let duration = Double(first), duration.isFinite, duration > 0 else { return nil }
                args.removeFirst()
                seconds = duration
            }
            mode = afterRec ? .afterRec(seconds: seconds) : .passive(seconds: seconds)
        default: return nil
        }
        if args.isEmpty { return (mode, nil) }
        guard args.count == 2, args.popFirst() == "--output-dir", let path = args.first, !path.isEmpty,
              !path.hasPrefix("--") else { return nil }
        return (mode, path)
    }

    private static func export(_ report: PlaybackReport, to directory: URL) throws {
        try report.write(to: directory)
        print("PLAYBACK_PROBE_STATUS=\(report.status)")
        print("PLAYBACK_PROBE_JSON=\(directory.appendingPathComponent("playback-probe.json").path)")
        print("PLAYBACK_PROBE_MARKDOWN=\(directory.appendingPathComponent("playback-probe-report.md").path)")
        fflush(stdout)
    }

    private static func fail(_ error: Error) -> Never {
        fputs("PLAYBACK_PROBE_ERROR: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}
