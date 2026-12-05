import CoreGraphics
import Foundation
import ImageIO

public struct GH7AIImagePreviewService: Sendable {
    private static let maxImageBytes = 20 * 1024 * 1024
    private static let maxEncodedBytes = ((maxImageBytes + 2) / 3) * 4
    private static let maxResponseBytes = maxEncodedBytes + 256 * 1024
    private let transport: any GH7AIHTTPTransport
    private let retryDelay: @Sendable () async throws -> Void

    public init(transport: (any GH7AIHTTPTransport)? = nil,
                retryDelay: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(600)) }) {
        self.transport = transport ?? GH7AIURLSessionTransport(maximumResponseBytes: Self.maxResponseBytes, imagePreview: true)
        self.retryDelay = retryDelay
    }

    public static func validate(_ configuration: GH7AIConfiguration) throws {
        _ = try destination(configuration)
    }

    private static func destination(_ configuration: GH7AIConfiguration) throws -> (model: String, url: URL) {
        guard let model = configuration.imageModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty, model.utf8.count <= 160, !model.contains(where: \.isNewline) else {
            throw configuration.backend == .localLoopback ? GH7AIError.imagePreviewUnsupported : GH7AIError.missingImageModel
        }
        let url: URL
        if configuration.backend == .gemini {
            do { url = try GH7AIAssistantService.geminiEndpoint(model) }
            catch { throw GH7AIError.missingImageModel }
        } else {
            url = try GH7AIAssistantService.imageEditEndpoint(configuration)
        }
        return (model, try GH7AIAssistantService.requestURL(url))
    }

    public func render(configuration: GH7AIConfiguration, key: String?, frame: CGImage,
                       preset: GH7AIShootingPreset) async throws -> CGImage {
        try Task.checkCancellation()
        let (model, url) = try Self.destination(configuration)
        let credential = try GH7AIAssistantService.credential(key, for: configuration.backend)
        guard let jpeg = GH7AIFrameEncoding.jpeg(current: frame, reference: nil, maxWidth: 640, quality: 0.76) else {
            throw GH7AIError.frameEncoding
        }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        let gemini = configuration.backend == .gemini
        let boundary = UUID().uuidString
        if gemini {
            request.setValue(credential, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "contents": [["parts": [
                    ["text": preset.imagePreviewPrompt],
                    ["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]]
                ]]],
                "generationConfig": ["responseModalities": ["IMAGE"]]
            ])
        } else {
            if let credential { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.multipart(boundary: boundary, model: model, prompt: preset.imagePreviewPrompt, jpeg: jpeg, fast: true)
        }

        var retriedGateway = false
        var usedCompatibilityPayload = false
        var response: (data: Data, status: Int)
        while true {
            response = try await GH7AIAssistantService.send(request, through: transport)
            if !retriedGateway, [500, 502, 503].contains(response.status) {
                retriedGateway = true
                try Task.checkCancellation()
                try await retryDelay()
            } else if !gemini, !usedCompatibilityPayload, [400, 422].contains(response.status) {
                usedCompatibilityPayload = true
                request.httpBody = Self.multipart(boundary: boundary, model: model, prompt: preset.imagePreviewPrompt, jpeg: jpeg, fast: false)
            } else {
                break
            }
        }
        guard (200...299).contains(response.status) else {
            let detail = GH7AIAssistantService.errorDetail(response.data, credential: credential)
            if configuration.backend == .localLoopback, [404, 405, 501].contains(response.status) {
                let note = GH7AIError.imagePreviewUnsupported.localizedDescription
                throw GH7AIError.httpStatus(response.status, detail: String(([note, detail].compactMap { $0 }.joined(separator: " · ")).prefix(80)))
            }
            throw GH7AIError.httpStatus(response.status, detail: detail)
        }
        guard response.data.count <= Self.maxResponseBytes else { throw GH7AIError.imageTooLarge }
        guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            throw GH7AIError.invalidResponse
        }
        let encoded: String?
        if gemini {
            let first = (json["candidates"] as? [[String: Any]])?.first
            let parts = (first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            encoded = parts?.lazy.compactMap { part in
                let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any]
                return inline?["data"] as? String
            }.first
        } else {
            encoded = (json["data"] as? [[String: Any]])?.first?["b64_json"] as? String
        }
        guard let encoded else { throw GH7AIError.invalidResponse }
        return try Self.decodeImage(encoded)
    }

    static func decodeImage(_ encoded: String) throws -> CGImage {
        guard encoded.utf8.count <= maxEncodedBytes else { throw GH7AIError.imageTooLarge }
        guard let bytes = Data(base64Encoded: encoded), !bytes.isEmpty else { throw GH7AIError.invalidResponse }
        guard bytes.count <= maxImageBytes else { throw GH7AIError.imageTooLarge }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
            throw GH7AIError.invalidResponse
        }
        guard width <= 8192, height <= 8192, width * height <= 16_777_216 else { throw GH7AIError.imageTooLarge }
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { throw GH7AIError.invalidResponse }
        return image
    }

    private static func multipart(boundary: String, model: String, prompt: String, jpeg: Data, fast: Bool) -> Data {
        var body = Data()
        let fields = [("model", model), ("prompt", prompt)] + (fast ? [("quality", "low"), ("output_format", "jpeg")] : [])
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"frame.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
