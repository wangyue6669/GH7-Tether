import Foundation
import GH7TetherCore
/// One directory per attempt. Each SDK callback persists raw data before resolving its ticket.
@MainActor public final class EvidenceJournal {
    public let folder: URL
    private var sequence = 0
    private var hashes: [String: String] = [:]
    private var bufferManifest: Bool
    private var manifestDirty = false
    public private(set) var failure: String?
    public init(folder: URL, bufferManifest: Bool = false) throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw LabError.rejected("证据目录已存在，禁止覆盖。") }
        self.folder = folder
        self.bufferManifest = bufferManifest
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var url = folder; var values = URLResourceValues(); values.isExcludedFromBackup = true; try url.setResourceValues(values)
    }
    public func save(_ data: Data, _ name: String) throws {
        guard !name.contains("/"), !name.contains("..") else { throw LabError.rejected("非法证据文件名。") }
        do {
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            hashes[name] = LabJSON.sha(data)
            manifestDirty = true
            if !bufferManifest { try flushManifest() }
        } catch {
            failure = String(describing: error)
            throw error
        }
    }
    public func flushManifest() throws {
        guard manifestDirty else { return }
        do {
            try LabJSON.encoder().encode(hashes).write(to: folder.appendingPathComponent("SHA256.json"), options: .atomic)
            manifestDirty = false
        } catch {
            failure = String(describing: error)
            throw error
        }
    }
    func finish() {
        // Deferred framework callbacks can append evidence after the runner has returned.
        bufferManifest = false
        try? flushManifest()
    }
    public func save<T: Encodable>(_ value: T, _ name: String) throws { try save(LabJSON.encoder().encode(value), name) }
    func saveFirstDeclaredImage(_ image: Data) throws {
        let name = "declared-image.jpg"
        if hashes[name] == nil { try save(image, name) }
    }
    public func record(_ phase: String, fields: [String: String] = [:]) {
        sequence += 1
        let object = JournalRecord(sequence: sequence, phase: phase, date: Date(), uptime: ProcessInfo.processInfo.systemUptime, fields: fields)
        do { try save(object, String(format: "log-%04d.json", sequence)) }
        catch { failure = String(describing: error) }
    }
    private struct JournalRecord: Codable { let sequence: Int; let phase: String; let date: Date; let uptime: Double; let fields: [String: String] }
}
