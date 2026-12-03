import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum GH7CardStreamingError: LocalizedError {
    case offsetTooLarge, unavailableSize, invalidRange, incompleteBlock, noEmbeddedPreview, undecodableImage, imageTooLarge

    var errorDescription: String? {
        switch self {
        case .offsetTooLarge: return "这段视频太大，请导出原片后播放。"
        case .unavailableSize: return "相机未提供原片大小，请使用「导出原片」。"
        case .invalidRange: return "无法从此位置读取素材，请重试。"
        case .incompleteBlock: return "素材未读取完整，请重试或导出原片。"
        case .noEmbeddedPreview: return "未找到内嵌高清预览，可导出原片查看。"
        case .undecodableImage: return "无法解码照片，可导出原片查看。"
        case .imageTooLarge: return "照片太大，请导出原片后查看。"
        }
    }
}

public actor GH7CardPartialChunkCache {
    public static let blockBytes = 524_288
    public static let capacityBytes = 24 * 1_024 * 1_024
    public typealias Fetch = @Sendable (UInt32, UInt64, Int) async throws -> Data

    private struct Key: Hashable { let handle: UInt32; let offset: UInt64 }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Data, Error>]
    }

    private let capacity: Int
    private var chunks: [Key: Data] = [:]
    private var order: [Key] = []
    private var flights: [Key: Flight] = [:]
    private(set) var bytesStored = 0

    public init(capacityBytes: Int = GH7CardPartialChunkCache.capacityBytes) {
        capacity = min(Self.capacityBytes, max(0, capacityBytes))
    }

    public func read(handle: UInt32, offset: UInt64, length: Int, size: UInt64, fetch: @escaping Fetch) async throws -> Data {
        try Task.checkCancellation()
        guard length >= 0, offset <= size else { throw GH7CardStreamingError.invalidRange }
        var remaining = Int(min(UInt64(length), size - offset))
        var cursor = offset
        var result = Data()
        while remaining > 0 {
            let block = UInt64(Self.blockBytes)
            let aligned = cursor - cursor % block
            let key = Key(handle: handle, offset: aligned)
            let chunk = try await readBlock(key, length: Int(min(block, size - aligned)), fetch: fetch)
            try Task.checkCancellation()
            let skip = Int(cursor - aligned)
            let count = min(remaining, chunk.count - skip)
            guard count > 0 else { throw GH7CardStreamingError.incompleteBlock }
            result.append(contentsOf: chunk.dropFirst(skip).prefix(count))
            cursor += UInt64(count)
            remaining -= count
        }
        return result
    }

    public func clear(handle: UInt32? = nil) {
        for key in order.filter({ handle == nil || $0.handle == handle }) { remove(key) }
        for key in flights.keys.filter({ handle == nil || $0.handle == handle }) {
            guard let flight = flights.removeValue(forKey: key) else { continue }
            flight.task.cancel()
            for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
    }

    private func readBlock(_ key: Key, length: Int, fetch: @escaping Fetch) async throws -> Data {
        if let chunk = chunks[key] {
            touch(key)
            return chunk
        }
        let waitingID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if flights[key] != nil {
                    flights[key]?.waiters[waitingID] = continuation
                    return
                }
                let flightID = UUID()
                let task = Task { [weak self] in
                    do {
                        var bytes = Data()
                        while bytes.count < length {
                            try Task.checkCancellation()
                            let part = try await fetch(key.handle, key.offset + UInt64(bytes.count), length - bytes.count)
                            guard !part.isEmpty, part.count <= length - bytes.count else {
                                throw GH7CardStreamingError.incompleteBlock
                            }
                            bytes.append(part)
                        }
                        try Task.checkCancellation()
                        await self?.finish(key, id: flightID, result: .success(bytes))
                    } catch {
                        await self?.finish(key, id: flightID, result: .failure(error))
                    }
                }
                flights[key] = Flight(id: flightID, task: task, waiters: [waitingID: continuation])
            }
        } onCancel: {
            Task { await self.cancelWaiter(waitingID, key: key) }
        }
    }

    private func cancelWaiter(_ id: UUID, key: Key) {
        guard let waiter = flights[key]?.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if flights[key]?.waiters.isEmpty == true { flights.removeValue(forKey: key)?.task.cancel() }
    }

    private func finish(_ key: Key, id: UUID, result: Result<Data, Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        if case .success(let data) = result, data.count <= capacity {
            chunks[key] = data
            bytesStored += data.count
            touch(key)
            while bytesStored > capacity, let oldest = order.first { remove(oldest) }
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func touch(_ key: Key) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }

    private func remove(_ key: Key) {
        if let data = chunks.removeValue(forKey: key) { bytesStored -= data.count }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
    }
}

struct GH7CardAssetInformation: Equatable {
    let contentLength: Int64
    let contentType: String
    let isByteRangeAccessSupported = true
}

struct GH7CardLoadingRange {
    let requestedOffset: Int64
    let currentOffset: Int64
    let requestedLength: Int
    let allToEnd: Bool

    func bounds(size: Int64) throws -> Range<UInt64> {
        let start = max(requestedOffset, currentOffset)
        guard requestedOffset >= 0, currentOffset >= 0, start <= size, requestedLength >= 0 else {
            throw GH7CardStreamingError.invalidRange
        }
        let (requestedEnd, overflow) = requestedOffset.addingReportingOverflow(Int64(requestedLength))
        let end = allToEnd || overflow ? size : min(size, requestedEnd)
        return UInt64(start)..<UInt64(max(start, end))
    }
}

@MainActor protocol GH7CardLoadingRequest: AnyObject {
    var range: GH7CardLoadingRange? { get }
    func provide(_ information: GH7CardAssetInformation)
    func respond(with data: Data)
    func finish(_ error: Error?)
}

@MainActor private final class GH7AVLoadingRequest: GH7CardLoadingRequest {
    let request: AVAssetResourceLoadingRequest

    init(_ request: AVAssetResourceLoadingRequest) { self.request = request }

    var range: GH7CardLoadingRange? {
        request.dataRequest.map {
            GH7CardLoadingRange(requestedOffset: $0.requestedOffset, currentOffset: $0.currentOffset,
                                requestedLength: $0.requestedLength, allToEnd: $0.requestsAllDataToEndOfResource)
        }
    }

    func provide(_ information: GH7CardAssetInformation) {
        guard let content = request.contentInformationRequest else { return }
        content.contentLength = information.contentLength
        content.contentType = information.contentType
        content.isByteRangeAccessSupported = information.isByteRangeAccessSupported
    }

    func respond(with data: Data) { request.dataRequest?.respond(with: data) }

    func finish(_ error: Error?) {
        if let error { request.finishLoading(with: error) }
        else { request.finishLoading() }
    }
}

@MainActor public final class GH7CardAVAssetLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    public let url: URL
    private let handle: UInt32
    private let information: GH7CardAssetInformation
    private let cache = GH7CardPartialChunkCache()
    private let fetch: GH7CardPartialChunkCache.Fetch
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var closed = false

    init(object: GH7CardMediaObject, fetch: @escaping GH7CardPartialChunkCache.Fetch) throws {
        guard let size = object.byteCount, size > 0 else { throw GH7CardStreamingError.unavailableSize }
        guard size <= UInt64(UInt32.max) + 1 else { throw GH7CardStreamingError.offsetTooLarge }
        var components = URLComponents()
        components.scheme = "gh7card"
        components.host = "object"
        let safeCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let name = object.filename.addingPercentEncoding(withAllowedCharacters: safeCharacters) ?? "clip"
        components.percentEncodedPath = "/\(object.handle)/\(name)"
        guard let url = components.url else { throw GH7CardStreamingError.invalidRange }
        let ext = (object.filename as NSString).pathExtension.lowercased()
        let type: UTType
        switch ext {
        case "mov": type = .quickTimeMovie
        case "mp4": type = .mpeg4Movie
        default: type = UTType(filenameExtension: ext) ?? .movie
        }
        self.url = url
        handle = object.handle
        information = GH7CardAssetInformation(contentLength: Int64(size), contentType: type.identifier)
        self.fetch = fetch
    }

    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                               shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        start(GH7AVLoadingRequest(loadingRequest), id: ObjectIdentifier(loadingRequest))
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        cancelRequest(ObjectIdentifier(loadingRequest))
    }

    @discardableResult func start(_ request: any GH7CardLoadingRequest, id: ObjectIdentifier) -> Bool {
        guard !closed else { return false }
        guard requests[id] == nil else { return true }
        requests[id] = Task { [weak self] in
            guard let self else { return }
            let error: Error?
            do {
                try Task.checkCancellation()
                request.provide(information)
                if let range = request.range {
                    let bounds = try range.bounds(size: information.contentLength)
                    var cursor = bounds.lowerBound
                    while cursor < bounds.upperBound {
                        let block = UInt64(GH7CardPartialChunkCache.blockBytes)
                        let count = Int(min(block - cursor % block, bounds.upperBound - cursor))
                        let data = try await cache.read(handle: handle, offset: cursor, length: count,
                                                        size: UInt64(information.contentLength), fetch: fetch)
                        try Task.checkCancellation()
                        request.respond(with: data)
                        cursor += UInt64(data.count)
                    }
                }
                error = nil
            } catch let failure { error = failure }
            guard requests.removeValue(forKey: id) != nil, !Task.isCancelled else { return }
            request.finish(error)
        }
        return true
    }

    func cancelRequest(_ id: ObjectIdentifier) { requests.removeValue(forKey: id)?.cancel() }

    public func cancel() {
        guard !closed else { return }
        closed = true
        for task in requests.values { task.cancel() }
        requests.removeAll()
        Task { [cache] in await cache.clear() }
    }
}

public enum GH7CardPreviewExtractor {
    static func embeddedPreview(in data: Data) -> CGImage? {
        let ranges = data.withUnsafeBytes { bytes in
            var ranges = [Range<Int>]()
            guard bytes.count > 3 else { return ranges }
            for offset in 0..<(bytes.count - 2) where bytes[offset] == 0xff && bytes[offset + 1] == 0xd8
                && bytes[offset + 2] == 0xff {
                if let end = jpegEnd(bytes, start: offset) { ranges.append(offset..<end) }
            }
            return ranges
        }
        let candidates = ranges.compactMap { range -> (source: CGImageSource, area: Int)? in
            let jpeg = data.dropFirst(range.lowerBound).prefix(range.count)
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
                  (720...16_384).contains(min(width, height)), (1280...16_384).contains(max(width, height)) else { return nil }
            return (source, width * height)
        }.sorted { $0.area > $1.area }
        for candidate in candidates {
            if let image = decode(candidate.source) { return image }
        }
        return nil
    }

    static func jpegImage(from bytes: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return decode(source)
    }

    private static func decode(_ source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 16_384,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    /// Follow marker lengths so an EXIF thumbnail's EOI cannot terminate its enclosing JPEG.
    private static func jpegEnd(_ bytes: UnsafeRawBufferPointer, start: Int) -> Int? {
        var cursor = start + 2
        var inScan = false
        while cursor < bytes.count {
            if inScan {
                while cursor < bytes.count, bytes[cursor] != 0xff { cursor += 1 }
            }
            guard cursor + 1 < bytes.count, bytes[cursor] == 0xff else { return nil }
            repeat { cursor += 1 } while cursor < bytes.count && bytes[cursor] == 0xff
            guard cursor < bytes.count else { return nil }
            let marker = bytes[cursor]
            cursor += 1
            if inScan && (marker == 0 || (0xd0...0xd7).contains(marker)) { continue }
            if marker == 0xd9 { return cursor }
            guard marker >= 0xc0, marker != 0xd8, cursor + 1 < bytes.count else { return nil }
            let length = Int(bytes[cursor]) * 256 + Int(bytes[cursor + 1])
            guard length >= 2, length <= bytes.count - cursor else { return nil }
            cursor += length
            inScan = marker == 0xda
        }
        return nil
    }
}
