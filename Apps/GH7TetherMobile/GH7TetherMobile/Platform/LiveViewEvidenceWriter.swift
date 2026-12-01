import Foundation
import CryptoKit

/// Local operator-requested export. No networking, automatic sharing or public raw logs.
actor LiveViewEvidenceWriter {
    private struct Intent: Codable {
        let experimentID: UUID
        let scope: LiveViewAuthorizationScope
        let model: String
        let firmware: String?
        let expectedSerialNumber: String?
        let vendorSession: Bool
        let allowStopAfterUncertainStart: Bool
        let monitorPair: Bool
        let vendorCleanup: Bool
        let humanAuthorizationNote: String
        let expiresAt: Date
    }
    private struct RoundCheckpoint: Codable {
        let roundID: UUID
        let stage: String
        let detail: String
        let experimentID: UUID?
        let recordedAt: Date
        let trace: USBTransportTraceSnapshot
    }
    private func evidenceEncoder() -> JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer(); try container.encode(formatter.string(from: date))
        }
        return encoder
    }
    func writeCheckpoint(roundID: UUID, stage: String, detail: String,
                         experimentID: UUID? = nil, trace: USBTransportTraceSnapshot) throws {
        var folder = URL.documentsDirectory.appending(path: "M1 First Round", directoryHint: .isDirectory)
            .appending(path: roundID.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resources = URLResourceValues(); resources.isExcludedFromBackup = true; try folder.setResourceValues(resources)
        let encoder = evidenceEncoder()
        let record = RoundCheckpoint(roundID: roundID, stage: stage, detail: detail,
            experimentID: experimentID, recordedAt: Date(), trace: trace)
        try encoder.encode(record).write(to: folder.appending(path: stage + ".json"), options: [.atomic, .completeFileProtection])
    }
    func writeObservation(report: FirstFrameObservationReport, trace: USBTransportTraceSnapshot,
                          authorization: FirstFrameObservationAuthorization) throws -> URL {
        var folder = URL.documentsDirectory.appending(path: "M1 Ready Evidence", directoryHint: .isDirectory)
            .appending(path: report.experimentID.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        let encoder = evidenceEncoder(); var hashes: [String: String] = [:]
        func save(_ data: Data, _ name: String) throws {
            try data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtection])
            hashes[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        try save(encoder.encode(report), "observation.json")
        try save(encoder.encode(trace), "usb-trace.json")
        for (i, exchange) in trace.rawExchanges.enumerated() {
            if let data = exchange.command { try save(data, "exchange-\(i)-command.bin") }
            if let data = exchange.response { try save(data, "exchange-\(i)-response.bin") }
            if let data = exchange.inData { try save(data, "exchange-\(i)-inData.bin") }
        }
        for (i, attempt) in report.attempts.enumerated() {
            try save(encoder.encode(attempt), "attempt-\(i + 1).json")
            if let exchange = attempt.exchange {
                try save(exchange.commandData, "attempt-\(i + 1)-command.bin")
                try save(exchange.responseData, "attempt-\(i + 1)-response.bin")
                try save(exchange.inData, "attempt-\(i + 1)-inData.bin")
            }
        }
        for (i, event) in (trace.ptpEvents ?? []).enumerated() {
            if let data = event.packet { try save(data, "ptp-event-\(i).bin") }
        }
        if let image = report.decodedImage { try save(image.encodedImageData, "decoded-source.jpg") }
        try save(Data(authorization.humanAuthorizationNote.utf8), "human-authorization.txt")
        try encoder.encode(hashes).write(to: folder.appending(path: "SHA256.json"), options: [.atomic, .completeFileProtection])
        return folder
    }
    func write(report: LiveViewExperimentReport, trace: USBTransportTraceSnapshot,
               authorization: LiveViewAuthorization, receipt: LiveViewFirstFrameReceipt?) throws -> URL {
        var folder = URL.documentsDirectory.appending(path: "M1 Evidence", directoryHint: .isDirectory)
            .appending(path: report.experimentID.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues(); resourceValues.isExcludedFromBackup = true
        try folder.setResourceValues(resourceValues)
        let encoder = evidenceEncoder()
        var hashes: [String: String] = [:]
        func save(_ data: Data, _ name: String) throws {
            try data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtection])
            hashes[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        try save(encoder.encode(report), "experiment.json")
        try save(encoder.encode(trace), "usb-trace.json")
        try save(encoder.encode(Intent(experimentID: authorization.id, scope: authorization.scope,
            model: authorization.expectedModel, firmware: authorization.expectedFirmware, expectedSerialNumber: authorization.expectedSerialNumber,
            vendorSession: authorization.allowVendorSession, allowStopAfterUncertainStart: authorization.allowStopAfterUncertainStart, monitorPair: authorization.allowMonitorPair, vendorCleanup: authorization.allowVendorCleanup, humanAuthorizationNote: authorization.humanAuthorizationNote,
            expiresAt: authorization.expiresAt)), "operator-intent.json")
        if let receipt { try save(encoder.encode(receipt), "scene-confirmation.json") }
        for (i, exchange) in trace.rawExchanges.enumerated() {
            if let data = exchange.command { try save(data, "exchange-\(i)-command.bin") }
            if let data = exchange.response { try save(data, "exchange-\(i)-response.bin") }
            if let data = exchange.inData { try save(data, "exchange-\(i)-inData.bin") }
        }
        for (i, frame) in trace.rawFrames.enumerated() {
            if let data = frame.command { try save(data, "frame-\(i)-command.bin") }
            if let data = frame.response { try save(data, "frame-\(i)-response.bin") }
            if let data = frame.inData { try save(data, "frame-\(i)-9706.bin") }
        }
        for (i, event) in (trace.ptpEvents ?? []).enumerated() {
            if let packet = event.packet { try save(packet, "ptp-event-\(i).bin") }
        }
        if let image = report.firstDecodedImage {
            try save(image.encodedImageData, "first-decoded-source.jpg")
        }
        try encoder.encode(hashes).write(to: folder.appending(path: "SHA256.json"), options: [.atomic, .completeFileProtection])
        return folder
    }
}
