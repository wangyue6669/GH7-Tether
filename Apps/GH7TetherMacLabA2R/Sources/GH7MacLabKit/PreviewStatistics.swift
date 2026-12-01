import Foundation
import GH7TetherCore

public struct PreviewDistribution: Codable {
    public let count: Int
    public let minimum: Double?
    public let median: Double?
    public let p95: Double?
    public let maximum: Double?
    public init(_ values: [Double]) {
        let sorted=values.filter(\.isFinite).sorted();count=sorted.count
        minimum=sorted.first;maximum=sorted.last
        func percentile(_ p: Double) -> Double? {
            guard !sorted.isEmpty else { return nil }
            return sorted[min(sorted.count-1,max(0,Int(ceil(Double(sorted.count)*p))-1))]
        }
        median=percentile(0.5);p95=percentile(0.95)
    }
}
enum PreviewStatistics {
    static func save(report: ContinuousLiveViewReport, journal: EvidenceJournal) async throws {
        // The raw SDK callback timestamps are distinct from Core end-to-end timing.
        let files=try FileManager.default.contentsOfDirectory(at:journal.folder,includingPropertiesForKeys:nil)
        var usb: [Double]=[]
        for file in files where file.lastPathComponent.hasPrefix("request-") && file.pathExtension == "json" {
            let row=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any] ?? [:]
            guard let index=row["index"] as? Int else { continue }
            let command=try Data(contentsOf:file.deletingLastPathComponent().appendingPathComponent("request-\(index)-command.bin"))
            if try PTPCodec.uint16(command,at:6) == 0x9706,
               let start=row["submittedUptime"] as? Double, let end=row["sdkEntryUptime"] as? Double { usb.append((end-start)*1000) }
        }
        let summary:[String:PreviewDistribution] = [
            "decodedFrameIntervalsMilliseconds":PreviewDistribution(report.decodedFrameIntervalsMilliseconds),
            "usbSDKRequestMilliseconds":PreviewDistribution(usb),
            "coreRequestMilliseconds":PreviewDistribution(report.frames.compactMap(\.requestMilliseconds)),
            "parseMilliseconds":PreviewDistribution(report.frames.compactMap(\.parseMilliseconds)),
            "decodeMilliseconds":PreviewDistribution(report.frames.compactMap(\.decodeMilliseconds))]
        try await journal.save(summary,"distributions.json")
    }
}
