import AppKit
import Darwin
import FlowProbeKit
import Foundation
import GH7MacLabKit

@main enum Entry {
    private static let usage = """
    GH7ReadOnlyFlowProbe --dry-run [--profile baseline|extended] [--output-dir <目录>]
    GH7ReadOnlyFlowProbe --probe [--profile baseline|extended] [--output-dir <目录>]
    默认使用 extended 配置。报告写入 /private/tmp/GH7TetherMacControl/flow-probe/ 下新建报告目录。
    仅 --probe 会访问 USB。Ctrl+C 会请求停止探测并按序收尾。
    """

    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args == ["--help"] || args == ["-h"] {
            print(usage)
            return
        }
        guard let mode = args.first, ["--probe", "--dry-run"].contains(mode),
              let options = parseOptions(args.dropFirst()) else {
            fputs(usage + "\n", stderr)
            exit(2)
        }

        do {
            let directory = try FlowReport.outputDirectory(path: options.output)
            if mode == "--dry-run" {
                try export(FlowProbe.dryRun(profile: options.profile), to: directory)
                return
            }
            try SigningPreflight.validateOwnExecutable()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard !contents.contains("flow-probe.json"), !contents.contains("flow-probe-report.md") else {
                throw CocoaError(.fileWriteFileExists)
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let probe = FlowProbe(profile: options.profile)
            let signals = [SIGINT, SIGTERM].map { signalNumber -> DispatchSourceSignal in
                signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
                source.setEventHandler { Task { @MainActor in probe.interrupt() } }
                source.resume()
                return source
            }
            Task { @MainActor in
                let report = await probe.run()
                for source in signals { source.cancel() }
                do {
                    try export(report, to: directory)
                    exit(report.status == "complete" ? 0 : report.status == "interrupted" ? 130 : 1)
                } catch { fail(error) }
            }
            app.run()
        } catch { fail(error) }
    }

    private static func parseOptions(_ arguments: ArraySlice<String>) -> (profile: FlowProbeProfile, output: String?)? {
        var args = arguments
        var profile: FlowProbeProfile?
        var output: String?
        while let flag = args.popFirst() {
            guard let value = args.popFirst(), !value.isEmpty, !value.hasPrefix("--") else { return nil }
            switch flag {
            case "--profile" where profile == nil:
                guard let selected = FlowProbeProfile(rawValue: value) else { return nil }
                profile = selected
            case "--output-dir" where output == nil: output = value
            default: return nil
            }
        }
        return (profile ?? .extended, output)
    }

    private static func export(_ report: FlowReport, to directory: URL) throws {
        try report.write(to: directory)
        print("FLOW_PROBE_STATUS=\(report.status)")
        print("FLOW_PROBE_JSON=\(directory.appendingPathComponent("flow-probe.json").path)")
        print("FLOW_PROBE_MARKDOWN=\(directory.appendingPathComponent("flow-probe-report.md").path)")
        fflush(stdout)
    }

    private static func fail(_ error: Error) -> Never {
        fputs("FLOW_PROBE_ERROR: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}
